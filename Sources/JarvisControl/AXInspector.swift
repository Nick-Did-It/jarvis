import AppKit
import Carbon
import JarvisCore

struct Node {
  let element: AXUIElement, path: [Int], facts: TargetFacts, frame: CGRect?
  static func field(_ value: String?) -> String {
    (value ?? "").prefix(80).split(whereSeparator: \.isNewline).joined(separator: " ")
  }
  var summary: String {
    if facts.isSecure { return "AXSecureTextField" }
    return
      "\(path) \(Self.field(facts.role)) \(Self.field(facts.title)) \(Self.field(facts.identifier)) \(frame?.debugDescription ?? "")"
  }
}
struct AXInspector {
  let app: AXUIElement
  var window: AXUIElement?, focused: Node?, title: String?, frame: CGRect?, nodes = [Node](),
    secure = [CGRect](), complete = true, pageHosts = [String]()
  private var visited = 0, pagesRead = 0
  private(set) var truncated = false
  static func get(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else {
      return nil
    }
    return value
  }
  static func element(_ app: AXUIElement, _ key: String) -> AXUIElement? {
    guard let e = get(app, key), CFGetTypeID(e) == AXUIElementGetTypeID() else { return nil }
    return (e as! AXUIElement)
  }
  /// Only the host leaves this function. Paths and queries can hold private data.
  static func host(_ value: CFTypeRef?) -> String? {
    let url: URL?
    if let value, CFGetTypeID(value) == CFURLGetTypeID() {
      url = (value as! CFURL) as URL
    } else {
      url = (value as? String).flatMap(URL.init(string:))
    }
    guard let url, !url.isFileURL, let host = url.host(), !host.isEmpty else { return nil }
    return host.lowercased()
  }
  static func rect(_ element: AXUIElement) -> CGRect? {
    rect(get(element, kAXPositionAttribute), get(element, kAXSizeAttribute))
  }
  private static func rect(_ p: CFTypeRef?, _ s: CFTypeRef?) -> CGRect? {
    guard let p, let s, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
    else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
      AXValueGetValue(s as! AXValue, .cgSize, &size), size.width > 0, size.height > 0
    else { return nil }
    return CGRect(origin: point, size: size)
  }
  // One round trip per node for role, masking hints and geometry. Unsupported
  // optional attributes are normal. An AX transport error is not a missing label.
  private static let attributes = [
    kAXRoleAttribute, kAXSubroleAttribute, kAXDescriptionAttribute,
    kAXIdentifierAttribute, kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute,
  ]
  private static let inputRoles: Set<String> = [
    "AXTextField", "AXSecureTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXWebArea",
  ]
  static func attributeErrorAllowed(index: Int, role: String, error: AXError) -> Bool {
    if error == .attributeUnsupported || error == .noValue { return true }
    // Mac Catalyst containers (e.g. Voice Memos AXGroup) can return .failure for optional AXSubrole.
    return index == 1 && error == .failure && !inputRoles.contains(role)
  }
  static func node(_ el: AXUIElement, _ path: [Int]) throws -> Node {
    var result: CFArray?
    guard
      AXUIElementCopyMultipleAttributeValues(el, attributes as CFArray, [], &result) == .success,
      let values = result as? [AnyObject], values.count == attributes.count,
      let role = values[0] as? String
    else { throw ErrorCode.denied }
    for (index, value) in values.enumerated() where CFGetTypeID(value) == AXValueGetTypeID() {
      let ax = value as! AXValue
      if AXValueGetType(ax) == .axError {
        var error = AXError.failure
        guard AXValueGetValue(ax, .axError, &error),
          attributeErrorAllowed(index: index, role: role, error: error)
        else { throw ErrorCode.denied }
      }
    }
    let sub = values[1] as? String
    var facts = TargetFacts(role: role, subrole: sub)
    if role == "AXSecureTextField" || sub == "AXSecureTextField" {
      facts.isSecure = true
    } else {
      let label = values[2] as? String
      let id = values[3] as? String
      let title = values[4] as? String
      if matches([id, label, title].compactMap { $0 }.joined(separator: " "), secrets) {
        facts.isSecure = true
      } else {
        facts.label = label
        facts.identifier = id
        facts.title = title
      }
    }
    return Node(element: el, path: path, facts: facts, frame: rect(values[5], values[6]))
  }
  init(_ pid: pid_t, enabled: Bool, tree: Bool = true, sidebar: Bool = false) throws {
    app = AXUIElementCreateApplication(pid)
    guard enabled else { return }
    AXUIElementSetMessagingTimeout(app, 0.08)
    guard !IsSecureEventInputEnabled(), Self.get(app, kAXRoleAttribute) != nil else {
      throw ErrorCode.denied
    }
    if sidebar {
      AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }
    window =
      Self.element(app, kAXFocusedWindowAttribute) ?? Self.element(app, kAXMainWindowAttribute)
    if let window {
      frame = Self.rect(window)
      title = Self.get(window, kAXTitleAttribute) as? String
    }
    if let focus = Self.element(app, kAXFocusedUIElementAttribute) {
      focused = try Self.node(focus, [])
    }
    if tree { walk(window ?? app, [], sidebar: sidebar) }
  }
  private static let maxVisited = 4000
  private mutating func walk(
    _ el: AXUIElement, _ path: [Int], sidebar: Bool, insidePage: Bool = false
  ) {
    guard visited < Self.maxVisited, path.count < 128 else {
      truncated = true
      return
    }
    visited += 1
    guard let node = try? Self.node(el, path) else {
      complete = false
      return
    }
    if sidebar || nodes.count < 150 { nodes.append(node) }
    // Best effort, outermost pages only. A slow or missing answer leaves the title check in
    // charge and never marks the inspection incomplete.
    let page = node.facts.role == "AXWebArea"
    if page, !insidePage, !sidebar, pagesRead < 3 {
      pagesRead += 1
      if let host = Self.host(Self.get(el, kAXURLAttribute as String)) { pageHosts.append(host) }
    }
    if node.facts.isSecure {
      if let rect = node.frame { secure.append(rect) } else { complete = false }
      return
    }
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &value)
    if result == .attributeUnsupported || result == .noValue { return }
    guard result == .success, let children = value as? [AXUIElement] else {
      complete = false
      return
    }
    for (i, child) in children.enumerated() {
      if visited >= Self.maxVisited {
        truncated = true
        break
      }
      walk(child, path + [i], sidebar: sidebar, insidePage: insidePage || page)
    }
  }
  static func hit(_ point: CGPoint, pid: pid_t) throws -> Node {
    var hit: AXUIElement?
    var owner: pid_t = 0
    guard !IsSecureEventInputEnabled(),
      AXUIElementCopyElementAtPosition(
        AXUIElementCreateSystemWide(), Float(point.x),
        Float(point.y), &hit) == .success, let hit,
      AXUIElementGetPid(hit, &owner) == .success, owner == pid
    else { throw ErrorCode.denied }
    let result = try node(hit, [])
    guard result.facts.role != nil, !result.facts.isSecure else { throw ErrorCode.denied }
    return result
  }
  func resolve(_ t: TargetSpec?) throws -> Node? {
    guard let t else { return focused }
    guard t.point == nil else { throw ErrorCode.denied }
    let matches = nodes.filter { n in
      (t.axPath == nil || n.path == t.axPath) && (t.title == nil || n.facts.title == t.title)
        && (t.role == nil || n.facts.role == t.role)
        && (t.identifier == nil || n.facts.identifier == t.identifier)
    }
    guard matches.count == 1 else { throw ErrorCode.ambiguous }
    return matches[0]
  }
}
enum AXActuator {
  static func perform(_ a: UIAction, node: Node?, kill: KillSwitch) throws {
    var owner = pid_t()
    // Confirm accepts an assistive press, so Jarvis may never press his own controls.
    guard let el = node?.element, !kill.isEngaged, AXUIElementGetPid(el, &owner) == .success,
      owner != getpid()
    else { throw ErrorCode.denied }
    let result: AXError
    switch a {
    case .axPress: result = AXUIElementPerformAction(el, kAXPressAction as CFString)
    case .axFocus:
      result = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    case .axSetValue(_, let s):
      result = AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, s as CFString)
    case .scroll(let dx, let dy):
      let action =
        abs(dx) > abs(dy)
        ? (dx > 0 ? "AXScrollRightByPage" : "AXScrollLeftByPage")
        : (dy > 0 ? "AXScrollUpByPage" : "AXScrollDownByPage")
      result = AXUIElementPerformAction(el, action as CFString)
    default: throw ErrorCode.denied
    }
    guard result == .success else { throw ErrorCode.denied }
  }
}

