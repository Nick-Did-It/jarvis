import Foundation

// Only coordinator dialogue belongs here. Coding agent message bodies and Computer Use
// output have a separate, local-only speech buffer.
public struct Conversation: Sendable {
  public struct Exchange: Sendable, Equatable {
    public let user, assistant: String
  }
  public var lastThreads: [ThreadSummary] = [] { didSet { announcedThread = nil } }
  public var activeThread: ThreadSummary? { didSet { announcedThread = nil } }
  /// The thread Jarvis just spoke up about. Only reads use it, so "tell it to" keeps its target.
  public var announcedThread: ThreadSummary?
  public var activeProject: Project?
  public var lastToolName: String?

  // Never add the pending dictation to model history.
  private var draft: (preset: Preset, message: String, retried: Bool, origin: TurnOrigin)?
  /// Who could have spoken the waiting message. Naming the project does not make it more trusted.
  public var draftOrigin: TurnOrigin? { draft?.origin }
  public mutating func requestProject(
    _ preset: Preset, message: String, origin: TurnOrigin = .roomAudio
  ) -> String {
    draft = (preset, message, false, origin)
    return "Which project should I start that thread in?"
  }
  public mutating func takeDraft(
    _ answer: String, projects: [Project], recentThreads: [ThreadSummary] = [],
    threadProjects: [String: String] = [:]
  ) -> T3StartPlan? {
    guard let draft else { return nil }
    let name = TextCleaner.normalize(answer)
    if ["no", "cancel"].contains(name) {
      self.draft = nil
      return nil
    }
    let context = BrainContext(projects, recentThreads, threadProjects: threadProjects)
    let project: Project?
    if !name.isEmpty && (BrainContext.defaultProjectPhrases.contains(name)
      || ["first", "doesnt need a project"].contains(name)) {
      project = context.recentProject ?? projects.first
    } else if let direct = context.project(name) {
      project = direct
    } else {
      let padded = " " + name + " "
      let mentioned = projects.filter {
        $0.spokenNames.contains { padded.contains(" " + $0 + " ") }
      }
      project = mentioned.count == 1 ? mentioned.first : nil
    }
    guard let project else {
      if draft.retried { self.draft = nil } else { self.draft?.retried = true }
      return nil
    }
    self.draft = nil
    return T3StartPlan(project, draft.preset, draft.message)
  }
  public var hasDraft: Bool { draft != nil }

  public func listed(_ index: Int, fallback threads: [ThreadSummary]) -> ThreadSummary? {
    guard index >= 0 else { return nil }
    let scope = lastThreads.isEmpty ? threads.filter { $0.waitingForInput } : lastThreads
    return scope.dropFirst(index).first
  }

  /// "Read the question" without a number means a thread that is waiting, heard most recently if possible.
  public func waitingQuestion(in threads: [ThreadSummary]) -> ThreadSummary? {
    let waiting = threads.filter { $0.waitingForInput }
    if let announcedThread, let asked = waiting.first(where: {
      $0.threadId == announcedThread.threadId && $0.projectId == announcedThread.projectId
    }) { return asked }
    return waiting.first { thread in
      lastThreads.contains {
        $0.threadId == thread.threadId && $0.projectId == thread.projectId
      }
    } ?? waiting.first
  }

  static let recentReferences: Set<String> = [
    "latest reply", "latest", "latest thread", "the latest thread", "latest session",
    "the latest session", "most recent", "most recent thread", "the most recent thread",
    "most recent session", "the most recent session", "the thread we just started",
    "thread we just started", "the session we just started", "session we just started",
    "new thread", "the new thread", "new session", "the new session",
  ]

  public func resolve(
    _ reference: String, in threads: [ThreadSummary], read: Bool = false,
    projects: [Project] = [], threadProjects: [String: String] = [:]
  ) -> ThreadSummary? {
    let name = TextCleaner.normalize(reference)
    if read, Self.recentReferences.contains(name) {
      let available = threads.filter { !$0.settled && $0.parentThreadId == nil }
      let recent = announcedThread ?? activeThread
      return available.first {
        $0.threadId == recent?.threadId && $0.projectId == recent?.projectId
      } ?? available.max { $0.updatedAt < $1.updatedAt }
    }
    let target: ThreadSummary?
    switch name {
    case "it", "that", "that session", "this session", "that thread", "that one", "this thread", "this one":
      target = (read ? announcedThread : nil) ?? activeThread
        ?? (lastThreads.count == 1 ? lastThreads.first : nil)
    case "first", "first one", "the first one", "1": target = listed(0, fallback: threads)
    case "second", "second one", "the second one", "2": target = listed(1, fallback: threads)
    case "third", "third one", "the third one", "3": target = listed(2, fallback: threads)
    default:
      if !read { return ThreadMatcher.match(reference, threads) }
      switch ThreadMatcher.classifyRead(reference, threads) {
      case .found(let matched): return matched
      case .ambiguous: return nil
      case .missing: break
      }
      if !projects.isEmpty,
        let project = BrainContext(projects, threads, threadProjects: threadProjects).project(reference)
      {
        let candidates = threads.filter {
          !$0.settled && $0.parentThreadId == nil
            && (threadProjects[$0.projectId] ?? $0.projectId) == project.name
        }.sorted { $0.updatedAt > $1.updatedAt }
        if let newest = candidates.first,
          candidates.count == 1 || newest.updatedAt > candidates[1].updatedAt
        {
          return newest
        }
        return nil
      }
      return ThreadMatcher.byUniqueWord(reference, threads)
    }
    guard let target else { return nil }
    return threads.first {
      $0.threadId == target.threadId && $0.projectId == target.projectId && !$0.settled && $0.parentThreadId == nil
    }
  }

  // Call only after dispatch succeeds. Neither the dictation nor the agent's reply belongs here.
  public mutating func recordDelivery(
    _ action: PendingAction, startedThreadID: String? = nil
  ) -> String {
    switch action.kind {
    case .t3Start(let plan):
      let agent = action.harnessKind == .t3 ? plan.preset.rawValue.capitalized : action.harnessKind.label
      let target = "\(agent) thread in \(plan.project.name)"
      append("Start " + target, "Started " + target + ".")
      pendingThreadID = action.harnessKind == .t3 ? startedThreadID : nil
      activeProject = plan.project
      activeThread = nil
      lastThreads = []
      return "Started in \(plan.project.name)."
    case .t3Send(let plan):
      pendingThreadID = nil
      append("Reply to " + plan.thread.title, "Sent reply to " + plan.thread.title + ".")
      activeThread = plan.thread
      return "Sent."
    case .ui, .control, .agenda: return ""
    }
  }

  // A follow-up may arrive before this lookup. A new delivery or reset supersedes it.
  private var pendingThreadID: String?
  public mutating func attachStartedThread(_ thread: ThreadSummary) {
    guard activeThread == nil, thread.parentThreadId == nil, pendingThreadID == thread.threadId
    else { return }
    pendingThreadID = nil
    activeThread = thread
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
    // A long thought would otherwise be sent again with each of the next ten requests.
    turns.append(.init(user: String(user.prefix(4000)), assistant: String(assistant.prefix(4000))))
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
