import AppKit
import JarvisCore

private final class MarkView: NSView {
  var box = CGRect.zero, style = HighlightStyle.box, label = ""
  override func draw(_ dirtyRect: NSRect) {
    NSColor.systemOrange.setStroke()
    let path =
      style == .circle
      ? NSBezierPath(ovalIn: box) : NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
    if style == .pointer {
      let p = CGPoint(x: box.midX, y: box.midY)
      path.move(to: p)
      path.relativeLine(to: .init(x: 36, y: 36))
      path.move(to: p)
      path.relativeLine(to: .init(x: 16, y: 2))
      path.move(to: p)
      path.relativeLine(to: .init(x: 2, y: 16))
    }
    path.lineWidth = 4
    path.stroke()
    let text = NSAttributedString(
      string: " " + label + " ",
      attributes: [
        .font: NSFont.boldSystemFont(ofSize: 16), .foregroundColor: NSColor.white,
        .backgroundColor: NSColor.black,
      ])
    text.draw(
      at: .init(
        x: max(0, min(bounds.width - text.size().width, box.minX)),
        y: min(bounds.height - 24, box.maxY + 8)))
  }
}
@MainActor final class OverlayWindow {
  var panels = [NSPanel](), expiry: Task<Void, Never>?
  var visible: Bool { !panels.isEmpty }
  var onHide: (() -> Void)?
  func hide() {
    expiry?.cancel()
    for p in panels { p.orderOut(nil) }
    panels = []
    onHide?()
  }
  func show(_ rect: CGRect, _ label: String, _ style: HighlightStyle) {
    hide()
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    for screen in NSScreen.screens {
      let panel = NSPanel(
        contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
      panel.level = .screenSaver
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      panel.sharingType = .none
      panel.ignoresMouseEvents = true
      panel.isOpaque = false
      panel.hasShadow = false
      panel.hidesOnDeactivate = false
      panel.backgroundColor = .clear
      let v = MarkView(frame: .init(origin: .zero, size: screen.frame.size))
      v.box = CGRect(
        x: rect.minX - screen.frame.minX, y: top - rect.maxY - screen.frame.minY, width: rect.width,
        height: rect.height)
      v.style = style
      v.label = label
      panel.contentView = v
      panel.alphaValue = 0
      panel.orderFrontRegardless()
      panels.append(panel)
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.12
        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().alphaValue = 1
      }
    }
    expiry = Task {
      try? await Task.sleep(for: .seconds(6))
      if !Task.isCancelled { hide() }
    }
  }
}
