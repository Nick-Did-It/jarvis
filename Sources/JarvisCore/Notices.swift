import Foundation

/// Short lines Jarvis says without being asked, such as a finished agent. They wait until Jarvis
/// is listening and idle, so nothing is said while muted, in Studio mode, on a call or mid-turn.
public struct NoticeQueue: Sendable {
  private struct Notice: Sendable {
    let text: String, since: Instant, deadline: Instant?
    func line(at now: Instant) -> String {
      guard let deadline, now > deadline + .seconds(60) else { return text }
      let minutes = deadline.duration(to: now).components.seconds / 60
      return text + " \(minutes) minute" + (minutes == 1 ? "" : "s") + " late."
    }
  }
  private var waiting = [Notice]()
  public init() {}
  public var isEmpty: Bool { waiting.isEmpty }
  public mutating func add(_ text: String, at now: Instant, deadline: Instant? = nil) {
    waiting.append(.init(text: text, since: now, deadline: deadline))
  }

  public mutating func dismissTimers() {
    waiting.removeAll { $0.deadline != nil }
  }

  public func timerText(at now: Instant) -> String {
    waiting.filter { $0.deadline != nil }.map { $0.line(at: now) }.joined(separator: " ")
  }

  /// `hearing` means there is sound in the room or an open recognition window.
  public mutating func next(
    _ state: AudioState, idleSince: Instant, hearing: Bool, now: Instant
  ) -> String? {
    guard state == .listening, idleSince.duration(to: now) >= .seconds(2),
      let first = waiting.first else { return nil }
    // Let someone finish talking. Music may never pause, so do not wait forever.
    let ready = max(first.since, idleSince)
    if hearing, ready.duration(to: now) < .seconds(15) { return nil }
    defer { waiting = [] }
    return waiting.map { $0.line(at: now) }.joined(separator: " ")
  }
}

extension AudioState {
  public func timerBanner(_ text: String) -> String {
    isMuted && !text.isEmpty ? "Timer done" : text
  }
}
