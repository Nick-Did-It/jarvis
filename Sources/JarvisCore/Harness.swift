import Foundation

public enum HarnessKind: String, Codable, CaseIterable, Sendable {
  case t3, claudeCode, codex, antigravity, custom

  public var label: String {
    switch self {
    case .t3: "T3 Code"
    case .claudeCode: "Claude Code"
    case .codex: "Codex CLI"
    case .antigravity: "Antigravity"
    case .custom: "Custom JSON CLI"
    }
  }
}

public struct CustomHarnessConfig: Codable, Equatable, Sendable {
  public let executable: String
  public let args: [String]

  public init(executable: String, args: [String] = []) throws {
    _ = try Self.checkedExecutable(executable, args: args)
    self.executable = executable
    self.args = args
  }

  // Recheck on every launch in case a symlink has changed since decoding.
  public static func checkedExecutable(_ executable: String, args: [String]) throws -> URL {
    let forbidden = [
      "sh", "zsh", "bash", "dash", "ksh", "csh", "tcsh", "fish", "env",
      "ash", "rbash", "pwsh", "nu", "busybox",
    ]
    guard executable.hasPrefix("/"), !executable.contains(".."), !executable.utf8.contains(0),
      !args.contains(where: {
        $0.utf8.contains(0) || $0.hasPrefix("--dangerously-") || $0 == "--yolo"
      })
    else { throw ErrorCode.invalid }
    let url = URL(filePath: executable)
    let resolved = url.resolvingSymlinksInPath()
    for path in [url, resolved] {
      guard !forbidden.contains(path.lastPathComponent.lowercased()) else {
        throw ErrorCode.invalid
      }
    }
    return resolved
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      executable: c.decode(String.self, forKey: .executable),
      args: c.decodeIfPresent([String].self, forKey: .args) ?? [])
  }
}
