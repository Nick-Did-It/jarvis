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
extension BrainContext {
  public func project(_ name: String) -> Project? {
    let filtered = projects.filter {
      ([$0.name] + $0.aliases).map(TextCleaner.normalize).contains(TextCleaner.normalize(name))
    }
    return filtered.count == 1 ? filtered.first : nil
  }
}
