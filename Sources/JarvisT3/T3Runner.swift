import Foundation
import JarvisCore

public struct LocalLauncher: ProcessLauncher {
  static let outputLimit = 4 * 1024 * 1024
  public init() {}
  public func run(
    executable: URL, args: [String], stdin: Data?, env: [String: String], timeout: Duration, cwd: URL? = nil
  ) async throws -> ProcessResult {
    let p = Process()
    let out = Pipe()
    let err = Pipe()
    let input = Pipe()
    p.currentDirectoryURL = cwd
    p.executableURL = executable
    p.arguments = args
    p.environment = env
    p.standardOutput = out
    p.standardError = err
    p.standardInput = input
    let writer = input.fileHandleForWriting
    let readers = [out.fileHandleForReading, err.fileHandleForReading]
    for handle in readers + [writer] {
      guard fcntl(handle.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else {
        throw ErrorCode.unavailable
      }
    }
    guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw ErrorCode.unavailable }
    try Task.checkCancellation()
    let deadline = Instant.now.advanced(by: timeout)
    try p.run()
    defer {
      if p.isRunning { kill(p.processIdentifier, SIGKILL) }
    }
    // One deadline covers input, exit and both pipes, even if a descendant holds a writer.
    let body = stdin ?? Data()
    var offset = 0
    var inputClosed = false
    var buffers = [Data(), Data()]
    var eof = [false, false]
    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      try Task.checkCancellation()
      guard Instant.now < deadline else { throw ErrorCode.timeout }
      var progressed = false
      if offset < body.count {
        let n = body.withUnsafeBytes { bytes in
          Darwin.write(writer.fileDescriptor, bytes.baseAddress!.advanced(by: offset), body.count - offset)
        }
        if n > 0 {
          offset += n
          progressed = true
        } else if n < 0 && errno != EAGAIN && errno != EINTR { throw ErrorCode.unavailable }
      }
      if !inputClosed && offset == body.count {
        try writer.close()
        inputClosed = true
      }
      for i in readers.indices where !eof[i] {
        let n = read(readers[i].fileDescriptor, &chunk, chunk.count)
        if n > 0 {
          // Never parse a truncated JSON receipt as a successful dispatch.
          guard buffers[i].count + n <= Self.outputLimit else { throw ErrorCode.overflow }
          buffers[i].append(contentsOf: chunk.prefix(n))
          progressed = true
        } else if n == 0 {
          eof[i] = true
        } else if errno != EAGAIN && errno != EINTR { throw ErrorCode.unavailable }
      }
      if inputClosed && eof[0] && eof[1] && !p.isRunning {
        return ProcessResult(p.terminationStatus, buffers[0], buffers[1])
      }
      if !progressed { try await Task.sleep(for: .milliseconds(10)) }
    }
  }
}
public enum ProjectRegistry {
  public static func checked(_ p: Project, home: String = NSHomeDirectory()) throws -> Project {
    var directory: ObjCBool = false
    guard !p.path.utf8.contains(0),
      FileManager.default.fileExists(atPath: p.path, isDirectory: &directory), directory.boolValue,
      let real = realpath(p.path, nil) else { throw ErrorCode.t3ProjectUnknown }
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
        !t.threadId.hasPrefix("-"), !t.threadId.utf8.contains(0)
      else { throw ErrorCode.denied }
      try provider(t.providerInstanceId)
      args = ["thread", "send", "--json", t.threadId, "-"]
      text = p.message
    default: throw ErrorCode.denied
    }
    let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...AgentMessage.limit).contains(body.count) else { throw ErrorCode.invalid }
    return (args, Data(body.utf8))
  }
}
public actor T3Runner: AgentHarness {
  let launcher: any ProcessLauncher, path: String
  private let strictLocalOnly: Bool
  public init(
    path: String = NSHomeDirectory() + "/.local/bin/t3",
    launcher: any ProcessLauncher = LocalLauncher(), strictLocalOnly: Bool = false
  ) {
    self.launcher = launcher
    self.path = path
    self.strictLocalOnly = strictLocalOnly
  }
  func run(_ args: [String], _ input: Data? = nil, seconds: Int) async throws -> Data {
    let result = try await launcher.run(
      executable: try CustomHarnessConfig.checkedExecutable(path, args: args), args: args, stdin: input,
      env: ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
      timeout: .seconds(seconds), cwd: nil)
    let err = String(decoding: result.stderr, as: UTF8.self)
    if result.code != 0 || err.contains("No T3 Code project matches") {
      if ["connect", "server", "ECONN"].contains(where: err.contains) {
        throw ErrorCode.t3ServerDown
      }
      throw ErrorCode.t3ProjectUnknown
    }
    return result.stdout
  }
  public func list(_ project: Project) async throws -> [ThreadSummary] {
    let project = try ProjectRegistry.checked(project)
    return try Status.decode(
      await run(["thread", "list", "--json", "--project", project.path], seconds: 20))
  }
  public func question(_ thread: ThreadSummary) async throws -> [String] {
    guard !thread.threadId.hasPrefix("-"), !thread.threadId.utf8.contains(0) else { throw ErrorCode.invalid }
    return try Status.question(
      // The newest message can be the user's own, so look back for the agent's reply.
      await run(["thread", "show", "--messages", "10", "--json", thread.threadId], seconds: 5))
  }
  private var gate = DispatchGate()
  @discardableResult public func dispatch(
    _ action: PendingAction, input: ConfirmInput, context: BrainContext, kill: KillSwitch
  ) async throws -> DispatchReceipt {
    let (args, data) = try T3CommandBuilder.build(action.kind, context: context)
    try gate.consume(action, input, kill, strictLocalOnly)
    let receipt = try await run(args, data, seconds: 15)
    if case .t3Send(let plan) = action.kind { return .init(threadId: plan.thread.threadId) }
    // Never retry a successful write or guess the newest thread.
    struct Receipt: Decodable { let threadId: String }
    return .init(threadId: try? JSONDecoder().decode(Receipt.self, from: receipt).threadId)
  }
}
