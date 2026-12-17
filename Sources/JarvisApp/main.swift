import AppKit

MainActor.assumeIsolated {
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.accessory)
  let menu = NSMenu()
  // AppKit reserves the first submenu for the application.
  menu.addItem(withTitle: "Jarvis", action: nil, keyEquivalent: "").submenu = NSMenu(
    title: "Jarvis")
  let edit = NSMenu(title: "Edit")
  menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
  edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
  edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
    .keyEquivalentModifierMask = [.command, .shift]
  edit.addItem(.separator())
  edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
  edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
  edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
  edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
  app.mainMenu = menu
  withExtendedLifetime(delegate) { app.run() }
}
