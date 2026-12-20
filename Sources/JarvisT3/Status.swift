import Foundation
import JarvisCore

public func bucket(_ t: ThreadSummary, now: Date) -> ThreadBucket {
  if t.parentThreadId != nil { return .other }
  if t.waitingForInput { return .waitingOnUser }
  if t.status == "running" || (t.status == "waiting" && t.pendingBackgroundTaskCount > 0)
    || t.blockedOnThreadWait
  {
    return .working
  }
  if ["completed", "failed", "interrupted"].contains(t.status), !t.settled,
    (0...21600).contains(now.timeIntervalSince(t.updatedAt))
  {
    return .recentlyFinished
  }
  return .other
}
public enum Status {
  static func decode(_ data: Data) throws -> [ThreadSummary] {
    struct Envelope: Decodable { let threads: [ThreadSummary] }
    let decoder = JSONDecoder()
    if let list = try? decoder.decode([ThreadSummary].self, from: data) { return list }
    return try decoder.decode(Envelope.self, from: data).threads
  }
  static func question(_ data: Data) throws -> [String] {
    let obj = try JSONSerialization.jsonObject(with: data)
    let dict = obj as? [String: Any]
    let list =
      (dict?["messages"] ?? (dict?["thread"] as? [String: Any])?["messages"] ?? obj)
      as? [[String: Any]]
    guard let msg = list?.last(where: { $0["role"] as? String == "assistant" }),
      let body = (msg["text"] ?? msg["content"]) as? String
    else { throw ErrorCode.invalid }
    return try chunks(body)
  }
  static func chunks(_ body: String) throws -> [String] {
    var chunker = SentenceChunker()
    let parts = chunker.delta(TextCleaner.clean(body)) + chunker.finish()
    guard !parts.isEmpty else { throw ErrorCode.invalid }
    return parts
  }
  public static func promptLines(_ threads: [ThreadSummary], now: Date = Date()) -> [String] {
    let groups = Dictionary(
      grouping: threads.filter { !$0.settled }.sorted { $0.updatedAt > $1.updatedAt }
    ) {
      bucket($0, now: now)
    }
    let labels: [(ThreadBucket, String)] = [
      (.waitingOnUser, "waiting"), (.working, "working"), (.recentlyFinished, "finished"),
    ]
    return labels.flatMap { group, label in
      (groups[group] ?? []).prefix(4).map { t -> String in
        let minutes = max(0, Int(now.timeIntervalSince(t.updatedAt) / 60))
        let age = minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h"
        let title = TextCleaner.oneLine(t.title).prefix(64)
        return "[\(label)] \(title) (\(age) ago)"
      }
    }
  }

  public static func report(
    _ threads: [ThreadSummary], now: Date = Date(), query: T3StatusQuery = .all,
    stale: Bool = false, partial: Bool = false
  ) -> (summary: String, listed: [ThreadSummary]) {
    var listed = [ThreadSummary]()
    let sorted = threads.sorted { $0.updatedAt > $1.updatedAt }
    let groups = Dictionary(grouping: sorted) { bucket($0, now: now) }
    let working = groups[.working] ?? []
    let wait = groups[.waitingOnUser] ?? []
    let finished = groups[.recentlyFinished] ?? []
    var lines = [String]()
    if stale { lines.append("Last known status.") }
    if partial { lines.append("Some projects haven't reported.") }
    if query == .all || query == .working, !partial || !working.isEmpty {
      listed += working.prefix(3)
      lines.append(
        "\(working.count) working"
          + (working.isEmpty
            ? "." : ": " + working.prefix(3).map(\.title).joined(separator: ", ") + "."))
    }
    if query == .all || query == .waiting, !partial || !wait.isEmpty {
      listed += wait.prefix(3)
      lines.append(
        "\(wait.count) waiting on you"
          + (wait.isEmpty ? "." : ": " + wait.prefix(3).map(\.title).joined(separator: ", ") + "."))
    }
    if query == .all || query == .finished, !partial || !finished.isEmpty {
      listed += finished.prefix(query == .finished ? 3 : 2)
      lines.append(
        "\(finished.count) finished in the last six hours"
          + (finished.isEmpty
            ? "."
            : ", latest: "
              + finished.prefix(query == .finished ? 3 : 2).map(\.title).joined(
                separator: ", ") + "."))
    }
    if partial && listed.isEmpty {
      let empty = switch query {
      case .working: "No active threads"
      case .waiting: "Nothing waiting on you"
      case .finished: "No threads finished in the last six hours"
      case .all: "No active, waiting or recently finished threads"
      }
      lines.append(empty + " in the projects that reported.")
    }
    return (lines.joined(separator: " "), listed)
  }

