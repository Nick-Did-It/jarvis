import Foundation
import JarvisCore

public struct LocalLauncher: ProcessLauncher {
  public init() {}
  public func run(
    executable: URL, args: [String], stdin: Data?, env: [String: String], timeout: Duration
  ) async throws -> ProcessResult {
    let p = Process()
    let out = Pipe()
    let err = Pipe()
    let input = Pipe()
    p.executableURL = executable
    p.arguments = args
    p.environment = env
    p.standardOutput = out
    p.standardError = err
    p.standardInput = input
    try Task.checkCancellation()
    try p.run()
    async let stdout = Task.detached { try out.fileHandleForReading.readToEnd() ?? Data() }.value
    async let stderr = Task.detached { try err.fileHandleForReading.readToEnd() ?? Data() }.value
    let writer = Task.detached {
      defer { try? input.fileHandleForWriting.close() }
      if let stdin { try input.fileHandleForWriting.write(contentsOf: stdin) }
    }
    let end = Instant.now.advanced(by: timeout)
    while p.isRunning {
      if Task.isCancelled || Instant.now >= end {
        p.terminate()
        await Task.detached {
          try? await Task.sleep(for: .seconds(1))
          if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }.value
        throw ErrorCode.timeout
      }
      try? await Task.sleep(for: .milliseconds(20))
    }
    try await writer.value
    return try await ProcessResult(p.terminationStatus, stdout, stderr)
  }
}
public enum ProjectRegistry {
  public static func checked(_ p: Project, home: String = NSHomeDirectory()) throws -> Project {
    guard let real = realpath(p.path, nil) else { throw ErrorCode.t3ProjectUnknown }
    defer { free(real) }
    let path = String(cString: real)
    guard path.hasPrefix(URL(filePath: home).resolvingSymlinksInPath().path + "/") else {
      throw ErrorCode.t3ProjectUnknown
    }
    return Project(p.name, path, aliases: p.aliases)
  }
}
enum T3CommandBuilder {
  static func provider(_ s: String) throws {
    guard s != "claude_api_reviews", allowedProviders.contains(s) else { throw ErrorCode.denied }
  }
  static func build(_ kind: PendingAction.Kind, context: BrainContext) throws -> ([String], Data) {
    let args: [String]
    let text: String
    switch kind {
    case .t3Start(let p):
      guard context.projects.contains(p.project),
        try ProjectRegistry.checked(p.project) == p.project
      else { throw ErrorCode.t3ProjectUnknown }
      let m = p.preset
      try provider(m.provider)
      args = [
        "thread", "start", "--json", "--generate-title", "--provider", m.provider, "--model",
        m.model, "--option", m.option, p.project.path, "-",
      ]
      text = p.message
    case .t3Send(let p):
      let t = p.thread
      guard context.threads.contains(t), !t.settled, t.parentThreadId == nil, !t.threadId.isEmpty,
        !t.threadId.hasPrefix("-")
      else { throw ErrorCode.denied }
      try provider(t.providerInstanceId)
      args = ["thread", "send", "--json", t.threadId, "-"]
      text = p.message
    default: throw ErrorCode.denied
    }
    let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...2000).contains(body.count) else { throw ErrorCode.invalid }
    return (args, Data(body.utf8))
  }
}
public actor T3Runner {
  let launcher: any ProcessLauncher, path: URL
  public init(
    path: String = NSHomeDirectory() + "/.local/bin/t3",
    launcher: any ProcessLauncher = LocalLauncher()
  ) {
    self.launcher = launcher
    self.path = URL(filePath: path)
  }
  func run(_ args: [String], _ input: Data? = nil, seconds: Int) async throws -> Data {
    let result = try await launcher.run(
      executable: path, args: args, stdin: input,
      env: ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
      timeout: .seconds(seconds))
    let err = String(decoding: result.stderr, as: UTF8.self)
    if result.code != 0 || err.contains("No T3 Code project matches") {
      if ["connect", "server", "ECONN"].contains(where: err.contains) {
        throw ErrorCode.t3ServerDown
      }
      throw ErrorCode.t3ProjectUnknown
    }
    return result.stdout
  }
  func list(_ project: Project) async throws -> [ThreadSummary] {
    try Status.decode(
      await run(["thread", "list", "--json", "--project", project.path], seconds: 20))
  }
  public func question(_ thread: ThreadSummary) async throws -> [String] {
    guard !thread.threadId.hasPrefix("-") else { throw ErrorCode.invalid }
    return try Status.question(
      await run(["thread", "show", "--messages", "1", "--json", thread.threadId], seconds: 5))
  }
  private var used = [UUID: Instant]()
  @discardableResult public func dispatch(
    _ action: PendingAction, input: ConfirmInput, context: BrainContext, kill: KillSwitch
  ) async throws -> String? {
    let (args, data) = try T3CommandBuilder.build(action.kind, context: context)
    used = used.filter { $0.value > .now }
    guard resolve(action, input, reprompted: true) == .confirmed, !kill.isEngaged,
      used[action.id] == nil
    else { throw ErrorCode.denied }
    try Task.checkCancellation()
    used[action.id] = action.createdAt.advanced(by: action.timeout)
    let receipt = try await run(args, data, seconds: 15)
    if case .t3Send(let plan) = action.kind { return plan.thread.threadId }
    // An unreadable receipt must never retry a successful write or guess the newest thread.
    struct Receipt: Decodable { let threadId: String }
    return try? JSONDecoder().decode(Receipt.self, from: receipt).threadId
  }
}
