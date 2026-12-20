import Foundation
import Testing

@testable import JarvisCore

struct ApprovalOriginTests {
  private func route(_ start: AudioState, _ event: AudioEvent) -> (AudioState, TurnOrigin?) {
    let captured = reduce(start, event, now: .now, config: AudioConfig()).0
    let (next, effects) = reduce(
      captured, .transcriptFinal("reply to it", audioStart: .now), now: .now, config: AudioConfig())
    for case .route(_, _, let origin) in effects { return (next, origin) }
    return (next, nil)
  }

  @Test func onlyAFreshPushToTalkTurnCountsAsPhysical() {
    let speaking = AudioState.speaking(turn: 1, followUpAfter: true)
    let waiting = AudioState.followUp(deadline: .now + .seconds(9))
    for (state, event, origin): (AudioState, AudioEvent, TurnOrigin) in [
      (.listening, .pttDown, .pushToTalk), (speaking, .bargeIn(.hotkey), .pushToTalk),
      (waiting, .pttDown, .pushToTalk),
      (.listening, .wakeMatched(remainder: "reply to it"), .roomAudio),
      (speaking, .bargeIn(.voice), .roomAudio), (waiting, .vadStart, .roomAudio),
    ] {
      let (next, routed) = route(state, event)
      #expect(routed == origin)
      // The origin has to travel with the text. The state no longer shows how the turn began.
      #expect(next == .thinking(turn: 1))
    }
  }

  @Test func aBareWakeWordWaitsForAFollowUpFromTheRoom() {
    let now = Instant.now
    for trigger: CaptureTrigger in [.wake, .pushToTalk(hold: false), .followUp] {
      let (state, effects) = reduce(
        .capturing(trigger, turn: 1), .bareWake, now: now, config: AudioConfig())
      #expect(state == .followUp(deadline: now.advanced(by: .seconds(20))))
      #expect(effects == [.armEscape, .startRecognition(preRollMs: 0)])
      #expect(route(state, .vadStart).1 == .roomAudio)
    }
    for state: AudioState in [.listening, .thinking(turn: 1), .muted(.manual)] {
      #expect(reduce(state, .bareWake, now: now, config: AudioConfig()).0 == state)
    }
  }
}

struct ClickApprovalTests {
  private let reply = PendingAction.Kind.t3Start(.init(demo, .opus, "check the build"))
  private func press(_ label: String) -> PendingAction.Kind {
    .ui(.axPress(.init(bundleID: "app", title: label)), .sensitive, app: "Shop",
      target: .init(role: "AXButton", title: label))
  }

  @Test func roomAudioNeedsAClickUnlessRelaxed() {
    for kind in [reply, press("Send"), .control(goal: "open the latest invoice")] {
      let strict = PendingAction(kind, origin: .roomAudio)
      let relaxed = PendingAction(kind, origin: .roomAudio, voiceOnWake: true)
      let held = PendingAction(kind, origin: .pushToTalk)
      for word in ["yes", "confirm", "send it", "yes send it"] {
        #expect(resolve(strict, .transcript(word), reprompted: false) == .cancelled)
        #expect(resolve(relaxed, .transcript(word), reprompted: false) == .confirmed)
        #expect(resolve(held, .transcript(word), reprompted: false) == .confirmed)
      }
      for pending in [strict, relaxed, held] {
        #expect(resolve(pending, .click(isSynthetic: false), reprompted: false) == .confirmed)
        #expect(resolve(pending, .click(isSynthetic: true), reprompted: false) == .cancelled)
        #expect(resolve(pending, .transcript("cancel"), reprompted: false) == .cancelled)
      }
    }
  }

  @Test func anUnknownOriginIsTreatedAsTheRoom() {
    #expect(PendingAction(reply).requiresClick)
  }

