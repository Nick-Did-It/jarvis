import Foundation
import JarvisCore

public struct AgentNotice: Equatable, Sendable {
  public enum Outcome: Sendable { case finished, failed, stopped, waiting }
  public let thread: ThreadSummary, outcome: Outcome
}

/// Notices when a coding thread stops working. It compares the summaries Jarvis already fetches
/// and keeps thread IDs in memory only.
public struct AgentWatch: Sendable {
  private enum Phase: Equatable { case working, paused(AgentNotice.Outcome) }
  // Custom harnesses only promise IDs that are unique inside one project.
  private struct Key: Hashable {
    let project, thread: String
    init(_ thread: ThreadSummary) { (project, self.thread) = (thread.projectId, thread.threadId) }
  }
  private var last = [Key: Phase]()
  private var followed = [Key: Project]()
  public init() {}
  /// Projects holding a thread someone asked about.
  public var projects: [Project] {
    followed.values.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
  }

  // Nil for a status this version does not know, which neither starts nor ends anything.
  private static func phase(_ thread: ThreadSummary) -> Phase? {
    switch bucket(thread, now: thread.updatedAt) {
    case .waitingOnUser: return .paused(.waiting)
    case .working: return .working
    case .recentlyFinished, .other: break
    }
    switch thread.status {
    case "completed", "idle": return .paused(.finished)
    case "failed": return .paused(.failed)
    case "interrupted": return .paused(.stopped)
    default: return nil
    }
  }

  /// The list can be a minute old, so a thread that looks finished is followed as well. It may
  /// already be running again.
  public mutating func follow(_ thread: ThreadSummary, in project: Project) {
    followed[Key(thread)] = project
    last[Key(thread)] = Self.phase(thread) ?? .working
  }
  public static func isWorking(_ thread: ThreadSummary) -> Bool { phase(thread) == .working }
  public static func promise(_ thread: ThreadSummary) -> String {
    switch phase(thread) {
    case .working, nil: return "I'll tell you when \(title(thread)) is done."
    case .paused(.waiting): return "\(title(thread)) is waiting on you. I'll tell you when it's done."
    case .paused:
      return "\(title(thread)) wasn't working when I last checked. I'll tell you if it runs and finishes."
    }
  }
  public mutating func unfollowAll() { followed = [:] }

  public mutating func update(_ threads: [ThreadSummary], everyAgent: Bool) -> [AgentNotice] {
    var notices = [AgentNotice]()
    for thread in threads where thread.parentThreadId == nil {
      guard let phase = Self.phase(thread) else { continue }
      let key = Key(thread)
      let previous = last.updateValue(phase, forKey: key)
      guard case .paused(let outcome) = phase, previous != phase else { continue }
      let asked = followed[key] != nil
      // A question can be answered and the work finished between two looks.
      guard previous == .working || previous == .paused(.waiting) || asked else { continue }
      guard asked || (everyAgent && !thread.settled && outcome != .stopped) else { continue }
      if outcome != .waiting { followed[key] = nil }
      notices.append(.init(thread: thread, outcome: outcome))
    }
    return notices
  }

  public static func title(_ thread: ThreadSummary) -> String {
    let hidden = CharacterSet.controlCharacters.union(.illegalCharacters)
    let plain = String(String.UnicodeScalarView(thread.title.unicodeScalars.map {
      hidden.contains($0) ? " " : $0
    }))
    let title = TextCleaner.clean(plain)
    guard title.count > 60 else { return title.isEmpty ? "An agent" : title }
    let short = title.prefix(60)
    return String(short[..<(short.lastIndex(of: " ") ?? short.endIndex)])
  }
  public static func text(_ notices: [AgentNotice]) -> String {
    func names(_ group: [AgentNotice]) -> String {
      let titles = group.prefix(3).map { title($0.thread) }
      if group.count > 3 { return titles.joined(separator: ", ") + " and \(group.count - 3) more" }
      return titles.count < 2 ? titles.joined()
        : titles.dropLast().joined(separator: ", ") + " and " + titles[titles.count - 1]
    }
    let phrases: [(AgentNotice.Outcome, String, String)] = [
      (.finished, "finished", "finished"), (.failed, "failed", "failed"),
      (.stopped, "stopped before finishing", "stopped before finishing"),
      (.waiting, "is waiting on you", "are waiting on you"),
    ]
    return phrases.compactMap { outcome, one, many in
      let group = notices.filter { $0.outcome == outcome }
      if group.isEmpty { return nil }
      return group.count == 1 ? "\(names(group)) \(one)."
        : "\(group.count) agents \(many): \(names(group))."
    }.joined(separator: " ")
  }
}
