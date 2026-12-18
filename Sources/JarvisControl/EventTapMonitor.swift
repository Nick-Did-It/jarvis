import AppKit
import JarvisCore

public final class EventTapMonitor {
  private var port: CFMachPort?, source: CFRunLoopSource?, last: CGPoint?
  private(set) var takeoverCount: UInt64 = 0
  public var onEscape: (() -> Void)?, onTakeover: (() -> Void)?, onLoss: (() -> Void)?
  public var running: Bool { port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
  public init() {}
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
      let origin =
        last
        ?? CGPoint(
          x: e.location.x - e.getDoubleValueField(.mouseEventDeltaX),
          y: e.location.y - e.getDoubleValueField(.mouseEventDeltaY))
      last = origin
      guard hypot(e.location.x - origin.x, e.location.y - origin.y) > 4 else { return }
      last = e.location
    }
    takeoverCount &+= 1
    onTakeover?()
  }
}
