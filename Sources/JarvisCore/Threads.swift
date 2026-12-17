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
  // A short project name can identify a long title for a read. Never relax
  // matching for dispatch, and never guess between multiple such titles.
  public static func forRead(_ ref: String, _ threads: [ThreadSummary]) -> ThreadSummary? {
    let name = TextCleaner.normalize(ref)
    guard !name.isEmpty else { return nil }
    let hits = threads.filter {
      !$0.settled && $0.parentThreadId == nil
        && (" " + TextCleaner.normalize($0.title) + " ").contains(" " + name + " ")
    }
    if hits.count == 1 { return hits.first }
    if hits.count > 1 {
      let exact = hits.filter { TextCleaner.normalize($0.title) == name }
      return exact.count == 1 ? exact.first : nil
    }
    return match(ref, threads)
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