  public static func summary(
    _ threads: [ThreadSummary], now: Date = Date(), query: T3StatusQuery = .all
  ) -> String {
    report(threads, now: now, query: query).summary
  }
}
public actor T3StatusCache {
  private var flight: Task<Void, Never>?, generation = UUID(), entries = [String: Entry]()
  private var lastError: ErrorCode?
  private var completedRefresh = false
  private struct Entry { let project: Project, threads: [ThreadSummary], date: Date }
  private let runner: any AgentHarness
  private let now: @Sendable () -> Date
  public init(_ runner: any AgentHarness, now: @escaping @Sendable () -> Date = Date.init) {
    self.runner = runner
    self.now = now
  }
  public func cancelRefresh() {
    flight?.cancel()
    flight = nil
    generation = UUID()
  }
  public func clear() {
    cancelRefresh()
    entries.removeAll()
    lastError = nil
    completedRefresh = false
  }
  // A refresh that began before dispatch cannot reliably include the new ID.
  public func startedThread(_ id: String, in project: Project) async -> ThreadSummary? {
    if let flight { await flight.value }
    guard !Task.isCancelled else { return nil }
    await refresh([project], background: false, partial: true)
    return entries[project.name]?.threads.first { $0.threadId == id && $0.parentThreadId == nil }
  }
  public func project(for thread: ThreadSummary) -> Project? {
    entries.values.first { entry in
      entry.threads.contains { $0.threadId == thread.threadId && $0.projectId == thread.projectId }
    }?.project
  }
  public func context() -> BrainContext {
    var projectByID = [String: String]()
    for entry in entries.values {
      for thread in entry.threads {
        projectByID[thread.projectId] = entry.project.name
      }
    }
    return .init(
      entries.values.map(\.project),
      entries.values.flatMap(\.threads).filter { $0.parentThreadId == nil }.sorted {
        $0.updatedAt > $1.updatedAt
      },
      threadProjects: projectByID)
  }
  /// `partial` marks a look at a few projects, which must not count as having seen them all.
  public func refresh(
    _ projects: [Project], background: Bool = true, lockFiles: [String] = [], partial: Bool = false
  ) async {
    if let flight {
      await flight.value
      return
    }
    let id = generation
    lastError = nil
    let task = Task {
      @Sendable func paused() -> Bool { background && HeavyLockReader.held(paths: lockFiles) }
      // Bounded parallel fan-out (4 concurrent CLI runs) keeps cold cache refresh fast.
      let maxConcurrent = 4
      await withTaskGroup(of: (String, Result<Entry, ErrorCode>).self) { group in
        var next = 0
        func enqueue() {
          guard next < projects.count, !Task.isCancelled, !paused()
          else { return }
          let p = projects[next]
          next += 1
          group.addTask { [runner, now] in
            guard !Task.isCancelled, !paused() else {
              return (p.name, .failure(.unavailable))
            }
            do {
              let checked = try ProjectRegistry.checked(p)
              let list = try await runner.list(checked)
              return (p.name, .success(Entry(project: checked, threads: list, date: now())))
            } catch { return (p.name, .failure(error as? ErrorCode ?? .invalid)) }
          }
        }
        for _ in 0..<min(maxConcurrent, projects.count) { enqueue() }
        for await (name, result) in group {
          guard generation == id else {
            group.cancelAll()
            return
          }
          switch result {
          case .success(let entry): entries[name] = entry
          case .failure(let error):
            if lastError == nil || lastError == .t3ProjectUnknown { lastError = error }
            if error == .t3ProjectUnknown { entries[name] = nil }
          }
          enqueue()
        }
      }
      if generation == id && !paused() && !partial { completedRefresh = true }
    }
    flight = task
    await task.value
    if generation == id { flight = nil }
  }
  private func oldestAge() -> TimeInterval {
    now().timeIntervalSince(entries.values.map(\.date).min() ?? .distantPast)
  }
  public func status(_ projects: [Project], lockFiles: [String] = []) async throws
    -> (threads: [ThreadSummary], stale: Bool, partial: Bool)
  {
    // Only spoken summaries can use a partial list. Thread lookups still use read().
    let names = Set(projects.map(\.name))
    func recent() -> [Entry] {
      let time = now()
      // Allow two extra one-minute refresh cycles beyond the normal three-minute wait threshold.
      return entries.values.filter {
        names.contains($0.project.name) && (0...300).contains(time.timeIntervalSince($0.date))
      }
    }
    var usable = recent()
    if usable.isEmpty || (!completedRefresh && flight != nil && usable.count < projects.count) {
      // A small empty project may arrive first during wake prefetch. Give the rest
      // two seconds, retaining the full five-second deadline for an empty cache.
      let partialDeadline = Instant.now.advanced(by: .seconds(2))
      try await waitForRefresh(projects, for: .seconds(5)) {
        Instant.now >= partialDeadline && !recent().isEmpty
      }
      usable = recent()
      guard !usable.isEmpty else {
        if flight != nil { throw ErrorCode.timeout }
        throw lastError ?? ErrorCode.t3ProjectUnknown
      }
    } else if flight == nil, oldestAge() > 180 || !completedRefresh {
      Task { await refresh(projects, lockFiles: lockFiles) }
    }
    let partial = usable.count < projects.count
    let stale = usable.contains { now().timeIntervalSince($0.date) > 30 }
    return (usable.flatMap(\.threads).filter { $0.parentThreadId == nil }, stale, partial)
  }
  private func waitForRefresh(
    _ projects: [Project], for limit: Duration, until ready: () -> Bool
  ) async throws {
    let end = Instant.now.advanced(by: limit)
    if flight == nil { Task { await refresh(projects, background: false) } }
    repeat {
      try await Task.sleep(for: .milliseconds(40))
    } while flight != nil && !ready() && Instant.now < end
  }
  public func read(_ projects: [Project], maxAge: Double = 180) async throws -> (BrainContext, Bool) {
    func outdated() -> Bool { !completedRefresh || oldestAge() > maxAge || entries.isEmpty }
    if outdated() {
      let start = Instant.now, joined = flight != nil
      try await waitForRefresh(projects, for: .seconds(5)) { false }
      // The refresh already running may have covered only a thread someone asked about.
      if joined, flight == nil, outdated() {
        try await waitForRefresh(projects, for: .seconds(5) - start.duration(to: .now)) { false }
      }
    }
    guard !entries.isEmpty else {
      if flight != nil { throw ErrorCode.timeout }
      throw lastError ?? ErrorCode.t3ProjectUnknown
    }
    return (context(), oldestAge() > 30)
  }
}
