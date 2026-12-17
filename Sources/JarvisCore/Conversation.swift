import Foundation

// Only coordinator dialogue belongs here. T3 message bodies and Computer Use
// output have a separate, local-only speech buffer.
public struct Conversation: Sendable {
  public struct Exchange: Sendable, Equatable {
    public let user, assistant: String
  }
  private var turns = [Exchange]()
  private var lastActivity: Instant?
  public init() {}
  public mutating func touch(at now: Instant = .now) {
    if let lastActivity, lastActivity.duration(to: now) >= .seconds(300) { clear() }
    lastActivity = now
  }
  public mutating func append(_ user: String, _ assistant: String, at now: Instant = .now) {
    touch(at: now)
    turns.append(.init(user: user, assistant: assistant))
    turns = Array(turns.suffix(10))
  }
  public mutating func history(at now: Instant = .now) -> [Exchange] {
    if let lastActivity, lastActivity.duration(to: now) >= .seconds(300) { clear() }
    return turns
  }
  public mutating func clear() {
    turns = []
    lastActivity = nil
  }
}
