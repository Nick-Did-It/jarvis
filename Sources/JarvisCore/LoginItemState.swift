public enum LoginItemState: Sendable {
  case notRegistered, enabled, requiresApproval, notFound

  public enum Action: Sendable { case register, unregister, openSettings }

  public var caption: String? {
    switch self {
    case .requiresApproval: "Approve Jarvis in System Settings → General → Login Items."
    case .notFound: "Open Jarvis.app from Applications to set up Open at login."
    default: nil
    }
  }

  public func action(onLaunch arguments: [String]) -> Action? {
    self == .notRegistered && arguments.contains("--enable-login-item") ? .register : nil
  }

  public func action(setting enabled: Bool) -> Action? {
    switch (self, enabled) {
    case (.notRegistered, true): .register
    case (.enabled, false), (.requiresApproval, false): .unregister
    case (.requiresApproval, true): .openSettings
    default: nil
    }
  }
}
