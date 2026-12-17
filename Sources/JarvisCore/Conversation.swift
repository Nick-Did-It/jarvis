import Foundation

// Only coordinator dialogue belongs here. Coding agent message bodies and Computer Use
// output have a separate, local-only speech buffer.
public struct Conversation: Sendable {
  public struct Exchange: Sendable, Equatable {
    public let user, assistant: String
  }
  public var lastThreads: [ThreadSummary] = []
  public var activeThread: ThreadSummary?
  public var activeProject: Project?
  public var lastToolName: String?

  // One-turn clarification only. Never add the pending dictation to model history.
  private var draft: (preset: Preset, message: String)?
  public mutating func requestProject(_ preset: Preset, message: String) -> String {
    draft = (preset, message)
    return "Which project should I start that thread in?"
  }
  public mutating func takeDraft(_ answer: String, projects: [Project]) -> T3StartPlan? {
    defer { draft = nil }
    guard let draft else { return nil }
    let name = TextCleaner.normalize(answer)
    let context = BrainContext(projects)
    guard let project = context.project(name)
      ?? (name.hasPrefix("in ") ? context.project(String(name.dropFirst(3))) : nil)
    else { return nil }
    return T3StartPlan(project, draft.preset, draft.message)
  }
  public var hasDraft: Bool { draft != nil }

  public func listed(_ index: Int, fallback threads: [ThreadSummary]) -> ThreadSummary? {
    guard index >= 0 else { return nil }
    let scope = lastThreads.isEmpty ? threads.filter { $0.waitingForInput } : lastThreads
    return scope.dropFirst(index).first
  }

  public func resolve(_ reference: String, in threads: [ThreadSummary], read: Bool = false)
    -> ThreadSummary?
  {
    let target: ThreadSummary?
    switch TextCleaner.normalize(reference) {
    case "latest reply" where read:
      let available = threads.filter { !$0.settled && $0.parentThreadId == nil }
      return available.first {
        $0.threadId == activeThread?.threadId && $0.projectId == activeThread?.projectId
      } ?? available.max { $0.updatedAt < $1.updatedAt }
    case "it", "that", "that session", "this session", "that thread", "that one", "this thread", "this one":
      target = activeThread ?? (lastThreads.count == 1 ? lastThreads.first : nil)
    case "first", "first one", "the first one", "1": target = listed(0, fallback: threads)
    case "second", "second one", "the second one", "2": target = listed(1, fallback: threads)
    case "third", "third one", "the third one", "3": target = listed(2, fallback: threads)
    default:
      return read
        ? ThreadMatcher.forRead(reference, threads) : ThreadMatcher.match(reference, threads)
    }
    guard let target else { return nil }
    return threads.first {
      $0.threadId == target.threadId && $0.projectId == target.projectId && !$0.settled && $0.parentThreadId == nil
    }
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
    self = Conversation()
  }
}
