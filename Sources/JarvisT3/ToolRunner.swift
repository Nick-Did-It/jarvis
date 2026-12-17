import Foundation
import JarvisCore

public struct ToolRunner: Sendable {
  static let limit = 8192
  private let launcher: any ProcessLauncher

  public init(launcher: (any ProcessLauncher)? = nil) {
    self.launcher = launcher ?? ToolLauncher()
  }

  public func run(_ tool: LocalTool, query: String = "", kill: KillSwitch) async throws -> String {
    try Task.checkCancellation()
    guard !kill.isEngaged else { throw CancellationError() }
    guard let real = realpath(tool.executable, nil) else { throw ErrorCode.unavailable }
    defer { free(real) }
    let path = String(cString: real)
    let url = URL(filePath: path)
    guard
      !["sh", "zsh", "bash", "dash", "ksh", "csh", "tcsh", "fish", "env"]
        .contains(url.lastPathComponent)
    else { throw ErrorCode.invalid }
    guard FileManager.default.isExecutableFile(atPath: path),
      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    else { throw ErrorCode.unavailable }

    let clean = query.unicodeScalars.lazy.filter { !CharacterSet.controlCharacters.contains($0) }
    let input = Data(String(String.UnicodeScalarView(clean.prefix(2000))).prefix(500).utf8)
    let timeout = Duration.seconds(tool.timeoutSeconds)
    let result = try await withThrowingTaskGroup(of: ProcessResult.self) { group in
      group.addTask {
        guard !kill.isEngaged else { throw CancellationError() }
        do {
          return try await launcher.run(
            executable: url, args: tool.args, stdin: input.isEmpty ? nil : input,
            env: [
              "PATH": "/usr/bin:/bin:/opt/homebrew/bin", "HOME": NSHomeDirectory(),
              "LANG": "en_US.UTF-8",
            ], timeout: timeout, cwd: nil)
        } catch {
          try Task.checkCancellation()
          throw error as? ErrorCode ?? .unavailable
        }
      }
      group.addTask {
        let deadline = Instant.now.advanced(by: timeout)
        while !kill.isEngaged {
          if Instant.now >= deadline { throw ErrorCode.timeout }
          try await Task.sleep(for: .milliseconds(20))
        }
        throw CancellationError()
      }
      defer { group.cancelAll() }
      guard let first = try await group.next() else { throw ErrorCode.unavailable }
      return first
    }
    try Task.checkCancellation()
    guard !kill.isEngaged else { throw CancellationError() }
    guard result.code == 0 else { throw ErrorCode.unavailable }
    let raw = String(decoding: result.stdout.prefix(Self.limit), as: UTF8.self)
    let output = TextCleaner.clean(
      raw.components(separatedBy: .controlCharacters).joined(separator: " "))
    guard !output.isEmpty else { throw ErrorCode.invalid }
    return output
  }
}

// Unlike T3 JSON, tool output can be truncated. Drain without retaining excess
// bytes, and never wait for EOF from a descendant that inherited the pipe.
private struct ToolLauncher: ProcessLauncher {
  func run(
    executable: URL, args: [String], stdin: Data?, env: [String: String], timeout: Duration, cwd: URL? = nil
  ) async throws -> ProcessResult {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    process.currentDirectoryURL = cwd
    process.executableURL = executable
    process.arguments = args
    process.environment = env
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let reader = output.fileHandleForReading.fileDescriptor
    guard fcntl(reader, F_SETFL, O_NONBLOCK) == 0 else { throw ErrorCode.unavailable }
    // Queue the small, bounded query before launch so an early exit can't cause SIGPIPE.
    if let stdin {
      let writer = input.fileHandleForWriting.fileDescriptor
      guard fcntl(writer, F_SETFL, O_NONBLOCK) == 0 else { throw ErrorCode.unavailable }
      try input.fileHandleForWriting.write(contentsOf: stdin)
    }
    try input.fileHandleForWriting.close()
    try Task.checkCancellation()
    try process.run()
    defer {
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
    let deadline = Instant.now.advanced(by: timeout)
    var bytes = Data()
    var buffer = [UInt8](repeating: 0, count: ToolRunner.limit)
    while true {
      try Task.checkCancellation()
      guard Instant.now < deadline else { throw ErrorCode.timeout }
      let running = process.isRunning
      let count = read(reader, &buffer, buffer.count)
      if count > 0 {
        bytes.append(contentsOf: buffer.prefix(min(count, ToolRunner.limit - bytes.count)))
        if !running && bytes.count == ToolRunner.limit { break }
      } else {
        if count < 0 && errno != EAGAIN && errno != EINTR { throw ErrorCode.unavailable }
        if !running { break }
        try await Task.sleep(for: .milliseconds(10))
      }
    }
    return ProcessResult(process.terminationStatus, bytes)
  }
}
