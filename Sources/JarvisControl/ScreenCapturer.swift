import AppKit
import Carbon
import JarvisCore
import ScreenCaptureKit

@MainActor enum ScreenCapturer {
  static func capture(
    _ broker: PermissionsBroker, pid: pid_t, id: String, ax: Bool, single: Bool, cloud: Bool,
    before: AXInspector
  )
    async throws -> (String, CGRect)
  {
    let content = try await broker.content()
    try Task.checkCancellation()
    try verify(before, id, pid, ax, cloud)
    let windows = content.windows.filter {
      $0.owningApplication?.processID == pid && $0.isOnScreen
    }
    let overlay = ax && before.window == nil
    guard
      !overlay || !single
        || ["com.apple.dock", "com.apple.launchpad.launcher"].contains(id.lowercased())
    else { throw ErrorCode.denied }
    let candidates = windows.filter {
      overlay || ($0.windowLayer == 0 && (!ax || $0.frame == before.frame))
    }
    // Core Graphics returns front-to-back stacking order, even for equal frames.
    let stack =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
      as? [[String: Any]] ?? []
    let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.windowID, $0) })
    guard
      let window = stack.lazy.compactMap({ row -> SCWindow? in
        guard let number = row[kCGWindowNumber as String] as? CGWindowID else { return nil }
        return byID[number]
      }).first
    else { throw ErrorCode.denied }
    let filter: SCContentFilter
    let bounds: CGRect
    if single && !overlay {
      filter = SCContentFilter(desktopIndependentWindow: window)
      bounds = window.frame
    } else {
      let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
      guard let display = content.displays.first(where: { $0.frame.contains(center) }) else {
        throw ErrorCode.denied
      }
      // Include only surfaces covered by the inspected AX tree. Other windows
      // (even another Chrome window) may have their own unmasked passwords.
      filter = SCContentFilter(display: display, including: overlay ? windows : [window])
      bounds = display.frame
    }
    let cfg = SCStreamConfiguration()
    let scale = min(2, 1280 / max(bounds.width, bounds.height))
    cfg.width = max(1, Int(bounds.width * scale))
    cfg.height = max(1, Int(bounds.height * scale))
    cfg.showsCursor = false
    cfg.ignoreShadowsSingleWindow = true
    cfg.capturesAudio = false
    try Task.checkCancellation()
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: cfg)
    let after = try await Task.detached { try AXInspector(pid, enabled: ax) }.value
    try verify(after, id, pid, ax, cloud)
    guard before.title == after.title, before.frame == after.frame, before.secure == after.secure,
      (before.window == nil) == (after.window == nil)
    else { throw ErrorCode.denied }
    try Task.checkCancellation()
    let masked = try ScreenMasker.mask(
      image, bounds: bounds, secure: ax ? after.secure : nil, app: id)
    guard
      let data = NSBitmapImageRep(cgImage: masked).representation(
        using: .jpeg, properties: [.compressionFactor: 0.82])
    else { throw ErrorCode.invalid }
    return (data.base64EncodedString(), bounds)
  }
  nonisolated static func inspectionAllowsCapture(
    id: String, title: String?, complete: Bool, truncated: Bool, cloud: Bool
  ) -> Bool {
    guard complete else { return false }
    if !truncated { return true }
    return !cloud && isBrowser(id) && !matches(
      title ?? "", ["sign in", "log in", "login", "password", "passcode", "auth", "2fa", "account"])
  }

  nonisolated static func pageAllowsCapture(id: String, title: String?, hosts: [String]) -> Bool {
    guard isBrowser(id) else { return true }
    guard let title, !title.isEmpty else { return false }
    return !isMoneyPage(title) && !hosts.contains(where: isMoneyHost)
  }

  static func verify(
    _ info: AXInspector, _ id: String, _ pid: pid_t, _ ax: Bool, _ cloud: Bool
  ) throws {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      !IsSecureEventInputEnabled(), !denied(id),
      ax
        ? inspectionAllowsCapture(id: id, title: info.title, complete: info.complete,
          truncated: info.truncated, cloud: cloud)
          && (info.frame != nil || info.window == nil)
        : !cloud && heavyApps.contains(id),
      info.focused?.facts.isSecure != true,
      pageAllowsCapture(id: id, title: info.title, hosts: info.pageHosts)
    else { throw ErrorCode.denied }
  }
}
