import AppKit
import Carbon
import JarvisCore

@MainActor final class CGEventActuator: @preconcurrency InputPoster {
  let kill: KillSwitch
  var permitted: (() -> Bool)?
  private var down = [(HeldInput, CGEvent)]()
  var held: Set<HeldInput> { Set(down.map { $0.0 }) }
  init(_ kill: KillSwitch) { self.kill = kill }
  private func send(_ event: CGEvent) {
    event.setIntegerValueField(.eventSourceUserData, value: jarvisTag)
    event.post(tap: .cghidEventTap)
  }
  private var ready: Bool {
    !kill.isEngaged && !IsSecureEventInputEnabled() && permitted?() == true
  }
  func releaseAll() { while let (_, e) = down.popLast() { send(e) } }
  private func pair(_ input: HeldInput, _ a: CGEvent?, _ b: CGEvent?) {
    guard let a, let b, ready else { return }
    down.append((input, b))
    send(a)
    releaseAll()
  }
  func post(_ e: SyntheticEvent) {
    guard ready else { return }
    switch e {
    case .scroll(let x, let y):
      if let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: Int32(y),
        wheel2: Int32(x), wheel3: 0)
      {
        send(event)
      }
    case .key(let code, let modifiers):
      let flags = modifiers.reduce(CGEventFlags()) { f, m in
        f.union(
          m == .command
            ? .maskCommand
            : m == .shift ? .maskShift : m == .control ? .maskControl : .maskAlternate)
      }
      let a = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
      let b = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
      a?.flags = flags
      b?.flags = flags
      pair(.key(code), a, b)
    case .text(let text):
      let chars = Array(text.utf16)
      let a = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)
      let b = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
      a?.flags = []
      b?.flags = []
      a?.keyboardSetUnicodeString(stringLength: chars.count, unicodeString: chars)
      pair(.key(0), a, b)
    case .click(let point, let button, let count):
      let p = CGPoint(x: point.x, y: point.y)
      let left = button == .left
      for n in 1...count {
        let a = CGEvent(
          mouseEventSource: nil, mouseType: left ? .leftMouseDown : .rightMouseDown,
          mouseCursorPosition: p, mouseButton: left ? .left : .right)
        let b = CGEvent(
          mouseEventSource: nil, mouseType: left ? .leftMouseUp : .rightMouseUp,
          mouseCursorPosition: p, mouseButton: left ? .left : .right)
        for event in [a, b] { event?.setIntegerValueField(.mouseEventClickState, value: Int64(n)) }
        pair(.button(button), a, b)
      }
    }
  }
  func perform(_ a: UIAction, point: CGPoint?) async throws {
    guard ready else { throw ErrorCode.denied }
    switch a {
    case .click(_, let b, let n):
      guard let point else { throw ErrorCode.invalid }
      post(.click(.init(point.x, point.y), b, n))
    case .scroll(let x, let y): post(.scroll(x, y))
    case .typeText(let text):
      for ch in text {
        try Task.checkCancellation()
        guard ready, ch.utf16.count <= 20 else { throw ErrorCode.denied }
        post(.text(String(ch)))
        try await Task.sleep(for: .milliseconds(8))
      }
    case .keyCombo(let key, let m):
      guard let code = Self.keyCode(for: key) else { throw ErrorCode.invalid }
      post(.key(code, m))
    default: throw ErrorCode.invalid
    }
  }
  nonisolated static func keyCode(for key: KeyName) -> UInt16? {
    let codes: [KeyName: UInt16] = [
      .a: 0, .c: 8, .f: 3, .l: 37, .n: 45, .q: 12, .r: 15, .t: 17, .v: 9, .w: 13, .z: 6,
      .delete: 51, .escape: 53, .return: 36, .tab: 48, .plus: 24, .minus: 27,
      .left: 123, .right: 124, .up: 126, .down: 125, .space: 49,
    ]
    return codes[key]
  }
}
