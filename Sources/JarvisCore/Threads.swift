import Foundation

extension ThreadSummary {
  private enum Fields: String, CodingKey {
    case threadId, projectId, title, status, providerInstanceId, model, waitingForInput, settled,
      blockedOnThreadWait, pendingBackgroundTasks, parentThreadId, updatedAt, modelSelection
  }
  private struct Empty: Decodable {}
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Fields.self)
    func str(_ k: Fields) -> String { (try? c.decode(String.self, forKey: k)) ?? "" }
    func bool(_ k: Fields) -> Bool { (try? c.decode(Bool.self, forKey: k)) ?? false }
    threadId = try c.decode(String.self, forKey: .threadId)
    projectId = str(.projectId)
    title = str(.title)
    status = str(.status)
    let selection = try? c.nestedContainer(keyedBy: Fields.self, forKey: .modelSelection)
    providerInstanceId =
      str(.providerInstanceId).isEmpty
      ? (try? selection?.decode(String.self, forKey: .providerInstanceId)) ?? ""
      : str(.providerInstanceId)
    model =
      str(.model).isEmpty
      ? (try? selection?.decode(String.self, forKey: .model)) ?? "" : str(.model)
    waitingForInput = bool(.waitingForInput)
    settled = bool(.settled)
    blockedOnThreadWait = bool(.blockedOnThreadWait)
    pendingBackgroundTaskCount =
      (try? c.decode([Empty].self, forKey: .pendingBackgroundTasks))?.count ?? 0
    parentThreadId = try c.decodeIfPresent(String.self, forKey: .parentThreadId)
    let date = str(.updatedAt)
    updatedAt =
      (try? Date(date, strategy: .iso8601))
      ?? (try? Date(date, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
      ?? .distantPast
  }
}
public enum ThreadMatcher {
  public static func ranked(_ ref: String, _ threads: [ThreadSummary]) -> [(ThreadSummary, Double)]
  {
    func tokens(_ s: String) -> Set<Substring> {
      Set(TextCleaner.normalize(s).split(separator: " "))
    }
    let words = tokens(ref)
    return threads.filter { !$0.settled && $0.parentThreadId == nil }.map { t in
      let title = tokens(t.title)
      return (t, Double(words.intersection(title).count) / Double(max(1, words.union(title).count)))
    }.sorted { $0.1 > $1.1 }
  }
  private static let genericReadWords: Set<Substring> = [
    "this", "that", "thread", "threads", "session", "sessions", "project", "projects", "game",
    "code", "open", "pull", "read", "most", "recent", "latest", "with", "from", "about", "work",
    "working", "just", "started",
  ]

  public enum ReadMatch: Equatable, Sendable {
    case found(ThreadSummary), ambiguous, missing
  }

  // A short project name can identify a long title for a read. Never relax
  // matching for dispatch, and never guess between multiple such titles.
  public static func classifyRead(_ ref: String, _ threads: [ThreadSummary]) -> ReadMatch {
    let name = TextCleaner.normalize(ref)
    guard !name.isEmpty else { return .missing }
    let open = threads.filter { !$0.settled && $0.parentThreadId == nil }
    let hits = open.filter {
      (" " + TextCleaner.normalize($0.title) + " ").contains(" " + name + " ")
    }
    if hits.count == 1, let first = hits.first { return .found(first) }
    if hits.count > 1 {
      let exact = hits.filter { TextCleaner.normalize($0.title) == name }
      if exact.count == 1, let first = exact.first { return .found(first) }
      return .ambiguous
    }
    let list = ranked(ref, open)
    if let best = list.first, best.1 >= 0.5 {
      return (list.count < 2 || best.1 - list[1].1 > 0.1) ? .found(best.0) : .ambiguous
    }
    return .missing
  }
  public static func forRead(_ ref: String, _ threads: [ThreadSummary]) -> ThreadSummary? {
    if case .found(let thread) = classifyRead(ref, threads) { return thread }
    return nil
  }
  public static func byUniqueWord(_ ref: String, _ threads: [ThreadSummary]) -> ThreadSummary? {
    let name = TextCleaner.normalize(ref)
    let open = threads.filter { !$0.settled && $0.parentThreadId == nil }
    let queryWords = Set(name.split(separator: " ").filter {
      $0.count >= 4 && !genericReadWords.contains($0)
    })
    guard !queryWords.isEmpty else { return nil }
    let scored = open.map { thread -> (ThreadSummary, Int) in
      let titleWords = Set(TextCleaner.normalize(thread.title).split(separator: " "))
      return (thread, queryWords.intersection(titleWords).count)
    }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
    guard let best = scored.first, scored.count == 1 || best.1 > scored[1].1 else { return nil }
    return best.0
  }
  public static func match(_ ref: String, _ threads: [ThreadSummary]) -> ThreadSummary? {
    let list = ranked(ref, threads)
    guard let best = list.first, best.1 >= 0.5, list.count < 2 || best.1 - list[1].1 > 0.1 else {
      return nil
    }
    return best.0
  }
}
extension Project {
  var spokenNames: [String] {
    ([name] + aliases).map(TextCleaner.normalize).filter { !$0.isEmpty }
  }
}

