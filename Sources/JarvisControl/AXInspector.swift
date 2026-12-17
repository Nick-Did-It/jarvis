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
    secure = [CGRect](), complete = true
  private var visited = 0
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
  static func node(_ el: AXUIElement, _ path: [Int]) throws -> Node {
    var result: CFArray?
    guard
      AXUIElementCopyMultipleAttributeValues(el, attributes as CFArray, [], &result) == .success,
      let values = result as? [AnyObject], values.count == attributes.count,
      let role = values[0] as? String
    else { throw ErrorCode.denied }
    for value in values where CFGetTypeID(value) == AXValueGetTypeID() {
      let ax = value as! AXValue
      if AXValueGetType(ax) == .axError {
        var error = AXError.failure
        guard AXValueGetValue(ax, .axError, &error),
          error == .attributeUnsupported || error == .noValue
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
  init(_ pid: pid_t, enabled: Bool, tree: Bool = true) throws {
    app = AXUIElementCreateApplication(pid)
    guard enabled else { return }
    AXUIElementSetMessagingTimeout(app, 0.08)
    guard !IsSecureEventInputEnabled(), Self.get(app, kAXRoleAttribute) != nil else {
      throw ErrorCode.denied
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
    if tree { walk(window ?? app, []) }
  }
  private mutating func walk(_ el: AXUIElement, _ path: [Int]) {
    guard visited < 1200, path.count < 128 else {
      truncated = true
      return
    }
    visited += 1
    guard let node = try? Self.node(el, path) else {
      complete = false
      return
    }
    if nodes.count < 150 { nodes.append(node) }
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
      if visited >= 1200 {
        truncated = true
        break
      }
      walk(child, path + [i])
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
    guard let el = node?.element, !kill.isEngaged else { throw ErrorCode.denied }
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
