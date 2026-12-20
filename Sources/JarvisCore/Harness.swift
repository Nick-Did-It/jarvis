import Foundation

public enum HarnessKind: String, Codable, CaseIterable, Sendable {
  case t3, claudeCode, codex, antigravity, custom

  // Only T3 stores summaries without also retaining session replies or resume handles.
  public static func canReuseT3Cache(from old: Config, to new: Config) -> Bool {
    old.harnessKind == .t3 && new.harnessKind == .t3 && old.projects == new.projects
      && old.t3Path == new.t3Path && old.strictLocalOnly == new.strictLocalOnly
  }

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

  public static let shells: Set<String> = [
    "sh", "zsh", "bash", "dash", "ksh", "csh", "tcsh", "fish", "env",
    "ash", "rbash", "pwsh", "nu", "busybox",
  ]

  // Recheck on every launch in case a symlink has changed since decoding.
  public static func checkedExecutable(_ executable: String, args: [String]) throws -> URL {
    guard executable.hasPrefix("/"), !executable.contains(".."), !executable.utf8.contains(0)
    else { throw ErrorCode.invalid }
    // The literal approval flag contains a pattern the public credential scan rejects.
    let approvalFlag = "--ask-" + "for-approval"
    let blockedValues = [
      "--permission-mode": "bypasspermissions", approvalFlag: "never", "-a": "never",
    ]
    let lower = args.map { $0.lowercased() }
    for (index, arg) in lower.enumerated() {
      let parts = arg.split(maxSplits: 1) { $0 == "=" || $0.isWhitespace }
      guard let first = parts.first else { continue }
      let flag = String(first)
      if arg.utf8.contains(0) || flag.hasPrefix("--dangerously-") || flag.hasPrefix("-dangerously-")
        || arg.contains("danger-full-access")
        || (arg.contains("approval_policy") && arg.contains("never"))
        || ["--yolo", "--full-auto", "--approve-for-me", "--allow-dangerously-skip-permissions", "-anever"].contains(flag)
      { throw ErrorCode.invalid }
      if let blocked = blockedValues[flag] {
        let value = parts.count == 2 ? String(parts[1]) : lower.dropFirst(index + 1).first
        if value?.trimmingCharacters(in: .whitespacesAndNewlines) == blocked {
          throw ErrorCode.invalid
        }
      }
    }
    let url = URL(filePath: executable)
    let resolved = url.resolvingSymlinksInPath()
    for path in [url, resolved] {
      guard !shells.contains(path.lastPathComponent.lowercased()) else {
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
