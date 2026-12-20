import Foundation
import Testing

@testable import JarvisCore

/// Results in these tests copy what the on-device recognizer delivered for a recording with pauses.
struct SegmentJoinerTests {
  private func words(_ text: String, from start: Double, to end: Double) -> [HeardWord] {
    let parts = text.split(separator: " ").map(String.init)
    let step = (end - start) / Double(parts.count)
    return parts.enumerated().map {
      HeardWord($0.element, start + Double($0.offset) * step, start + Double($0.offset + 1) * step)
    }
  }

  @Test func keepsWordsFromBeforeEveryPause() {
    var joiner = SegmentJoiner()
    func partial(_ text: String) -> String { joiner.add(text, closes: false, joins: true) }
    func close(_ text: String, _ start: Double, _ end: Double) -> String {
      joiner.add(text, words: words(text, from: start, to: end), closes: true, joins: true)
    }
    #expect(partial("Start on") == "Start on")
    #expect(partial("Start on the keyboard") == "Start on the keyboard")
    #expect(close("Start on the keyboard", 0, 5.7) == "Start on the keyboard")
    #expect(partial("Then") == "Start on the keyboard Then")
    #expect(close("Then the window", 10.9, 14.3) == "Start on the keyboard Then the window")
    #expect(partial("After that") == "Start on the keyboard Then the window After that")
    // The last result repeats the closed segment with the same times.
    #expect(close("After that cut", 34.3, 39.8) == "Start on the keyboard Then the window After that cut")
    #expect(close("After that cut", 34.3, 39.8) == "Start on the keyboard Then the window After that cut")
  }

  @Test func finalResultReplacesOnlyItsOwnSegment() {
    var joiner = SegmentJoiner()
    _ = joiner.add("Open a bell ton", words: words("Open a bell ton", from: 0, to: 1), closes: true, joins: true)
    #expect(joiner.add("Open Ableton", words: words("Open Ableton", from: 0.03, to: 1), closes: true, joins: true)
      == "Open Ableton")
    // The same word said twice is two segments.
    #expect(joiner.add("Open Ableton", words: words("Open Ableton", from: 4, to: 5), closes: true, joins: true)
      == "Open Ableton Open Ableton")
  }

  @Test func resultsWithoutTimesOrWordsDoNotLoseOrRepeatText() {
    var joiner = SegmentJoiner()
    #expect(joiner.add("one", closes: true, joins: true) == "one")
    #expect(joiner.add("one", closes: true, joins: true) == "one")
    #expect(joiner.add("", closes: true, joins: true) == "one")
    #expect(joiner.add("two", closes: false, joins: true) == "one two")
    #expect(joiner.add("two three", closes: true, joins: true) == "one two three")
    #expect(joiner.add(" ", closes: false, joins: true) == "one two three")
  }

  @Test func anEmptyResultNeverHidesAnOpenSegment() {
    var joiner = SegmentJoiner()
    #expect(joiner.add("", closes: true, joins: true) == "")
    _ = joiner.add("tell the agent", words: words("tell the agent", from: 0, to: 2), closes: true, joins: true)
    let partial = joiner.add("to run the tests", closes: false, joins: true)
    #expect(partial == "tell the agent to run the tests")
    // Empty here, so the rescue below uses the last partial with every word in it.
    #expect(joiner.add("", closes: false, joins: true) == "")
    let final = joiner.add("", closes: true, joins: true)
    #expect(AudioState.capturing(.wake, turn: 1).transcript(final: final, partial: partial) == partial)
    // A partial still never answers an approval.
    let confirming = AudioState.confirming(UUID(), deadline: .now)
    #expect(confirming.transcript(final: final, partial: "yes") == nil)
  }

  @Test func repeatedSegmentsWithOddTimesAppearOnce() {
    for (first, again) in [((2.0, 2.0), (2.0, 2.0)), ((0, 0), (0.3, 1.0)), ((0.3, 1.0), (0.3, 1.0))] {
      var joiner = SegmentJoiner()
      _ = joiner.add("Goodbye", words: [HeardWord("Goodbye", first.0, first.1)], closes: true, joins: true)
      #expect(joiner.add("Goodbye", words: [HeardWord("Goodbye", again.0, again.1)], closes: true, joins: true)
        == "Goodbye")
    }
  }

  @Test func roomTalkBeforeTheWakeWordIsDropped() {
    var joiner = SegmentJoiner()
    _ = joiner.add("the kettle is on", words: words("the kettle is on", from: 0, to: 2), closes: true, joins: false)
    let wake = joiner.add("Jarvis tell the agent", closes: false, joins: false)
    #expect(wake == "Jarvis tell the agent")
    #expect(WakeMatcher().match(wake) != nil)
    // The capture has begun, so from here a pause keeps everything.
    _ = joiner.add("Jarvis tell the agent", words: words("Jarvis tell the agent", from: 5, to: 7), closes: true, joins: true)
    #expect(joiner.add("to run the tests", closes: false, joins: true) == "Jarvis tell the agent to run the tests")
  }

  @Test func everyWordOfALongRecordingSurvives() {
    var joiner = SegmentJoiner(), expected = [String](), text = ""
    for i in 0..<200 {
      let part = "segment \(i) ends here", at = Double(i * 10)
      expected.append(part)
      _ = joiner.add("segment", closes: false, joins: true)
      text = joiner.add(part, words: words(part, from: at, to: at + 3), closes: true, joins: true)
    }
    #expect(text == expected.joined(separator: " "))
  }
}

struct BubbleTests {
  @Test func keepsTheWholeRequestWithTheAnswerUnderIt() {
    var bubble = Bubble()
    #expect(bubble.isEmpty)
    let long = (1...400).map { "word\($0)" }.joined(separator: " ")
    bubble.hear("Hey Jarvis", turn: 4)
    #expect(bubble.isEmpty)
    bubble.hear("Hey Jarvis, " + long, turn: 4)
    #expect(bubble.heard == long)
    for word in long.split(separator: " ") { bubble.say(String(word), turn: 4) }
    #expect(bubble.reply == long)
    #expect(bubble.heard == long)
    bubble.restartReply()
    #expect(bubble.heard == long && bubble.reply.isEmpty)
  }

  @Test func noiseKeepsTheLastRequestAndNewWordsReplaceIt() {
    var bubble = Bubble()
    bubble.hear("what is on my calendar", turn: 1)
    bubble.say("Nothing today.", turn: 1)
    bubble.hear("", turn: 2)
    bubble.say("", turn: 2)
    #expect(bubble.heard == "what is on my calendar" && bubble.reply == "Nothing today.")
    #expect(bubble.belongs(to: 1) && !bubble.belongs(to: 2))
    bubble.hear("and tomorrow", turn: 3)
    #expect(bubble.heard == "and tomorrow" && bubble.reply.isEmpty)
    #expect(bubble.belongs(to: 3))
  }
}
