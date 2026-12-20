import Foundation
import Testing

@testable import JarvisCore

struct SignOffTests {
  /// Words run together unless "|" marks a break, which the recognizer reports as a small gap.
  private func words(_ text: String, gap: Double = 0.06) -> [HeardWord] {
    var at = 0.0
    return text.split(separator: " ").compactMap {
      if $0 == "|" {
        at += gap
        return nil
      }
      defer { at += 0.3 }
      return HeardWord(String($0), at, at + 0.3)
    }
  }
  private func strip(_ text: String) -> String? {
    SignOff.strip(text.split(separator: " ").filter { $0 != "|" }.joined(separator: " "), words: words(text))
  }

  @Test func endsOnlyAsWordsOfItsOwn() {
    for (text, kept) in [
      ("make the ending quiet | that's it", "make the ending quiet"),
      ("make the ending quiet | That’s all", "make the ending quiet"),
      ("move the logo up | goodbye", "move the logo up"),
      ("move the logo up | goodbye Jarvis", "move the logo up"),
      ("move the logo up | that's it for now", "move the logo up"),
      ("move the logo up | that's all thanks", "move the logo up"),
      ("export both versions | OK I think that's it", "export both versions"),
      ("export both versions OK that's it", "export both versions"),
      ("export both versions all right goodbye", "export both versions"),
      ("that's it", ""), ("OK goodbye", ""), ("good bye", ""),
      ("we tell Sam goodbye | that's it", "we tell Sam goodbye"),
    ] { #expect(strip(text) == kept, "\(text)") }
    for text in [
      "then we tell Sam goodbye", "ask the agent if that's it", "I really do not think that's it",
      "the character waves goodbye", "tell them that's all", "that's it for the header now the footer",
      "goodbye is the last word", "that's", "it", "", "that's it | and the footer",
    ] { #expect(strip(text) == nil, "\(text)") }
  }

  @Test func keepsEarlierSegmentsAndWordsTheRecognizerGrouped() {
    let closed = [HeardWord("the header", 8, 8.4), HeardWord("That's", 8.6, 8.8), HeardWord("it", 8.8, 9)]
    #expect(SignOff.strip("Move the logo up then fix the header That's it", words: closed)
      == "Move the logo up then fix the header")
    #expect(SignOff.strip("Move the logo up", words: []) == nil)
    // Exactly the smallest gap the recognizer can report still counts as none.
    #expect(SignOff.strip("we wave goodbye", words: words("we wave | goodbye", gap: 0.029)) == nil)
  }

  @Test func wholeRequestGoodbyes() {
    for text in ["goodbye", "Goodbye Jarvis", "Hey Jarvis, that's all", "okay that's it", "That's all, thanks"] {
      #expect(SignOff.matches(text), "\(text)")
    }
    for text in ["tell Sam goodbye", "say goodbye to the agent", "that's it for the header", "that's", ""] {
      #expect(!SignOff.matches(text), "\(text)")
    }
  }
}

struct ThoughtPhraseTests {
  @Test func startsOnlyAtTheBeginning() {
    for (text, rest) in [
      ("let me think out loud", ""), ("Hey Jarvis, let me think out loud for a minute", ""),
      ("Jarvis let me just think out loud so the first scene", "so the first scene"),
      ("okay let me think this out loud The header", "The header"),
      ("I want to think out loud", ""), ("I'm gonna think out loud about the film", "about the film"),
      ("let me think aloud", ""), ("let me get a thought out", ""),
      ("Let me get this thought out we need Ableton", "we need Ableton"),
    ] { #expect(ThoughtPhrase.rest(text) == rest, "\(text)") }
    for text in [
      "let me think about it", "tell the agent to think out loud", "let me think", "open Ableton",
      "ask Codex to let me think out loud", "think outloudly", "get the thought", "",
    ] { #expect(ThoughtPhrase.rest(text) == nil, "\(text)") }
  }
}

struct ThoughtAnswerTests {
  @Test func destinations() {
    for (text, answer) in [
      ("send it to the header thread", ThoughtAnswer.reply("header")),
      ("send that to website", .name("website")),
      ("Jarvis, please send it to the website project", .start(nil, project: "website")),
      ("start a new Codex thread in Demo with it", .start(.astra, project: "demo")),
      ("reply to the header thread with that", .reply("header")),
      ("send it to Claude Code in Demo", .start(.opus, project: "demo")),
      ("send it to a new thread", .start(nil, project: "")),
      ("put it in a new thread in Demo", .start(nil, project: "demo")),
      ("keep going", .resume), ("answer it", .answer), ("throw it away", .discard),
    ] {
      #expect(ThoughtAnswer.parse(text, asked: false) == answer, "\(text)")
      #expect(ThoughtAnswer.parse(text, asked: true) == answer, "\(text)")
    }
    for (text, answer) in [
      ("demo", ThoughtAnswer.name("demo")), ("the demo project", .start(nil, project: "demo")),
      ("a new thread in demo", .start(nil, project: "demo")), ("new Codex thread", .start(.astra, project: "")),
      ("the header thread", .reply("header")), ("codex in demo", .start(.astra, project: "demo")),
      ("a task in demo", .start(nil, project: "demo")), ("the one about the window", .name("one about the window")),
      ("wait", .resume), ("you", .answer), ("no", .later), ("cancel", .later), ("never mind", .later),
    ] {
      #expect(ThoughtAnswer.parse(text, asked: true) == answer, "\(text)")
      #expect(ThoughtAnswer.parse(text, asked: false) == nil, "\(text)")
    }
  }

  @Test func aNewRequestRightAfterTheQuestionIsNotAnAnswer() {
    for text in [
      "what's the capital of France", "start a task in Demo to fix the login bug", "open the Demo thread",
      "tell the header thread to hurry up", "ask Codex about the API", "what time is it", "remind me at five",
      "read the Demo thread", "start a new thread in Demo and check the build", "that's a good idea actually",
      "I need to think about where this should go before I decide anything",
    ] { #expect(ThoughtAnswer.parse(text, asked: true) == nil, "\(text)") }
  }

  @Test func ordinaryRequestsAreNotAnswers() {
    for text in [
      "what time is it", "open Ableton", "start a task in Demo to check the build", "tell it to run the tests",
      "continue", "cancel", "send a message to Sam", "set a timer for 5 minutes", "stop",
    ] { #expect(ThoughtAnswer.parse(text, asked: false) == nil, "\(text)") }
  }
}

struct ThinkAloudReducerTests {
  private let config = AudioConfig()
  private func step(_ state: AudioState, _ event: AudioEvent) -> (AudioState, [AudioEffect]) {
    reduce(state, event, now: .now, config: config)
  }

  @Test func takesOverARunningCaptureWithoutRestartingIt() {
    for (trigger, origin): (CaptureTrigger, TurnOrigin) in [
      (.wake, .roomAudio), (.followUp, .roomAudio), (.pushToTalk(hold: false), .pushToTalk),
      (.pushToTalk(hold: true), .pushToTalk),
    ] {
      let (state, effects) = step(.capturing(trigger, turn: 7), .thoughtBegan(trigger.origin))
      #expect(state == .capturing(.thought(origin), turn: 7))
      #expect(effects == [.earcon(.listen)])
    }
    let (state, effects) = step(.listening, .thoughtBegan(.pushToTalk))
    #expect(state.isThinkingAloud)
    #expect(effects.contains(.startRecognition(preRollMs: 0)) && effects.contains(.armEscape))
  }

  @Test func quietAndKeyReleaseNeverEndIt() {
    let thinking = AudioState.capturing(.thought(.roomAudio), turn: 1)
    for event: AudioEvent in [.vadEnd, .vadStart, .pttUp, .tick(.now + .seconds(3600)), .noticeReady] {
      let (state, effects) = step(thinking, event)
      #expect(state == thinking, "\(event)")
      #expect(effects.isEmpty, "\(event)")
    }
    let (held, effects) = step(.capturing(.pushToTalk(hold: true), turn: 1), .vadEnd)
    #expect(held == .capturing(.pushToTalk(hold: true), turn: 1) && effects.isEmpty)
    #expect(step(.capturing(.wake, turn: 1), .vadEnd).1 == [.stopRecognition])
  }

  @Test func endingItRoutesNothing() {
    let thinking = AudioState.capturing(.thought(.pushToTalk), turn: 3)
    let (state, effects) = step(thinking, .thoughtEnded)
    #expect(state == .thinking(turn: 3) && effects.isEmpty)
    #expect(step(.listening, .thoughtEnded).0 == .listening)
    #expect(step(thinking, .escape).0 == .listening)
    #expect(step(thinking, .muteToggled).0 == .muted(.manual))
    #expect(step(thinking, .studioChanged(.abletonInput)).0.isMuted)
  }

  @Test func cannotStartWhileMutedOrApproving() {
    let confirming = AudioState.confirming(UUID(), deadline: .now + .seconds(9))
    for state: AudioState in [.muted(.manual), .muted(.permissionMissing), .muted(.studioManual), confirming] {
      #expect(step(state, .thoughtBegan(.pushToTalk)).0 == state)
    }
  }

  @Test func onlyOpenCapturesOutlastThirtySeconds() {
    let t = Instant.now
    func expired(_ trigger: CaptureTrigger, after: Int, words: Int = 0) -> Bool {
      RecognitionPolicy.expired(
        trigger, start: t, lastWords: t + .seconds(words), now: t + .seconds(after))
    }
    for trigger: CaptureTrigger in [.wake, .followUp, .pushToTalk(hold: false)] {
      #expect(!expired(trigger, after: 29, words: 28) && expired(trigger, after: 30, words: 29))
    }
    for trigger: CaptureTrigger in [.pushToTalk(hold: true), .thought(.roomAudio), .thought(.pushToTalk)] {
      #expect(!expired(trigger, after: 119))
      #expect(expired(trigger, after: 120))
      // A recognizer that restarts in a silent room does not buy more time.
      let t = Instant.now
      #expect(RecognitionPolicy.expired(
        trigger, start: t + .seconds(115), lastWords: t, now: t + .seconds(120)))
      #expect(!expired(trigger, after: 1800, words: 1700))
      #expect(expired(trigger, after: 1800, words: 1680))
    }
  }
}

struct LongMessageTests {
  private let long = (1...400).map { "word\($0)" }.joined(separator: " ")

  @Test func limitAndApproval() throws {
    try AgentMessage.check(String(repeating: "a", count: AgentMessage.limit))
    #expect(throws: ErrorCode.messageTooLong) {
      try AgentMessage.check(String(repeating: "a", count: AgentMessage.limit + 1))
    }
    #expect(throws: ErrorCode.dictationMismatch) { try AgentMessage.check("use API reviews for this") }
    for origin: TurnOrigin in [.pushToTalk, .roomAudio] {
      let pending = PendingAction(.t3Start(.init(demo, .neon, long)), origin: origin, voiceOnWake: true)
      #expect(pending.requiresClick)
      #expect(pending.confirmationText.contains(long))
      #expect(resolve(pending, .transcript("yes"), reprompted: true) == .cancelled)
      #expect(resolve(pending, .click(isSynthetic: false), reprompted: true) == .confirmed)
    }
  }

  @Test func longTextParsesQuicklyAndHistoryStaysShort() {
    let text = String(repeating: "and then we open the window is done ", count: 280)
    let start = Instant.now
    _ = parseTier0(text)
    _ = ThoughtPhrase.rest(text)
    _ = ThoughtAnswer.parse(text, asked: true)
    #expect(start.duration(to: .now) < .milliseconds(500))
    var chat = Conversation()
    chat.append(text, text)
    #expect(chat.history()[0].user.count == 4000 && chat.history()[0].assistant.count == 4000)
  }
}
