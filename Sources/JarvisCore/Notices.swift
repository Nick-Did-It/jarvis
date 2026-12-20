import Foundation

/// Short lines Jarvis says without being asked, such as a finished agent. They wait until Jarvis
/// is listening and idle, so nothing is said while muted, in Studio mode, on a call or mid-turn.
public struct NoticeQueue: Sendable {
  private var waiting = [(text: String, since: Instant)]()
  public init() {}
  public var isEmpty: Bool { waiting.isEmpty }
  public mutating func add(_ text: String, at now: Instant) { waiting.append((text, now)) }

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
    return waiting.map(\.text).joined(separator: " ")
  }
}
