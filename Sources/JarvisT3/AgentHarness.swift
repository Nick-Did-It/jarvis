import Foundation
import JarvisCore

public protocol AgentHarness: Sendable {
  func list(_ project: Project) async throws -> [ThreadSummary]
  func question(_ thread: ThreadSummary) async throws -> [String]
  @discardableResult func dispatch(
    _ action: PendingAction, input: ConfirmInput, context: BrainContext, kill: KillSwitch
  ) async throws -> DispatchReceipt
}

public struct DispatchReceipt: Sendable {
  public let threadId: String?
  public let title: String?
  public let reply: String?

  public init(threadId: String?, title: String? = nil, reply: String? = nil) {
    self.threadId = threadId
    self.title = title
    self.reply = reply
  }
}

struct DispatchGate {
  private var used = [UUID: Instant]()

  mutating func consume(
    _ action: PendingAction, _ input: ConfirmInput, _ kill: KillSwitch, _ strictLocalOnly: Bool
  ) throws {
    try Task.checkCancellation()
    used = used.filter { $0.value > .now }
    guard !strictLocalOnly, !kill.isEngaged, used[action.id] == nil,
      resolve(action, input, reprompted: true) == .confirmed
    else { throw ErrorCode.denied }
    used[action.id] = action.createdAt.advanced(by: action.timeout)
  }
}

private struct HarnessSession {
  let thread: ThreadSummary
  let project: Project
  let resumeID: String?
  let reply: String?
}

