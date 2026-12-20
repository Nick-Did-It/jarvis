import AppKit
import JarvisCore

extension NSEvent {
  /// Computer Use posted this, so it is meant for another app.
  public var isFromJarvis: Bool {
    cgEvent?.getIntegerValueField(.eventSourceUserData) == jarvisTag
  }
}
/// What pressing Confirm means, from the event behind it. A click, Space or ⌘Return approves unless
/// Jarvis posted it. Anything else cancels. Nil when the question does not take keys, so that
/// Space and ⌘Return do nothing.
public enum ApprovalPress {
  public static func input(_ event: NSEvent?, keys: Bool) -> ConfirmInput? {
    guard let event, event.cgEvent != nil else { return .escape }
    switch event.type {
    case .leftMouseUp: break
    case .keyDown, .keyUp:
      let chord = event.modifierFlags.contains(.command) && [36, 76].contains(event.keyCode)
      guard event.keyCode == 49 || chord else { return .escape }
      guard keys else { return nil }
    default: return .escape
    }
    return .click(isSynthetic: event.isFromJarvis)
  }
}
struct MovementFilter {
  private var last: CGPoint?, quietUntil: Instant?
  mutating func settle(until time: Instant) { quietUntil = time }
  mutating func isTakeover(_ location: CGPoint, from start: CGPoint, at now: Instant) -> Bool {
    if let quietUntil, now < quietUntil {
      last = location
      return false
    }
    let origin = last ?? start
    last = origin
    guard hypot(location.x - origin.x, location.y - origin.y) > 4 else { return false }
    last = location
    return true
  }
}
public final class EventTapMonitor {
  private var port: CFMachPort?, source: CFRunLoopSource?, movement = MovementFilter()
  private(set) var takeoverCount: UInt64 = 0
  public var onEscape: (() -> Void)?, onTakeover: (() -> Void)?, onLoss: (() -> Void)?
  public var running: Bool { port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
  public init() {}
  /// Moving off the Confirm button is not a takeover. Clicks, keys and scrolling still are.
  public func settleAfterClick() { movement.settle(until: .now.advanced(by: .seconds(2))) }
  @MainActor public func start(_ broker: PermissionsBroker) -> Bool {
    stop()
    guard broker.authorizedForControl, CGPreflightListenEventAccess() else { return false }
    let kinds: [CGEventType] = [
      .keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel,
    ]
    let mask = kinds.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
    guard
      let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
        eventsOfInterest: mask,
        callback: { _, type, event, ptr in
          if let ptr {
            Unmanaged<EventTapMonitor>.fromOpaque(ptr).takeUnretainedValue().receive(type, event)
          }
          return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return false }
    let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
    self.source = source
    port = tap
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    return running
  }
  public func stop() {
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    if let port { CFMachPortInvalidate(port) }
    source = nil
    port = nil
  }
  deinit { stop() }
  private func receive(_ type: CGEventType, _ e: CGEvent) {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      onLoss?()
      return
    }
    guard e.getIntegerValueField(.eventSourceUserData) != jarvisTag else { return }
    if type == .keyDown, e.getIntegerValueField(.keyboardEventKeycode) == 53 {
      if e.getIntegerValueField(.keyboardEventAutorepeat) == 0 { onEscape?() }
      return
    }
    if type == .mouseMoved {
      let start = CGPoint(
        x: e.location.x - e.getDoubleValueField(.mouseEventDeltaX),
        y: e.location.y - e.getDoubleValueField(.mouseEventDeltaY))
      guard movement.isTakeover(e.location, from: start, at: .now) else { return }
    }
    takeoverCount &+= 1
    onTakeover?()
  }
}