extension BrainContext {
  public static let defaultProjectPhrases: Set<String> = [
    "", "default", "most recent", "the most recent one", "recent", "latest", "none", "any", "no project",
  ]

  public var recentProject: Project? {
    var latest: (project: Project, date: Date)?
    for thread in threads where !thread.settled && thread.parentThreadId == nil {
      if let latest, latest.date >= thread.updatedAt { continue }
      // Resolve T3 UUID project IDs through the cache map before falling back to project name.
      let targetName = threadProjects[thread.projectId] ?? thread.projectId
      let candidates = projects.filter { $0.name == targetName }
      if candidates.count == 1 { latest = (candidates[0], thread.updatedAt) }
    }
    return latest?.project
  }

  /// The project a new thread goes to when nobody names one.
  public var defaultProject: Project? {
    if let active = references.activeProject, projects.contains(active) { return active }
    return recentProject ?? (projects.count == 1 ? projects[0] : nil)
  }

  public func project(exactly name: String) -> Project? {
    let name = TextCleaner.normalize(name)
    let found = projects.filter { $0.spokenNames.contains(name) }
    return found.count == 1 ? found[0] : nil
  }

  /// The thread a message may go to. Names must match closely, since this is a send.
  public func sendTarget(_ reference: String) -> ThreadSummary? {
    guard let thread = references.resolve(reference, in: threads),
      harnessKind == .t3
        ? allowedProviders.contains(thread.providerInstanceId)
        : thread.providerInstanceId == harnessKind.rawValue
    else { return nil }
    return thread
  }

  public func project(_ name: String) -> Project? {
    let normalized = TextCleaner.normalize(name)
    let names = projects.map(\.spokenNames)
    func exact(_ value: String) -> [Int] { names.indices.filter { names[$0].contains(value) } }
    let direct = exact(normalized)
    if !direct.isEmpty { return direct.count == 1 ? projects[direct[0]] : nil }

    let filler: Set<Substring> = ["in", "the", "project", "repo", "folder", "my"]
    var words = normalized.split(separator: " ")[...]
    while let word = words.first, filler.contains(word) { words.removeFirst() }
    while let word = words.last, filler.contains(word) { words.removeLast() }
    let stripped = words.joined(separator: " ")
    let clean = exact(stripped)
    if !clean.isEmpty { return clean.count == 1 ? projects[clean[0]] : nil }

    let input = Array(stripped)
    guard input.count >= 4 else { return nil }
    let limit = input.count >= 6 ? 2 : 1
    var best = limit + 1
    var match: Project?
    for index in names.indices {
      let distance = names[index].map { Self.distance(input, $0, limit: limit) }.min() ?? limit + 1
      if distance < best {
        best = distance
        match = projects[index]
      } else if distance == best {
        match = nil
      }
    }
    return match
  }

  // Only cells within the allowed edit distance of the diagonal can affect a match.
  private static func distance(_ input: [Character], _ name: String, limit: Int) -> Int {
    let miss = limit + 1
    guard abs(input.count - name.count) <= limit else { return miss }
    var previous = Array(0...input.count)
    var row = previous
    for (offset, letter) in name.enumerated() {
      let i = offset + 1
      let low = max(1, i - limit), high = min(input.count, i + limit)
      row[low - 1] = low == 1 ? i : miss
      if high < input.count { row[high + 1] = miss }
      for j in low...high {
        row[j] = min(previous[j] + 1, row[j - 1] + 1,
          previous[j - 1] + (letter == input[j - 1] ? 0 : 1))
      }
      swap(&row, &previous)
    }
    return previous[input.count]
  }
}
