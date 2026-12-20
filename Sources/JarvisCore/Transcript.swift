import Foundation

/// One recognized word with its place in the recording, in seconds.
public struct HeardWord: Equatable, Sendable {
  public let text: String, start, end: Double
  public init(_ text: String, _ start: Double, _ end: Double) {
    self.text = text
    self.start = start
    self.end = end
  }
}

/// On-device recognition closes a segment after about 1.5 seconds of quiet and starts its text
/// again from nothing. This joins the segments so words before a pause are not lost.
public struct SegmentJoiner: Sendable {
  private var kept = "", closed: (text: String, end: Double)?
  public init() {}

  /// `words` carry times only when a segment closes. With `joins` off, a new segment replaces the
  /// old one, so room talk before the wake word never reaches a request.
  public mutating func add(
    _ text: String, words: [HeardWord] = [], closes: Bool, joins: Bool
  ) -> String {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    // An empty result in the middle of a segment says nothing new. Answering with only the earlier
    // segments would hide the partial that can still rescue this one.
    guard !text.isEmpty else { return closed.map { Self.join(kept, $0.text) } ?? "" }
    let end = words.last?.end ?? 0
    if let last = closed {
      // The final result delivers the last closed segment a second time.
      let repeated = closes && (end > 0 && last.end > 0 ? words[0].start <= last.end : text == last.text)
      if !repeated { kept = joins ? Self.join(kept, last.text) : "" }
      closed = nil
    }
    if closes { closed = (text, end) }
    return Self.join(kept, closed?.text ?? text)
  }

  public static func join(_ a: String, _ b: String) -> String {
    a.isEmpty ? b : b.isEmpty ? a : a + " " + b
  }
}

/// What the bubble shows for the latest request. It lives in memory until someone closes it, a new
/// request starts or the session ends.
public struct Bubble: Equatable, Sendable {
  public private(set) var heard = "", reply = ""
  private var turn: UInt32?
  public init() {}
  public var isEmpty: Bool { heard.isEmpty && reply.isEmpty }

  /// Sound alone starts a turn, so the last request stays until the new one has words.
  /// `exact` keeps a name at the start that would otherwise count as the wake word.
  public mutating func hear(_ text: String, turn: UInt32, exact: Bool = false) {
    let wake = exact ? nil : WakeMatcher().match(text)
    guard !text.isEmpty, wake == nil || wake?.remainder != nil else { return }
    start(turn)
    heard = wake == nil ? text : WakeMatcher.stripPrefix(text)
  }
  public mutating func say(_ words: String, turn: UInt32) {
    guard !words.isEmpty else { return }
    start(turn)
    reply += (reply.isEmpty ? "" : " ") + words
  }
  public mutating func restartReply() { reply = "" }
  public func belongs(to turn: UInt32) -> Bool { self.turn == turn }
  private mutating func start(_ turn: UInt32) {
    if self.turn != turn { self = Bubble() }
    self.turn = turn
  }
}
