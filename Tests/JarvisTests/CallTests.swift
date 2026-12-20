import Foundation
import Testing

@testable import JarvisControl
@testable import JarvisCore

struct OpenCallTests {
  private var config: AudioConfig {
    var config = AudioConfig()
    config.onCall = true
    return config
  }
  private func step(_ state: AudioState, _ event: AudioEvent, onCall: Bool = true) -> (AudioState, [AudioEffect]) {
    reduce(state, event, now: .now, config: onCall ? config : AudioConfig())
  }

  @Test func wordsNeedNoWakeWordOnlyOnTheCall() {
    let (state, effects) = step(.listening, .callSpeech)
    #expect(state == .capturing(.call, turn: 1))
    #expect(effects == [.armEscape])
    #expect(step(.listening, .callSpeech, onCall: false).0 == .listening)
    let (thinking, routed) = step(state, .transcriptFinal("what is next", audioStart: .now))
    #expect(thinking == .thinking(turn: 1))
    #expect(routed == [.route("what is next", turn: 1, origin: .openCall)])
  }

  @Test func everyTurnComesBackToTheCall() {
    #expect(step(.speaking(turn: 1, followUpAfter: true), .ttsFinished).0 == .listening)
    #expect(step(.speaking(turn: 1, followUpAfter: false), .ttsFinished).0 == .listening)
    #expect(step(.capturing(.call, turn: 1), .bareWake).0 == .listening)
    for state: AudioState in [.capturing(.call, turn: 1), .thinking(turn: 1), .speaking(turn: 1, followUpAfter: true)] {
      #expect(step(state, .escape).0 == .listening)
    }
    if case .followUp = step(.speaking(turn: 1, followUpAfter: true), .ttsFinished, onCall: false).0 {} else {
      Issue.record("the follow-up window is gone without a call")
    }
  }

  @Test func waitingLeavesEscToOtherAppsAndLetsAlertsThrough() {
    #expect(!AudioState.listening.needsEscapeHotkey(tapActive: false, overlayVisible: false))
    var notices = NoticeQueue()
    let now = Instant.now
    notices.add("Pasta timer is done.", at: now)
    #expect(notices.next(.listening, idleSince: now - .seconds(3), hearing: false, now: now) == "Pasta timer is done.")
    #expect(step(.listening, .noticeReady).0 == .speaking(turn: 1, followUpAfter: false))
  }

  @Test func aVoiceInTheRoomCannotApproveAnything() {
    #expect(step(.speaking(turn: 1, followUpAfter: true), .bargeIn(.voice)).0 == .capturing(.call, turn: 1))
    #expect(CaptureTrigger.call.origin == .openCall)
    #expect(CaptureTrigger.thought(.openCall).origin == .openCall)
    let kinds: [PendingAction.Kind] = [
      .t3Start(.init(demo, .neon, "fix the header")), .control(goal: "scroll the page"),
      .ui(.axPress(.init(bundleID: "demo")), .sensitive, app: "Demo", target: nil),
    ]
    // Not even with the setting that lets a spoken yes approve wake-word requests.
    for kind in kinds {
      let pending = PendingAction(kind, origin: .openCall, voiceOnWake: true)
      #expect(pending.requiresClick)
      #expect(resolve(pending, .transcript("yes"), reprompted: true) == .cancelled)
      #expect(!PendingAction(kind, origin: .roomAudio, voiceOnWake: true).requiresClick)
    }
    #expect(needsStartApproval("tidy the desktop", direct: false, origin: .openCall))
    // Push-to-talk during a call is still a key press.
    #expect(step(.listening, .pttDown).0 == .capturing(.pushToTalk(hold: true), turn: 1))
    #expect(max(TurnOrigin.pushToTalk, .roomAudio) == .roomAudio && max(TurnOrigin.roomAudio, .openCall) == .openCall)
  }

  @Test func aProjectQuestionRemembersWhoSpoke() {
    for origin: TurnOrigin in [.openCall, .roomAudio, .pushToTalk] {
      var chat = Conversation()
      _ = chat.requestProject(.neon, message: "delete the tests", origin: origin)
      #expect(chat.draftOrigin == origin)
      // Saying the name with push-to-talk does not vouch for the message.
      let asked = max(chat.draftOrigin ?? .openCall, .pushToTalk)
      let plan = chat.takeDraft("demo", projects: [demo])
      #expect(chat.draftOrigin == nil)
      let pending = plan.map { PendingAction(.t3Start($0), origin: asked, voiceOnWake: false) }
      #expect(pending?.requiresClick == (origin != .pushToTalk))
    }
  }

  @Test func aNewWindowNeverReachesBackIntoHisOwnVoice() {
    let tail = Instant.now
    #expect(WakeBudget.preRollMs(at: tail, voiceTail: nil) == 400)
    #expect(WakeBudget.preRollMs(at: tail - .milliseconds(50), voiceTail: tail) == 0)
    #expect(WakeBudget.preRollMs(at: tail, voiceTail: tail) == 0)
    #expect(WakeBudget.preRollMs(at: tail + .milliseconds(120), voiceTail: tail) == 120)
    #expect(WakeBudget.preRollMs(at: tail + .seconds(3600), voiceTail: tail) == 400)
  }

  @Test func startAndEndPhrases() {
    for text in [
      "stay on the call", "Hey Jarvis, stay on the line", "can you stay on the call while I work",
      "stay on the call with me", "just stay on the phone", "stay with me for a bit", "keep the line open",
      "keep listening", "call mode", "turn on call mode", "turn on call mode while I work",
      "call mode for now", "please stay on the call for now",
    ] { #expect(parseTier0(text) == .command(.stayOnCall), "\(text)") }
    for text in [
      "goodbye", "goodbye Jarvis", "that's it", "that's all", "okay that's all thanks", "hang up", "bye",
      "end the call", "call mode off",
    ] { #expect(parseTier0(text) == .command(.hangUp), "\(text)") }
    for text in [
      "stay on top of the build", "tell the agent to stay on the call", "keep the kitchen light open",
      "keep listening to the mix and tell me what you hear", "that's it for the header", "call Sam",
      "say goodbye to the agent", "tell Sam that's all", "stay", "keep going", "start a call mode test in demo",
    ] {
      let result = parseTier0(text)
      #expect(result != .command(.stayOnCall) && result != .command(.hangUp), "\(text)")
    }
  }
}