public actor MultiHarnessRunner: AgentHarness {
  private let config: Config
  private let launcher: any ProcessLauncher
  private let t3: T3Runner
  private var gate = DispatchGate()
  private var sessions: [HarnessSession] = []

  public init(config: Config, launcher: any ProcessLauncher = LocalLauncher()) {
    self.config = config
    self.launcher = launcher
    t3 = T3Runner(path: config.t3Path, launcher: launcher, strictLocalOnly: config.strictLocalOnly)
  }

  private func project(for thread: ThreadSummary) throws -> Project {
    let candidates = config.projects.filter { $0.name == thread.projectId }
    guard candidates.count == 1, let project = candidates.first,
      thread.providerInstanceId == config.harnessKind.rawValue, validID(thread.threadId)
    else { throw ErrorCode.denied }
    return try ProjectRegistry.checked(project)
  }

  private func validID(_ id: String) -> Bool {
    !id.isEmpty && !id.hasPrefix("-") && !id.utf8.contains(0) && id.utf8.count <= 512
  }

  public func list(_ project: Project) async throws -> [ThreadSummary] {
    switch config.harnessKind {
    case .t3: return try await t3.list(project)
    case .custom:
      let data = try await custom("list", project)
      return try Status.decode(data).map { row in
        guard validID(row.threadId), row.providerInstanceId != "claude_api_reviews"
        else { throw ErrorCode.invalid }
        return ThreadSummary(
          id: row.threadId, project: project,
          title: row.title.isEmpty ? project.name : row.title, harness: .custom, source: row)
      }
    default:
      return sessions.filter { $0.project == project }.map(\.thread)
    }
  }

  public func question(_ thread: ThreadSummary) async throws -> [String] {
    switch config.harnessKind {
    case .t3: return try await t3.question(thread)
    case .custom:
      let data = try await custom("read", project(for: thread), id: thread.threadId)
      if let text = try JSONDecoder().decode(Output.self, from: data).text {
        return try Status.chunks(text)
      }
      return try Status.question(data)
    default:
      guard
        let reply = sessions.first(where: {
          $0.thread.threadId == thread.threadId && $0.thread.projectId == thread.projectId
        })?.reply
      else { throw ErrorCode.invalid }
      return try Status.chunks(reply)
    }
  }

  @discardableResult public func dispatch(
    _ action: PendingAction, input: ConfirmInput, context: BrainContext, kill: KillSwitch
  ) async throws -> DispatchReceipt {
    guard !config.strictLocalOnly else { throw ErrorCode.denied }
    if config.harnessKind == .t3 {
      return try await t3.dispatch(action, input: input, context: context, kill: kill)
    }
    let project: Project
    let message: String
    var preset = ""
    var target: ThreadSummary?
    switch action.kind {
    case .t3Start(let plan):
      project = plan.project
      message = plan.message
      preset = plan.preset.rawValue
    case .t3Send(let plan):
      let t = plan.thread
      guard context.threads.contains(t), !t.settled, t.parentThreadId == nil
      else { throw ErrorCode.denied }
      project = try self.project(for: t)
      message = plan.message
      target = t
    case .ui, .control, .agenda: throw ErrorCode.denied
    }
    guard context.projects.contains(project), try ProjectRegistry.checked(project) == project
    else { throw ErrorCode.t3ProjectUnknown }
    let body = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...AgentMessage.limit).contains(body.count) else { throw ErrorCode.invalid }
    try gate.consume(action, input, kill, config.strictLocalOnly)
    if config.harnessKind == .custom {
      let data = try await custom(
        target == nil ? "start" : "reply", project,
        id: target?.threadId ?? "", message: body, preset: preset)
      let output = try JSONDecoder().decode(Output.self, from: data)
      guard let id = output.threadId ?? target?.threadId, validID(id),
        target == nil || target?.threadId == id
      else { throw ErrorCode.invalid }
      return .init(threadId: id, title: output.title ?? target?.title, reply: output.reply)
    }
    return try await runSession(project, target: target, body: body)
  }

  private struct Output: Decodable {
    let threadId, title, reply, text, session_id, conversation_id, result, response: String?
    let is_error: Bool?
  }

  private func custom(
    _ op: String, _ project: Project, id: String = "", message: String = "",
    preset: String = ""
  ) async throws -> Data {
    guard let cli = config.customHarness else { throw ErrorCode.unavailable }
    let data = try JSONEncoder().encode([
      "op": op, "project": project.name, "path": project.path, "preset": preset,
      "threadId": id, "message": message,
    ])
    return try await run(
      cli.executable, cli.args, data, project,
      timeout: op == "list" || op == "read" ? 15 : 180
    ).stdout
  }

  private func run(
    _ path: String, _ args: [String], _ input: Data, _ project: Project,
    timeout: Int
  ) async throws -> ProcessResult {
    guard try ProjectRegistry.checked(project) == project else { throw ErrorCode.t3ProjectUnknown }
    try Task.checkCancellation()
    let result = try await launcher.run(
      executable: CustomHarnessConfig.checkedExecutable(path, args: args), args: args,
      stdin: input,
      env: [
        "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8",
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
      ],
      timeout: .seconds(timeout), cwd: URL(filePath: project.path, directoryHint: .isDirectory))
    try Task.checkCancellation()
    guard result.code == 0 else { throw ErrorCode.unavailable }
    return result
  }

  private func executable(_ name: String) throws -> String {
    if !config.harnessPath.isEmpty { return config.harnessPath }
    let dirs = [NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
    guard
      let path = dirs.map({ $0 + "/" + name }).first(where: FileManager.default.isExecutableFile)
    else { throw ErrorCode.unavailable }
    return path
  }

  private func runSession(_ project: Project, target: ThreadSummary?, body: String)
    async throws -> DispatchReceipt
  {
    let kind = config.harnessKind
    let prior = sessions.first { $0.project == project && $0.thread == target }
    guard target == nil || prior != nil else { throw ErrorCode.denied }
    let binary: String
    var args = ["--print", "--output-format", "json"]
    switch kind {
    case .claudeCode, .antigravity:
      binary = kind == .claudeCode ? "claude" : "agy"
      if let prior {
        guard let id = prior.resumeID else { throw ErrorCode.unavailable }
        args += [kind == .claudeCode ? "--resume" : "--conversation", id]
      } else if kind == .antigravity {
        args += ["--add-dir", project.path]
      }
    case .codex:
      binary = "codex"
      args = ["exec"]
      if let prior {
        // Never fall back to --last for an older session in the same directory.
        guard
          prior.resumeID != nil
            || sessions.first(where: { $0.project.path == project.path })?.thread == target
        else { throw ErrorCode.denied }
        args += ["resume", prior.resumeID ?? "--last"]
      }
      args.append("-")
    default: throw ErrorCode.invalid
    }
    let result = try await run(executable(binary), args, Data(body.utf8), project, timeout: 180)
    let reply: String?
    var resumeID = prior?.resumeID
    let text = String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(
      in: .whitespacesAndNewlines)
    if kind == .codex {
      // Only inspect the CLI banner. A model response must never supply a resume argument.
      for line in String(decoding: result.stderr.prefix(4096), as: UTF8.self).split(separator: "\n")
      {
        if line.hasPrefix("session id: ") {
          let value = String(line.dropFirst("session id: ".count))
          if UUID(uuidString: value) != nil { resumeID = value }
          break
        }
        if line == "user" { break }
      }
      reply = text
    } else if let output = try? JSONDecoder().decode(Output.self, from: result.stdout) {
      guard output.is_error != true else { throw ErrorCode.unavailable }
      resumeID = output.conversation_id ?? output.session_id ?? resumeID
      reply = output.result ?? output.text ?? output.reply ?? output.response
    } else {
      reply = text
    }
    if let resumeID, !validID(resumeID) { throw ErrorCode.invalid }
    let id = target?.threadId ?? resumeID ?? UUID().uuidString
    let title =
      kind == .codex && resumeID == nil
      ? "\(project.name) · latest Codex session (no ID) \(sessions.count + 1)"
      : target?.title ?? "\(project.name) · \(kind.label) \(sessions.count + 1)"
    let thread = ThreadSummary(id: id, project: project, title: title, harness: kind)
    sessions.removeAll { $0.thread.threadId == id && $0.project == project }
    sessions.insert(
      .init(thread: thread, project: project, resumeID: resumeID, reply: reply), at: 0)
    return .init(threadId: id, title: title, reply: reply)
  }
}
