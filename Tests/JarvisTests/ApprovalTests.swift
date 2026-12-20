import AppKit
import Testing

@testable import JarvisControl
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
      #expect(text.hasSuffix("Go ahead, yes or no?"))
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

struct SpokenApprovalTests {
  private let short = PendingAction.Kind.t3Start(.init(demo, .opus, "check the build"))
  private let long = PendingAction.Kind.t3Start(
    .init(demo, .opus, (1...400).map { "word\($0)" }.joined(separator: " ")))
  private let buy = PendingAction.Kind.ui(
    .axPress(.init(bundleID: "app", title: "Buy now")), .sensitive, app: "Shop",
    target: .init(role: "AXButton", title: "Buy now"))

  @Test func plainAnswersCountOnlyAsTheWholeReply() {
    func said(_ text: String) -> ConfirmOutcome { confirmation(.transcript(text), reprompted: false) }
    for text in [
      "yes", "Yes.", "yeah", "yep", "yup", "go ahead", "do it", "confirm", "send it", "Yes, go ahead.",
      "yeah do it", "yes send it", "go ahead and do it", "go ahead and send it", "yes please",
      "Yes, Jarvis", "yes please Jarvis", "yes Jarvis please", "Hey Jarvis, yes", "Jarvis, go ahead",
    ] { #expect(said(text) == .confirmed, "\(text)") }
    for text in [
      "no", "nope", "nah", "cancel", "stop", "don't", "don't do it", "don't send it", "no thanks",
      "No, Jarvis", "never mind", "not now", "cancel that", "Jarvis, stop", "no, don't", "no, stop",
    ] { #expect(said(text) == .cancelled, "\(text)") }
    // A television, a doubt, or half a sentence. He asks once more, then gives up.
    for text in [
      "yes but change the title first", "oh yeah I saw that one", "yes or no", "go ahead or not", "okay",
      "do it tomorrow", "I said yes", "yes no", "confirm or cancel", "send it to the other thread", "Jarvis",
      "please", "", "go", "ahead", "yeah right", "we should do it",
    ] {
      #expect(said(text) == .reprompt, "\(text)")
      #expect(confirmation(.transcript(text), reprompted: true) == .cancelled, "\(text)")
    }
  }

  @Test func hisOwnVoiceCannotAnswer() {
    for kind in [short, long, buy, .control(goal: "go ahead and do it, yes, confirm, send it")] {
      for origin: TurnOrigin in [.pushToTalk, .roomAudio, .openCall] {
        for setting in [true, false] {
          let pending = PendingAction(kind, origin: origin, voiceOnWake: setting)
          let words = pending.readback.split(separator: " ")
          // Whatever an echo catches of the end, it is never an approval.
          for start in words.indices {
            #expect(confirmation(.transcript(words[start...].joined(separator: " ")), reprompted: false)
              != .confirmed)
          }
          #expect(pending.readback.range(of: #"\b(?:do it|send it)\b"#, options: .regularExpression) == nil)
        }
      }
    }
  }

  @Test func theSettingAddsLongMessagesButNeverPaymentsOrCalls() {
    func needsClick(_ kind: PendingAction.Kind, _ origin: TurnOrigin, _ setting: Bool) -> Bool {
      let pending = PendingAction(kind, origin: origin, voiceOnWake: setting)
      let refused = resolve(pending, .transcript("yes"), reprompted: false) == .cancelled
      #expect(refused == pending.requiresClick)
      #expect(resolve(pending, .click(isSynthetic: false), reprompted: false) == .confirmed)
      return refused
    }
    for origin: TurnOrigin in [.pushToTalk, .roomAudio] {
      #expect(!needsClick(short, origin, true) && !needsClick(long, origin, true))
      #expect(needsClick(buy, origin, true) && needsClick(buy, origin, false))
      #expect(needsClick(long, origin, false))
    }
    #expect(!needsClick(short, .pushToTalk, false) && needsClick(short, .roomAudio, false))
    for kind in [short, long, buy] {
      #expect(needsClick(kind, .openCall, true) && needsClick(kind, .openCall, false))
    }
    #expect(PendingAction(long, origin: .roomAudio, voiceOnWake: true).confirmationText.contains("word400"))
  }

  @Test func driveDropsTheButtonsOnlyWhenAYesCanApprove() {
    let modes: [ComputerUseMode?] = [nil, .dryRun, .guide, .background, .drive]
    for mode in modes {
      for kind in [short, long] {
        #expect(PendingAction(kind, origin: .roomAudio, voiceOnWake: true).showsButtons(in: mode) == (mode != .drive))
      }
      // The setting is off, or a voice can never approve this one.
      for pending in [
        PendingAction(short, origin: .pushToTalk), PendingAction(short, origin: .roomAudio),
        PendingAction(buy, origin: .pushToTalk, voiceOnWake: true),
        PendingAction(short, origin: .openCall, voiceOnWake: true),
      ] { #expect(pending.showsButtons(in: mode)) }
    }
  }

  @Test func theClockStartsWhenTheQuestionEnds() {
    let start = Instant.now
    for (kind, timeout, answer) in [(short, 12, 12), (long, 12, 30), (short, 60, 60), (long, 60, 60), (short, 3, 8),
      (short, 900, 60)] {
      var pending = PendingAction(kind, now: start, timeout: timeout, origin: .pushToTalk, voiceOnWake: true)
      func answered(_ at: Instant) -> Bool { resolve(pending, .transcript("yes"), reprompted: false, now: at) == .confirmed }
      // Reading it aloud uses none of the time, but a voice that never finishes cannot hold it open.
      let reading = Double(pending.readback.split(separator: " ").count) * 0.6
      #expect(answered(start + .seconds(reading)))
      #expect(!answered(start + .seconds(reading + Double(answer) + 1)))
      let end = start + .seconds(reading - 0.1)
      pending.questionEnded(at: end)
      #expect(answered(end + .seconds(Double(answer) - 0.1)))
      #expect(!answered(end + .seconds(answer)))
      // Asking again near the end leaves room to be heard, and early on it changes nothing.
      let before = pending.expiresAt
      pending.questionRepeats(at: end)
      #expect(pending.expiresAt == before)
      pending.questionRepeats(at: before - .seconds(1))
      #expect(pending.expiresAt == before + .seconds(4))
      // Once it has run out, nothing brings it back.
      let late = pending.expiresAt
      pending.questionEnded(at: late)
      pending.questionRepeats(at: late)
      #expect(!answered(late) && pending.expiresAt == late)
    }
  }

  @Test func theStateKeepsTheSameDeadline() {
    let now = Instant.now, id = UUID()
    var config = AudioConfig()
    config.readbackEnd = now
    let asked = reduce(.thinking(turn: 1), .pendingCreated(id, deadline: now + .seconds(20)), now: now, config: config)
    #expect(asked.0 == .confirming(id, deadline: now + .seconds(20)) && asked.1 == [.armEscape])
    let ended = reduce(asked.0, .answerBy(now + .seconds(32)), now: now + .seconds(19), config: config)
    #expect(ended.0 == .confirming(id, deadline: now + .seconds(32)) && ended.1.isEmpty)
    #expect(reduce(ended.0, .tick(now + .seconds(31)), now: now + .seconds(31), config: config).0 == ended.0)
    let over = reduce(ended.0, .answerBy(now + .seconds(60)), now: now + .seconds(32), config: config)
    #expect(over.1.contains(.resolvePending(confirm: false)))
    for state: AudioState in [.listening, .thinking(turn: 1), .muted(.manual)] {
      #expect(reduce(state, .answerBy(now + .seconds(60)), now: now, config: config).0 == state)
    }
  }
}

struct ApprovalPressTests {
  private func press(_ make: () -> CGEvent?, tagged: Bool) throws -> ConfirmOutcome {
    let event = try #require(make())
    if tagged { event.setIntegerValueField(.eventSourceUserData, value: jarvisTag) }
    return confirmation(try #require(ApprovalPress.input(NSEvent(cgEvent: event), keys: true)), reprompted: false)
  }
  private func key(_ code: CGKeyCode, down: Bool = true) -> CGEvent? {
    CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
  }
  private func mouse(_ type: CGEventType) -> CGEvent? {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left)
  }

  @Test func aClickOrSpaceApprovesUnlessJarvisPostedIt() throws {
    for make in [{ mouse(.leftMouseUp) }, { key(49) }, { key(49, down: false) }] {
      #expect(try press(make, tagged: false) == .confirmed)
      #expect(try press(make, tagged: true) == .cancelled)
    }
    func chord(_ code: CGKeyCode) -> CGEvent? {
      let event = key(code)
      event?.flags = .maskCommand
      return event
    }
    for make in [{ chord(36) }, { chord(76) }] {
      #expect(try press(make, tagged: false) == .confirmed)
      #expect(try press(make, tagged: true) == .cancelled)
    }
    #expect(try press({ chord(53) }, tagged: false) == .cancelled)
    // Return is Cancel, and a leftover event proves nothing about who pressed the button.
    for make in [{ key(36) }, { key(76) }, { key(53) }, { key(0) }, { mouse(.mouseMoved) }, { mouse(.leftMouseDown) }] {
      #expect(try press(make, tagged: false) == .cancelled)
    }
    #expect(confirmation(try #require(ApprovalPress.input(nil, keys: true)), reprompted: false) == .cancelled)
  }

  @Test func keysMeantForSomethingElseDoNothing() throws {
    let chord = try #require(key(36))
    chord.flags = .maskCommand
    for event in [chord, try #require(key(49)), try #require(key(49, down: false))] {
      #expect(ApprovalPress.input(NSEvent(cgEvent: event), keys: false) == nil)
    }
    let click = try #require(mouse(.leftMouseUp))
    #expect(confirmation(try #require(ApprovalPress.input(NSEvent(cgEvent: click), keys: false)), reprompted: false) == .confirmed)
    // Return is still Cancel.
    let cancel = try #require(key(36))
    #expect(confirmation(try #require(ApprovalPress.input(NSEvent(cgEvent: cancel), keys: false)), reprompted: false) == .cancelled)
  }

  @Test func jarvisCannotPressHisOwnControls() {
    let own = Node(element: AXUIElementCreateApplication(getpid()), path: [], facts: .init(role: "AXButton"), frame: nil)
    for action: UIAction in [.axPress(.init(bundleID: "app")), .axFocus(.init(bundleID: "app"))] {
      #expect(throws: ErrorCode.denied) { try AXActuator.perform(action, node: own, kill: KillSwitch()) }
    }
  }
}