  @Test func paymentsNeedAClickWhateverTheOriginOrSetting() {
    func check(_ kind: PendingAction.Kind, goal: String = "", _ click: Bool) {
      let pending = PendingAction(kind, origin: .pushToTalk, voiceOnWake: true, goal: goal)
      #expect(pending.requiresClick == click, "\(pending.confirmationText) \(goal)")
    }
    for label in ["Buy", "Buy now", "Pay $12.00", "Purchase", "Check out", "Checkout", "Place bid",
      "Place your order", "Order", "Subscribe", "Donate", "Transfer", "Comprar"] {
      check(press(label), true)
      check(press("Continue"), goal: label + " on the open page", label != "Order")
    }
    check(press("Continue"), goal: "order a large pizza", true)
    check(.control(goal: "buy the blue one"), true)
    // Resuming is still the same purchase.
    check(.control(goal: "continue"), goal: "buy the blue one", true)
    check(.control(goal: "continue"), goal: "open my notes", false)
    check(.ui(.axPress(.init(bundleID: "app")), .unknown, app: "Shop",
      target: .init(role: "AXButton", identifier: "placeOrderButton")), true)
    for label in ["Recorder", "Border color", "Send", "Paypoint", "Forbidden", "Sort order", "Payload"] {
      check(press(label), false)
    }
    // Coding agents cannot pay through Jarvis, so a task about a shop stays a normal request.
    check(.t3Start(.init(demo, .opus, "fix the buy button")), false)
  }

  @Test func promptsSayHowToApprove() {
    let strict = PendingAction(reply, origin: .roomAudio)
    let held = PendingAction(reply, origin: .pushToTalk)
    for text in [strict.readback, strict.confirmationText] {
      #expect(text.hasSuffix("Click Confirm, or say cancel."))
    }
    for text in [held.readback, held.confirmationText] {
      #expect(text.hasSuffix("Confirm or cancel?"))
    }
    let long = PendingAction(
      .t3Start(.init(demo, .opus, String(repeating: "go ", count: 30))), origin: .pushToTalk)
    #expect(long.readback.hasSuffix("Review the full message and click Confirm, or say cancel."))
  }

  @Test func aThreadTitleCannotHideTheMessage() {
    let thread = ThreadSummary(
      id: "1", project: demo, title: "Build\n\n\n\u{202E}check\r\u{0007}now", harness: .t3)
    let action = PendingAction(.t3Send(.init(thread, "run it")), origin: .roomAudio)
    #expect(action.confirmationText.hasPrefix("Reply to 'Build check now': 'run it'."))
  }

  @Test func theStartPromptShowsTheWholeGoal() {
    let start = PendingAction(.control(goal: "open Notes and confirm the list"), origin: .roomAudio)
    #expect(start.confirmationText.contains("Start Computer Use: 'open Notes and confirm the list'."))
    #expect(!start.readback.contains("and confirm the"))
    let resume = PendingAction(.control(goal: "continue"), origin: .roomAudio)
    #expect(resume.confirmationText.hasPrefix("Resume the paused Computer Use task."))
  }

  @Test func settingDefaultsToClickOnly() throws {
    #expect(!Config().voiceConfirmOnWake)
    for json in ["{}", #"{"voiceConfirmOnWake":"yes"}"#, #"{"voiceConfirmOnWake":1}"#] {
      #expect(try !JSONDecoder().decode(Config.self, from: Data(json.utf8)).voiceConfirmOnWake)
    }
    var config = Config()
    config.voiceConfirmOnWake = true
    #expect(try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config)) == config)
  }
}

struct ComputerTaskStartTests {
  @Test func plannedTasksFromTheRoomNeedOneClickToStart() {
    #expect(needsStartApproval("click Get it now", direct: false, origin: .roomAudio))
    #expect(!needsStartApproval("click Get it now", direct: false, origin: .pushToTalk))
    // Spoken scroll, tab and zoom commands stay click-free.
    for origin: TurnOrigin in [.roomAudio, .pushToTalk] {
      #expect(!needsStartApproval("scroll", direct: true, origin: origin))
    }
    // A payment goal could end on a button whose label gives nothing away.
    #expect(needsStartApproval("buy the blue one", direct: false, origin: .pushToTalk))
  }
}
