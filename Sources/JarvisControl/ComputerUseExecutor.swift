import AppKit
import Carbon
import JarvisCore

@MainActor public final class ComputerUseExecutor {
  public typealias Plan = (String, String?) async throws -> String
  public typealias Confirm = (PendingAction.Kind) async -> Bool
  private let broker: PermissionsBroker, kill: KillSwitch, tap: EventTapMonitor,
    poster: CGEventActuator, overlay = OverlayWindow()
  private var posts = [Instant](), end = Instant.now
  private var paused: (String, UIAction?, pid_t, Instant, Int)?,
    current: (String, UIAction?, pid_t, Instant, Int)?
  public var active: Bool { current != nil }
  public var pausedGoal: String? { paused?.0 }
  public var visible: Bool { overlay.visible }
  public var marks: ((LatencyMark) -> Void)?, onHide: (() -> Void)?
  public init(_ broker: PermissionsBroker, _ kill: KillSwitch, _ tap: EventTapMonitor) {
    self.broker = broker
    self.kill = kill
    self.tap = tap
    poster = CGEventActuator(kill)
    overlay.onHide = { [weak self] in self?.onHide?() }
  }
  public func release() { poster.releaseAll() }
  public func cancel() {
    current = nil
    paused = nil
    poster.releaseAll()
    overlay.hide()
  }
  public func pause() {
    paused = current
    current = nil
    poster.releaseAll()
    overlay.hide()
  }
  private func check(_ pid: pid_t, _ mode: ComputerUseMode) throws {
    try Task.checkCancellation()
    guard !kill.isEngaged, active, Instant.now < end, !IsSecureEventInputEnabled(),
      let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == pid,
      let bundle = app.bundleIdentifier, !denied(bundle)
    else { throw ErrorCode.denied }
    if mode == .drive || mode == .background {
      guard tap.running else { throw ErrorCode.permission }
    }
  }
  private func inspect(_ pid: pid_t, _ ax: Bool) async throws -> AXInspector {
    try await Task.detached(priority: .userInitiated) { try AXInspector(pid, enabled: ax) }.value
  }
  public func execute(
    _ request: String, direct: UIAction?, config: Config,
    openApp: (String) async throws -> Void, visionCheck: () async throws -> Void,
    plan: Plan, confirm: Confirm
  ) async throws -> String {
    guard let mode = config.activeMode, broker.authorizedForControl,
      mode != .drive || config.driveEnabled,
      let front = NSWorkspace.shared.frontmostApplication, var id = front.bundleIdentifier,
      !denied(id)
    else { throw ErrorCode.denied }
    let permissions = broker.status(mode)
    guard requiredPermissions(mode).isSubset(of: permissions) else { throw ErrorCode.permission }
    let ax = permissions.contains(.accessibility)
    guard !config.useCloudVision || ax else { throw ErrorCode.permission }
    var pid = front.processIdentifier
    var goal = request
    var first = direct
    var index = 0
    if request == "continue" {
      guard let saved = paused, saved.2 == pid else { throw ErrorCode.denied }
      (goal, first, _, end, index) = saved
    } else {
      end = Instant.now.advanced(by: .seconds(120))
    }
    paused = nil
    current = (goal, first, pid, end, index)
    defer { if !Task.isCancelled { current = nil } }
    poster.permitted = { [weak self] in
      guard let self else { return false }
      return (try? self.check(pid, mode)) != nil
    }
    var previous = "none"
    var lastAction: UIAction?
    while index < 25 {
      // Only adopt a new process between steps after an intentional switch.
      // During planning, confirmation and posting the original PID stays pinned.
      if let lastAction, lastAction.canSwitchApp && mode == .drive {
        try Task.checkCancellation()
        guard let next = NSWorkspace.shared.frontmostApplication else { throw ErrorCode.denied }
        try check(next.processIdentifier, mode)
        (pid, id) = try StepTarget.destination(
          mode, after: lastAction, pid: next.processIdentifier,
          bundle: next.bundleIdentifier)
        current = (goal, nil, pid, end, index)
      }
      try check(pid, mode)
      posts.removeAll { $0.duration(to: .now) >= .seconds(1) }
      var info = try await inspect(pid, ax)
      try check(pid, mode)
      func gate(_ a: UIAction, _ n: Node?) -> GateDecision {
        var context = GateContext(
          mode: mode, killEngaged: kill.isEngaged, frontmostBundleID: id, windowTitle: info.title,
          target: n?.facts, secureInputActive: IsSecureEventInputEnabled(),
          actionsInLastSecond: posts.count)
        context.pageHosts = info.pageHosts
        context.hotkeys = config.hotkeys
        return evaluate(a, context, goal: goal)
      }
      guard gate(.say(""), info.focused) == .allow else { throw ErrorCode.denied }
      let action: UIAction
      var isFinal = false
      var captured: CGRect?
      if let first {
        // A spoken scroll, tab or zoom never falls through to a screenshot or the planner.
        guard first.runsDirectly(in: mode) else { throw ErrorCode.denied }
        action = first
      } else {
        // T3 message bodies stay local. A Drive request can still leave T3
        // for a named app without sharing a screenshot or the AX tree.
        let privateWindow = config.useCloudVision && id.lowercased().contains("t3code")
        let visible =
          privateWindow
          ? "Private window"
          : String(info.nodes.prefix(150).map(\.summary).joined(separator: "\n").prefix(6000))
        var image: String?
        var geometry = ""
        if !privateWindow
          && (config.useCloudVision || !ax || info.nodes.count < 2
            || goal.lowercased().contains("screen"))
        {
          if !config.useCloudVision { try await visionCheck() }
          try check(pid, mode)
          let frame = try await ScreenCapturer.capture(
            broker, pid: pid, id: id, ax: ax, single: config.singleApp, cloud: config.useCloudVision,
            before: info)
          captured = frame.1
          image = frame.0
          geometry = "Image in global points: \(frame.1)"
        }
        try check(pid, mode)
        let data = try JSONEncoder().encode([
          "mode": mode.rawValue, "goal": goal, "previous": previous, "bundleID": id,
          "geometry": geometry, "nodes": visible,
        ])
        let prompt = String(decoding: data, as: UTF8.self)
        let response = try await plan(prompt, image)
        try check(pid, mode)
        let step = try ActionStep.decode(Data(response.utf8), bundle: id)
        action = step.action
        isFinal = step.final == true
        if privateWindow {
          switch action {
          case .openApp, .say, .done: break
          default: throw ErrorCode.denied
          }
        }
        let fresh = try await inspect(pid, ax)
        guard fresh.title == info.title, fresh.frame == info.frame else { throw ErrorCode.denied }
        info = fresh
      }
      try check(pid, mode)
      try action.validate(bundle: id)
      marks?(.stepPlanned)
      let point = action.target?.point.map { CGPoint(x: $0.x, y: $0.y) }
      func resolveTarget(_ snapshot: AXInspector) throws -> Node? {
        if let point {
          guard StepTarget.contains(point, capture: captured, window: snapshot.frame) else {
            throw ErrorCode.denied
          }
          if case .click = action {
            guard mode == .drive else { throw ErrorCode.denied }
            return try AXInspector.hit(point, pid: pid)
          }
          if action.posts { throw ErrorCode.denied }
          return nil
        }
        return try snapshot.resolve(action.target)
      }
      var node = try resolveTarget(info)
      posts.removeAll { $0.duration(to: .now) >= .seconds(1) }
      if action.posts && posts.count >= 4 { throw ErrorCode.denied }
      if info.focused?.facts.isSecure == true { throw ErrorCode.denied }
      let verdict = gate(action, node)
      switch verdict {
      case .deny: throw ErrorCode.denied
      case .confirm(let risk):
        let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? id
        guard await confirm(.ui(action, risk, app: app, target: node?.facts)) else {
          throw ErrorCode.denied
        }
        try check(pid, mode)
        let fresh = try await inspect(pid, ax)
        let target = try resolveTarget(fresh)
        guard fresh.title == info.title, fresh.focused?.facts.isSecure != true else {
          throw ErrorCode.denied
        }
        if action.target != nil {
          guard target?.facts == node?.facts, target?.frame == node?.frame,
            let target, let old = node, point != nil || CFEqual(target.element, old.element)
          else { throw ErrorCode.denied }
        } else {
          guard fresh.focused?.facts == info.focused?.facts else { throw ErrorCode.denied }
        }
        node = target
        info = fresh
        guard gate(action, node) == verdict else { throw ErrorCode.denied }
      case .allow: break
      }
      try check(pid, mode)
      switch action {
      case .openApp(let name):
        try await openApp(name)
        posts.append(.now)
        marks?(.stepPosted)
        if isFinal { return "" }
        try await Task.sleep(for: .milliseconds(400))
      case .done: return ""
      case .say(let text): return text
      case .wait(let ms):
        try await Task.sleep(for: .milliseconds(ms))
        if isFinal { return "" }
      case .locate(_, let label), .highlight(_, let label, _):
        let rect =
          point.map { CGRect(x: $0.x - 22, y: $0.y - 22, width: 44, height: 44) } ?? node?.frame
        guard let rect else { throw ErrorCode.invalid }
        var style = HighlightStyle.box
        if case .highlight(_, _, let s) = action, mode != .dryRun { style = s }
        overlay.show(rect, label, style)
        return label
      default:
        guard ax, info.window != nil || point != nil else { throw ErrorCode.denied }
        let center = node?.frame.map { CGPoint(x: $0.midX, y: $0.midY) }
        if case .click = action {
          guard let p = point ?? center, let node,
            (point == nil ? info.frame : captured)?.contains(p) == true
          else { throw ErrorCode.denied }
          let hit = try AXInspector.hit(p, pid: pid)
          guard hit.facts == node.facts, gate(action, hit) == verdict,
            point != nil || CFEqual(node.element, hit.element)
          else { throw ErrorCode.denied }
        }
        try check(pid, mode)
        if action.ax || mode == .background {
          try AXActuator.perform(action, node: node, kill: kill)
        } else {
          try await poster.perform(action, point: point ?? center)
        }
        posts.append(.now)
        marks?(.stepPosted)
        if first != nil || isFinal { return "" }
        if mode == .drive && action.canSwitchApp {
          try await Task.sleep(for: .milliseconds(400))
        }
      }
      lastAction = action
      previous = action.description
      index += 1
      current = (goal, nil, pid, end, index)
    }
    throw ErrorCode.timeout
  }
}
enum StepTarget {
  static func destination(
    _ mode: ComputerUseMode, after action: UIAction, pid: pid_t,
    bundle: String?
  ) throws -> (pid_t, String) {
    guard mode == .drive, action.canSwitchApp, pid > 0, let bundle, !denied(bundle)
    else { throw ErrorCode.denied }
    return (pid, bundle)
  }

  static func contains(_ point: CGPoint, capture: CGRect?, window: CGRect?) -> Bool {
    capture?.contains(point) == true && window?.contains(point) != false
  }
}
extension UIAction {
  var canSwitchApp: Bool {
    switch self {
    case .click, .axPress, .openApp: true
    default: false
    }
  }
  fileprivate var ax: Bool {
    switch self {
    case .axFocus, .axPress, .axSetValue: return true
    default: return false
    }
  }
}