// This path never creates a screenshot, a model prompt or a control summary.
public enum T3Sidebar {
  private static let roles: Set<String> = ["AXButton", "AXLink", "AXStaticText", "AXRow", "AXGroup"]

  private static let containerRoles: Set<String> = ["AXButton", "AXLink", "AXRow"]

  private static func isGroupHeader(_ facts: TargetFacts, key: String) -> Bool {
    guard facts.role != "AXStaticText" else { return false }
    let names = [facts.title, facts.label].compactMap { $0 }.map(TextCleaner.normalize)
    return names.contains { name in
      guard name.hasPrefix(key + " ") else { return false }
      let rest = name.dropFirst(key.count + 1)
      return rest.range(of: #"^\d+\s+threads?\b"#, options: .regularExpression) != nil
    }
  }

  static func match(
    _ title: String, in items: [(TargetFacts, CGRect?)], window: CGRect, paths: [[Int]]? = nil
  ) -> Int? {
    let key = TextCleaner.normalize(title)
    guard !key.isEmpty else { return nil }
    var exact = [Int](), partial = [Int]()
    for (i, (facts, frame)) in items.enumerated() {
      guard !facts.isSecure, roles.contains(facts.role ?? ""), let frame,
        window.contains(frame), frame.midX < window.midX else { continue }
      let names = [facts.title, facts.label].compactMap { $0 }.map(TextCleaner.normalize)
      if names.contains(key) {
        exact.append(i)
      } else if names.contains(where: { (" " + $0 + " ").contains(" " + key + " ") }) {
        partial.append(i)
      }
    }
    let hits = exact.isEmpty ? partial : exact
    // Electron can report both a labelled row and its own static text.
    var distinct = hits.filter { i in
      guard items[i].0.role == "AXStaticText", let text = items[i].1 else { return true }
      return !hits.contains { j in
        items[j].0.role != "AXStaticText" && items[j].1?.contains(text) == true
      }
    }
    // Grouped T3 threads repeat the title inside a "<title> N threads..." group header.
    if distinct.count > 1 {
      let hasPaths = paths?.count == items.count
      func isGroupedHeaderHit(_ i: Int) -> Bool {
        if isGroupHeader(items[i].0, key: key) { return true }
        guard items[i].0.role == "AXStaticText" else { return false }
        if hasPaths, let paths {
          let path = paths[i]
          let ancestor = items.indices.filter { j in
            j != i && containerRoles.contains(items[j].0.role ?? "")
              && paths[j].count < path.count && path.starts(with: paths[j])
          }.max { paths[$0].count < paths[$1].count }
          return ancestor.map { isGroupHeader(items[$0].0, key: key) } ?? false
        }
        guard let rect = items[i].1 else { return false }
        let container = items.indices.filter { j in
          j != i && containerRoles.contains(items[j].0.role ?? "")
            && items[j].1?.contains(rect) == true
        }.min { a, b in
          let fa = items[a].1!, fb = items[b].1!
          return fa.width * fa.height < fb.width * fb.height
        }
        return container.map { isGroupHeader(items[$0].0, key: key) } ?? false
      }
      distinct = distinct.filter { !isGroupedHeaderHit($0) }
    }
    return distinct.count == 1 ? distinct.first : nil
  }

  static func canSelect(
    facts: TargetFacts, mode: ComputerUseMode, killEngaged: Bool, bundleID: String,
    secureInputActive: Bool
  ) -> Bool {
    // Thread titles come from T3's sidebar and may contain words like "install" or "run".
    let target = TargetFacts(
      role: facts.role, subrole: facts.subrole, title: "sidebar-thread",
      identifier: facts.identifier, label: nil, isSecure: facts.isSecure)
    let gate = GateContext(
      mode: mode, killEngaged: killEngaged, frontmostBundleID: bundleID,
      target: target, secureInputActive: secureInputActive, actionsInLastSecond: 0)
    return evaluate(.axPress(.init(bundleID: bundleID)), gate) == .allow
  }

  public enum Selection { case opened, missing, blocked }

  @MainActor public static func select(
    _ title: String, pid: pid_t, mode: ComputerUseMode, kill: KillSwitch, tap: EventTapMonitor
  ) async -> Selection {
    // A manual click or keystroke while Electron activates supersedes this request.
    let takeover = tap.takeoverCount
    // Enable Chromium's accessibility tree before sleeping so the sidebar is populated on wake.
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.08)
    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    try? await Task.sleep(for: .milliseconds(250))
    func ready() -> Bool {
      !Task.isCancelled && !kill.isEngaged && tap.running && tap.takeoverCount == takeover
        && !IsSecureEventInputEnabled()
        && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
    guard ready(), let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
      id.lowercased().contains("t3code"), !denied(id) else { return .blocked }
    func findCandidate() async -> Node? {
      await Task.detached(priority: .userInitiated) { () -> Node? in
        guard let info = try? AXInspector(pid, enabled: true, sidebar: true),
          let window = info.frame, info.focused?.facts.isSecure != true else { return nil }
        let items = info.nodes.map { node in
          var facts = node.facts
          // Chromium often exposes static text only through AXValue.
          if facts.role == "AXStaticText", !facts.isSecure, facts.title?.isEmpty != false,
            let rect = node.frame, window.contains(rect), rect.midX < window.midX {
            facts.title = AXInspector.get(node.element, kAXValueAttribute) as? String
          }
          return (facts, node.frame)
        }
        guard let i = match(
          title, in: items, window: window, paths: info.nodes.map(\.path)) else { return nil }
        let node = info.nodes[i]
        return Node(element: node.element, path: node.path, facts: items[i].0, frame: node.frame)
      }.value
    }
    var candidate = await findCandidate()
    if candidate == nil, ready() {
      try? await Task.sleep(for: .milliseconds(200))
      if ready() { candidate = await findCandidate() }
    }
    guard ready() else { return .blocked }
    guard let node = candidate else { return .missing }
    // The sidebar can reorder during the walk. Recheck the live label and frame.
    guard let current = try? AXInspector.node(node.element, node.path),
      current.frame == node.frame, current.facts.role == node.facts.role,
      current.facts.label == node.facts.label, current.facts.identifier == node.facts.identifier,
      !current.facts.isSecure else { return .blocked }
    var liveTitle = current.facts.title
    if current.facts.role == "AXStaticText", liveTitle?.isEmpty != false {
      liveTitle = AXInspector.get(current.element, kAXValueAttribute) as? String
    }
    guard liveTitle == node.facts.title else { return .blocked }
    func press(_ item: Node) -> AXError {
      var owner: pid_t = 0
      guard canSelect(
        facts: item.facts, mode: mode, killEngaged: kill.isEngaged, bundleID: id,
        secureInputActive: IsSecureEventInputEnabled()),
        AXUIElementGetPid(item.element, &owner) == .success, owner == pid, ready()
      else { return .failure }
      return AXUIElementPerformAction(item.element, kAXPressAction as CFString)
    }
    let result = press(node)
    if result == .success { return .opened }
    guard result == .actionUnsupported, node.facts.role == "AXStaticText",
      let text = node.frame else { return .blocked }
    var cursor = node.element
    for _ in 0..<3 {
      guard let parent = AXInspector.element(cursor, kAXParentAttribute),
        let ancestor = try? AXInspector.node(parent, []),
        roles.contains(ancestor.facts.role ?? ""),
        let frame = ancestor.frame, frame.contains(text)
      else { return .blocked }
      let attempt = press(ancestor)
      if attempt == .success { return .opened }
      if attempt != .actionUnsupported { return .blocked }
      cursor = parent
    }
    return .blocked
  }
}
