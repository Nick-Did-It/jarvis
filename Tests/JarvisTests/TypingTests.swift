import AppKit
import Testing

@testable import JarvisControl
@testable import JarvisCore

struct TypingTests {
  @Test func typingStartsARequestWithoutTouchingAPausedMic() {
    for state: AudioState in [
      .listening, .followUp(deadline: .now + .seconds(9)), .speaking(turn: 1, followUpAfter: true),
      .capturing(.wake, turn: 1), .thinking(turn: 1),
    ] {
      let (next, effects) = reduce(state, .typed, now: .now, config: AudioConfig())
      #expect(next == .thinking(turn: 1))
      #expect(effects == [.stopSpeechNow, .stopRecognition, .armEscape])
    }
    for reason: MuteReason in [.manual, .studioManual, .studioAuto(.abletonInput), .permissionMissing] {
      for event: AudioEvent in [.typed, .replyReady, .actingStarted, .escape,
        .pendingCreated(UUID(), deadline: .now + .seconds(9))]
      {
        let (next, effects) = reduce(.muted(reason), event, now: .now, config: AudioConfig())
        #expect(next == .muted(reason) && effects.isEmpty)
      }
    }
    // A question on screen is answered first.
    let asked = AudioState.confirming(UUID(), deadline: .now + .seconds(9))
    #expect(reduce(asked, .typed, now: .now, config: AudioConfig()).0 == asked)
  }

  @Test func aTypedRequestIsConfirmedByHand() {
    let start = Instant.now
    let long = (1...60).map { "word\($0)" }.joined(separator: " ")
    for message in ["check the build", long] {
      for setting in [true, false] {
        let pending = PendingAction(
          .t3Start(.init(demo, .opus, message)), now: start, origin: .pushToTalk, voiceOnWake: setting, typed: true)
        #expect(pending.requiresClick && pending.showsButtons(in: .drive))
        #expect(pending.confirmationText.contains(message))
        #expect(pending.confirmationText.hasSuffix("Press ⌘Return to confirm, or Esc to cancel."))
        #expect(resolve(pending, .transcript("yes"), reprompted: false) == .cancelled)
        // Half a minute to read it, with no voice to wait for.
        #expect(resolve(pending, .click(isSynthetic: false), reprompted: false, now: start + .seconds(29)) == .confirmed)
        #expect(resolve(pending, .click(isSynthetic: false), reprompted: false, now: start + .seconds(30)) == .cancelled)
      }
    }
  }

  @Test func aQuestionFromTheRoomTakesKeysOnlyWhenThePersonMovesTheKeyboardToIt() {
    let start = Instant.now
    for origin: TurnOrigin in [.roomAudio, .openCall, .pushToTalk] {
      var pending = PendingAction(.t3Start(.init(demo, .opus, "check the build")), now: start, origin: origin)
      #expect(!pending.takesKeys && !pending.confirmationText.contains("⌘Return"))
      // Pressed as the question appeared, so it was meant for the typing box.
      pending.takeKeyboard(at: start + .milliseconds(900))
      #expect(!pending.takesKeys)
      pending.takeKeyboard(at: start + .seconds(1))
      #expect(pending.takesKeys)
      #expect(pending.confirmationText.hasSuffix("Press ⌘Return to confirm, or Esc to cancel.") == pending.requiresClick)
    }
    #expect(PendingAction(.t3Start(.init(demo, .opus, "check the build")), typed: true).takesKeys)
  }

  @Test func theSecondEscHasASecondToArrive() {
    let start = Instant.now
    var esc = DoubleEscDetector()
    #expect(!esc.awaitsSecond(at: start))
    let first = esc.press(at: start)
    #expect(!first && esc.awaitsSecond(at: start + .seconds(1)) && !esc.awaitsSecond(at: start + .milliseconds(1001)))
    let second = esc.press(at: start + .milliseconds(400))
    #expect(second && !esc.awaitsSecond(at: start + .milliseconds(401)))
  }

  @Test func theShortcutIsPushToTalkWithShift() {
    #expect(HotkeyPolicy.typing(HotkeyPolicy.defaults) == Hotkey(49, 4096 | 512))
    #expect(HotkeyPolicy.typing([Hotkey(38, 2048), Hotkey(46, 2048), Hotkey(1, 2048)]) == Hotkey(38, 2048 | 512))
    // Taken by another Jarvis shortcut, already using Shift, or missing.
    #expect(HotkeyPolicy.typing([Hotkey(49, 4096), Hotkey(49, 4096 | 512), Hotkey(1, 2048)]) == nil)
    #expect(HotkeyPolicy.typing([Hotkey(49, 4096 | 512)]) == nil && HotkeyPolicy.typing([]) == nil)
  }

  @Test func whatComputerUseTypesIsRecognized() throws {
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
    #expect(try !#require(NSEvent(cgEvent: key)).isFromJarvis)
    key.setIntegerValueField(.eventSourceUserData, value: jarvisTag)
    #expect(try #require(NSEvent(cgEvent: key)).isFromJarvis)
  }
}
