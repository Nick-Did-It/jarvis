import ApplicationServices
import CoreGraphics
import Foundation
import JarvisCore
import Testing

@testable import JarvisControl

struct PrivacyLintTests {
  // Covers static, class and multi-line declarations as well as plain methods.
  static let publicStringAPI = #"public\s+(?:\w+\s+)*func\s[^{]*:\s*String"#

  @Test func logStringLintMatchesEveryDeclarationForm() {
    func flagged(_ source: String) -> Bool {
      source.range(of: Self.publicStringAPI, options: .regularExpression) != nil
    }
    #expect(flagged("public func log(_ text: String) {"))
    #expect(flagged("public static func log(_ text: String) {"))
    #expect(flagged("public static func log(\n  _ turn: UInt32, _ text: String?\n) {"))
    #expect(!flagged("public static func value(_ t: UInt32, _ v: Double) { append(row(t, v)) }"))
    #expect(!flagged("static func row(_ t: UInt32) -> String {"))
  }

  @Test func publicScanCarriesNoNameFingerprints() throws {
    let script = try String(
      contentsOf: root.appending(path: "scripts/check-public.sh"), encoding: .utf8)
    #expect(script.range(of: "[0-9a-f]{64}", options: .regularExpression) == nil)
  }

  @Test func releaseBuildsUseTheHardenedRuntimeWithoutExceptions() throws {
    let script = try String(contentsOf: root.appending(path: "scripts/build-app.sh"), encoding: .utf8)
    #expect(script.contains("sign=(--force --options runtime "))
    let data = try Data(contentsOf: root.appending(path: "Resources/Jarvis.entitlements"))
    let keys = try #require(
      PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Bool])
    #expect(keys == [
      "com.apple.security.device.audio-input": true,
      "com.apple.security.personal-information.calendars": true,
    ])
  }

  @Test func sources() throws {
    let files = try #require(
      FileManager.default.enumerator(
        at: root.appending(path: "Sources"), includingPropertiesForKeys: nil))
    var count = 0
    for case let file as URL in files where file.pathExtension == "swift" {
      count += 1
      let name = file.lastPathComponent
      let src = try String(contentsOf: file, encoding: .utf8)
      func forbid(_ pattern: String) {
        #expect(
          src.range(of: pattern, options: .regularExpression) == nil,
          "\(name) contains forbidden API matching \(pattern)")
      }
      if name != "DiagnosticsLog.swift" { forbid(#"\b(print\s*\(|NSLog|os_log|Logger\s*\()"#) }
      if !["ConfigStore.swift", "DiagnosticsLog.swift"].contains(name) {
        forbid(#"write\s*\(\s*to:|createFile|FileHandle\s*\(\s*forWritingAtPath"#)
      }
      if !["PermissionsBroker.swift", "EventTapMonitor.swift", "ScreenCapturer.swift"].contains(
        name)
      {
        forbid(
          #"CG(?:Preflight|Request)(?:ScreenCapture|ListenEvent)Access|AXIsProcessTrusted|SCShareableContent|tapCreate"#
        )
      }
      if !["PermissionsBroker.swift", "AgendaStore.swift"].contains(name) { forbid("EventKit|EKEventStore") }
      if name == "AgendaStore.swift" { forbid(#"\.remove\(|requestFullAccess|addAttendee|\.commit\("#) }
      if !["LoopbackHTTPClient.swift", "CloudBrainClient.swift"].contains(name) {
        forbid("URLSession")
      }
      if name == "CloudBrainClient.swift" {
        forbid(#""http(?!s"|s://(?:api\.anthropic\.com|generativelanguage\.googleapis\.com)/|s://(?:api\.github\.com/repos|github\.com)/Nick-Did-It/jarvis/releases/latest")"#)
      } else if name == "Parsing.swift" {
        forbid(#""http(?!s")|https://"#)
      } else {
        forbid(#""http(?!://127\.0\.0\.1:)|https://"#)
      }
      forbid(
        #"NSPasteboard|requiresOnDeviceRecognition\s*=\s*false|@State(Object)?\b|@Observable\b|@Bindable\b|@Entry\b|#Preview|flock\s*\("#
      )
      if name == "SpeechRecognizerLoop.swift" {
        #expect(src.contains("requiresOnDeviceRecognition = true"))
      }
      if name == "DiagnosticsLog.swift" { forbid(Self.publicStringAPI) }
    }
    #expect(count > 20)
  }
}
struct ScreenMaskerTests {
  @Test func pixels() throws {
    let context = try #require(
      CGContext(
        data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 800,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
    let image = try #require(context.makeImage())
    for origin in [CGPoint.zero, CGPoint(x: -1740, y: 205)] {
      let bounds = CGRect(origin: origin, size: .init(width: 100, height: 50))
      let frame = CGRect(x: origin.x + 10, y: origin.y + 5, width: 12, height: 8)
      let result = try ScreenMasker.mask(image, bounds: bounds, secure: [frame], app: "test")
      let data = try #require(result.dataProvider?.data)
      let bytes = try #require(CFDataGetBytePtr(data))
      func red(_ x: Int, _ y: Int) -> UInt8 { bytes[result.bytesPerRow * y + 4 * x] }
      #expect(red(20, 10) == 0)
      #expect(red(43, 25) == 0)
      #expect(red(44, 25) == 255)
      #expect(red(40, 80) == 255)
      #expect(throws: ErrorCode.denied) {
        try ScreenMasker.mask(image, bounds: bounds, secure: nil, app: "test")
      }
      #expect(throws: ErrorCode.denied) {
        try ScreenMasker.mask(image, bounds: bounds, secure: [.zero], app: "test")
      }
      _ = try ScreenMasker.mask(
        image, bounds: bounds, secure: nil, app: "org.blenderfoundation.blender")
    }
  }
}

struct ComputerStepTests {
  @Test func driveHandoff() throws {
    let open = UIAction.openApp("Launchpad")
    let click = UIAction.click(
      .init(bundleID: "launcher", point: .init(20, 40)), button: .left, count: 1)
    let app = try StepTarget.destination(.drive, after: open, pid: 23, bundle: "launcher")
    #expect(app.0 == 23 && app.1 == "launcher")
    #expect(try StepTarget.destination(.drive, after: click, pid: 41, bundle: "atlas").1 == "atlas")
    for id in deniedApps.union(["", "com.bitwarden.desktop", "me.proton.pass.mac"]) {
      #expect(throws: ErrorCode.denied) {
        try StepTarget.destination(.drive, after: click, pid: 41, bundle: id)
      }
    }
    #expect(throws: ErrorCode.denied) {
      try StepTarget.destination(.drive, after: .wait(ms: 200), pid: 41, bundle: "atlas")
    }
    #expect(throws: ErrorCode.denied) {
      try StepTarget.destination(.guide, after: open, pid: 23, bundle: "launcher")
    }
  }

  @Test func visualClickGuards() {
    let capture = CGRect(x: -1200, y: 50, width: 1200, height: 800)
    let point = CGPoint(x: -880, y: 300)
    #expect(StepTarget.contains(point, capture: capture, window: nil))
    #expect(!StepTarget.contains(point, capture: nil, window: capture))
    #expect(!StepTarget.contains(point, capture: capture, window: .zero))
    #expect(!StepTarget.contains(.zero, capture: capture, window: nil))
    let id = "com.google.Chrome"
    let click = UIAction.click(
      .init(bundleID: id, point: .init(-880, 300)), button: .left, count: 1)
    var gate = GateContext(
      mode: .drive, killEngaged: false, frontmostBundleID: id,
      windowTitle: "Search", target: .init(role: "AXTextField"),
      secureInputActive: false, actionsInLastSecond: 0)
    #expect(evaluate(click, gate) == .allow)
    #expect(evaluate(.openApp("Finder"), gate, goal: "Open Finder") == .allow)
    #expect(evaluate(.openApp("System Settings"), gate) == .deny(.blocked))
    for label in risks {
      gate.target = .init(role: "AXButton", label: label)
      let result = evaluate(click, gate)
      #expect(result == .confirm(.sensitive) || result == .deny(.blocked))
    }
    gate.target = .init(role: "AXButton", title: "Atlas")
    #expect(evaluate(click, gate) == .allow)
    gate.target?.isSecure = true
    #expect(evaluate(click, gate) == .deny(.secure))
    gate.target?.isSecure = false
    gate.secureInputActive = true
    #expect(evaluate(click, gate) == .deny(.secure))
    #expect(evaluate(.openApp("Finder"), gate) == .deny(.secure))
    gate.secureInputActive = false
    gate.windowTitle = "Bank account"
    #expect(evaluate(click, gate) == .deny(.blocked))
    gate.killEngaged = true
    #expect(evaluate(click, gate) == .deny(.killed))
  }

  @Test func oldAndNewSettings() throws {
    var config = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
    #expect(config.bargeInEnabled && config.speechRate == 1 && !config.cloudVisionEnabled)
    config.brainChoice = .geminiFlash
    #expect(!config.useCloudVision)
    config.cloudVisionEnabled = true
    #expect(config.useCloudVision)
    config.brainChoice = .appleOnDevice
    #expect(!config.useCloudVision)
    config.speechRate = 3
    #expect(config.speechRate == 1.35)
    config.bargeInEnabled = false
    #expect(try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config)) == config)
    let data = Data(#"{"speechRate":0.1}"#.utf8)
    #expect(try JSONDecoder().decode(Config.self, from: data).speechRate == 0.85)
  }
}

extension ComputerStepTests {
  @Test func controlledAppLaunches() {
    var gate = GateContext(mode: .drive, killEngaged: false, frontmostBundleID: "app",
      target: .init(role: "AXTextArea"), secureInputActive: false, actionsInLastSecond: 0)
    for (name, id) in [
      ("Script Editor", "ScriptEditor2"), ("Automator", "Automator"), ("Shortcuts", "Shortcuts"),
      ("Installer", "installer"), ("LocalAuthentication.UIAgent", "LocalAuthentication.UIAgent"),
      ("CoreServices.UIAgent", "CoreServices.UIAgent"), ("AuthKitUI", "AuthKitUI"),
    ] {
      #expect(evaluate(.openApp(name), gate, goal: name) == .deny(.blocked))
      #expect(throws: ErrorCode.denied) {
        try StepTarget.destination(.drive, after: .openApp(name), pid: 42, bundle: "com.apple." + id)
      }
    }
    #expect(evaluate(.openApp("Mail"), gate, goal: "check email") == .confirm(.launch))
    #expect(evaluate(.openApp("Mail"), gate, goal: "open mail please") == .allow)
    for id in ["com.apple.dt.Xcode", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92",
      "dev.zed.Zed", "org.alacritty", "net.kovidgoyal.kitty", "com.github.wez.wezterm"] {
      gate.frontmostBundleID = id
      #expect(evaluate(.typeText("hi"), gate) == .confirm(.terminal))
      #expect(evaluate(.keyCombo(key: .return, modifiers: []), gate) == .confirm(.terminal))
    }
  }

  @Test func clickConfirmationUsesLiveFacts() throws {
    var gate = GateContext(mode: .drive, killEngaged: false, frontmostBundleID: "app",
      target: .init(role: "AXButton", title: "Delete all"), secureInputActive: false,
      actionsInLastSecond: 0)
    let point = TargetSpec(bundleID: "app", point: .init(12, 24))
    var spoof = point
    spoof.title = "Next page"
    #expect(throws: ErrorCode.invalid) {
      try UIAction.click(spoof, button: .left, count: 1).validate()
    }
    let pending = PendingAction(.ui(.axPress(.init(bundleID: "app", title: "Next page")),
      .sensitive, app: "Mail", target: gate.target))
    for text in [pending.readback, pending.confirmationText] {
      #expect(!text.contains("Next page"))
      for fact in ["Delete all", "AXButton", "Mail", "sensitive"] { #expect(text.contains(fact)) }
    }
    let click = UIAction.click(point, button: .left, count: 1)
    for role in ["AXLink", "AXDockItem", "AXApplicationDockItem"] {
      gate.target = .init(role: role, title: " ")
      #expect(evaluate(click, gate) == .confirm(.unknown))
      gate.target?.label = "Notes"
      #expect(evaluate(click, gate) == .allow)
    }
    #expect(evaluate(.click(point, button: .right, count: 1), gate) == .confirm(.specialClick))
    #expect(evaluate(.click(point, button: .left, count: 2), gate) == .confirm(.specialClick))
    for verb in ["Run", "Execute", "Install", "Approve", "Authorize", "Allow", "Grant", "Accept"] {
      gate.target = .init(role: "AXButton", title: verb)
      #expect(evaluate(click, gate) == .confirm(.sensitive))
    }
  }
}

extension ComputerStepTests {
  @Test func nodeFieldsStayOnOneLine() {
    #expect(Node.field("a\nb\r\nc\u{2028}d") == "a b c d")
    #expect(Node.field(String(repeating: "a", count: 99)).count == 80)
  }
}

extension ComputerStepTests {
  @Test func cloudRequiresCompleteInspection() {
    for id in ["com.google.chrome", "COM.APPLE.SAFARI", "org.mozilla.firefox"] {
      let gate = GateContext(mode: .drive, killEngaged: false, frontmostBundleID: id,
        windowTitle: "Bank", secureInputActive: false, actionsInLastSecond: 0)
      #expect(evaluate(.say("hi"), gate) == .deny(.blocked))
      for complete in [true, false] {
        for truncated in [true, false] {
          #expect(ScreenCapturer.inspectionAllowsCapture(id: id, title: "Docs",
            complete: complete, truncated: truncated, cloud: true) == (complete && !truncated))
        }
      }
      #expect(ScreenCapturer.inspectionAllowsCapture(id: id, title: "Docs",
        complete: true, truncated: true, cloud: false))
      #expect(!ScreenCapturer.inspectionAllowsCapture(id: id, title: "Login",
        complete: true, truncated: true, cloud: false))
    }
  }
}

extension ComputerStepTests {
  @Test func localSidebarMatching() {
    let window = CGRect(x: -1200, y: 50, width: 1100, height: 800)
    let left = CGRect(x: -1180, y: 100, width: 200, height: 30)
    let right = left.offsetBy(dx: 700, dy: 0)
    let text = TargetFacts(role: "AXStaticText", label: "DEMO: build")
    let row = TargetFacts(role: "AXRow", title: "Demo build · 2m")
    func match(_ items: [(TargetFacts, CGRect?)]) -> Int? {
      T3Sidebar.match("Demo Build", in: items, window: window)
    }
    #expect(match([(text, right), (row, left), (text, left)]) == 2)
    #expect(match([(text, right), (row, left)]) == 1)
    let link = TargetFacts(role: "AXLink", title: "Demo build")
    #expect(match([(text, left.insetBy(dx: 5, dy: 5)), (link, left)]) == 1)
    #expect(match([(text, left), (text, left.offsetBy(dx: 0, dy: 45))]) == nil)
    #expect(match([(row, left), (row, left.offsetBy(dx: 0, dy: 45))]) == nil)
    #expect(match([(text, nil), (text, right), (row, .zero)]) == nil)
    #expect(match([(.init(role: "AXTextField", title: "Demo build"), left),
      (.init(role: "AXButton", title: "Demo build", isSecure: true), left)]) == nil)
    for role in ["AXLink", "AXGroup", "AXButton"] {
      #expect(match([(.init(role: role, title: "Demo build"), left)]) == 0)
    }
    // Grouped T3 threads repeat the title in a "<title> N threads..." header, even when scrolled to 1pt height.
    let clampedHeader = CGRect(x: -1190, y: 136, width: 278, height: 1)
    let clampedHeaderText = CGRect(x: -1161, y: 136, width: 181, height: 1)
    let clampedRow = CGRect(x: -1168, y: 136, width: 256, height: 1)
    let clampedRowText = CGRect(x: -1125, y: 136, width: 161, height: 1)
    let grouped: [(TargetFacts, CGRect?)] = [
      (.init(role: "AXButton", title: "Demo Build 2 threads with a pull request 2"), clampedHeader),
      (.init(role: "AXGroup"), clampedHeader),
      (.init(role: "AXStaticText", title: "Demo Build"), clampedHeaderText),
      (.init(role: "AXButton", label: "Demo Build, Working, Demo"), clampedRow),
      (.init(role: "AXStaticText", title: "Demo Build"), clampedRowText),
    ]
    let groupedPaths = [[0, 1], [0, 1, 0], [0, 1, 0, 0], [0, 2], [0, 2, 0]]
    #expect(T3Sidebar.match("Demo Build", in: grouped, window: window, paths: groupedPaths) == 4)
    // A collapsed group (only header present) still resolves to its single match.
    #expect(
      T3Sidebar.match(
        "Demo Build", in: Array(grouped.prefix(3)), window: window,
        paths: Array(groupedPaths.prefix(3))) == 2)
    // Geometry fallback without paths also filters non-overlapping group headers.
    let topRow = CGRect(x: -1180, y: 100, width: 260, height: 28)
    let secondRow = CGRect(x: -1160, y: 134, width: 240, height: 28)
    let ungroupedGeometry: [(TargetFacts, CGRect?)] = [
      (.init(role: "AXButton", title: "Demo Build 2 threads"), topRow),
      (.init(role: "AXStaticText", title: "Demo Build"), topRow.insetBy(dx: 8, dy: 4)),
      (.init(role: "AXButton", label: "Demo Build, Ready, Demo"), secondRow),
      (.init(role: "AXStaticText", title: "Demo Build"), secondRow.insetBy(dx: 8, dy: 4)),
    ]
    #expect(T3Sidebar.match("Demo Build", in: ungroupedGeometry, window: window) == 3)
  }

  @Test func catalystSubroleToleranceAndKeycodes() {
    for err: AXError in [.attributeUnsupported, .noValue] {
      #expect(AXInspector.attributeErrorAllowed(index: 1, role: "AXTextField", error: err))
      #expect(AXInspector.attributeErrorAllowed(index: 4, role: "AXGroup", error: err))
    }
    for role in ["AXGroup", "AXButton", "AXScrollArea"] {
      #expect(AXInspector.attributeErrorAllowed(index: 1, role: role, error: .failure))
      #expect(!AXInspector.attributeErrorAllowed(index: 1, role: role, error: .cannotComplete))
      #expect(!AXInspector.attributeErrorAllowed(index: 2, role: role, error: .failure))
      #expect(!AXInspector.attributeErrorAllowed(index: 4, role: role, error: .failure))
    }
    for inputRole in [
      "AXTextField", "AXSecureTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXWebArea",
    ] {
      #expect(!AXInspector.attributeErrorAllowed(index: 1, role: inputRole, error: .failure))
    }
    for key in KeyName.allCases {
      #expect(CGEventActuator.keyCode(for: key) != nil)
    }
    #expect(CGEventActuator.keyCode(for: .l) == 37)
    #expect(CGEventActuator.keyCode(for: .r) == 15)
    #expect(CGEventActuator.keyCode(for: .f) == 3)
  }

  @Test func localSidebarGateAllowsCodingThreadTitles() {
    let bundle = "com.t3tools.t3code"
    let installRow = TargetFacts(role: "AXButton", title: "Freefall install evaluation")
    let deployRow = TargetFacts(role: "AXStaticText", title: "Run deploy and publish v0.2.2")
    for title in ["Continue", "Confirm", "OK"] {
      for mode in [ComputerUseMode.background, .drive] {
        #expect(T3Sidebar.canSelect(
          facts: .init(role: "AXButton", title: title), mode: mode, killEngaged: false,
          bundleID: bundle, secureInputActive: false))
      }
    }
    let deleteButton = TargetFacts(role: "AXButton", title: "Demo", identifier: "delete-thread")
    let secureField = TargetFacts(role: "AXButton", title: "Demo", isSecure: true)

    #expect(T3Sidebar.canSelect(
      facts: installRow, mode: .background, killEngaged: false, bundleID: bundle,
      secureInputActive: false))
    #expect(T3Sidebar.canSelect(
      facts: deployRow, mode: .drive, killEngaged: false, bundleID: bundle,
      secureInputActive: false))
    #expect(!T3Sidebar.canSelect(
      facts: installRow, mode: .dryRun, killEngaged: false, bundleID: bundle,
      secureInputActive: false))
    #expect(!T3Sidebar.canSelect(
      facts: installRow, mode: .background, killEngaged: true, bundleID: bundle,
      secureInputActive: false))
    #expect(!T3Sidebar.canSelect(
      facts: installRow, mode: .background, killEngaged: false, bundleID: bundle,
      secureInputActive: true))
    #expect(!T3Sidebar.canSelect(
      facts: deleteButton, mode: .background, killEngaged: false, bundleID: bundle,
      secureInputActive: false))
    #expect(!T3Sidebar.canSelect(
      facts: secureField, mode: .background, killEngaged: false, bundleID: bundle,
      secureInputActive: false))
  }
}

// Spoken scroll, tab and zoom commands skip the planner in the modes that support them.
struct DirectActionTests {
  @Test func supportedModes() {
    let scroll = UIAction.scroll(dx: 0, dy: -4)
    let keys = [UIAction.keyCombo(key: .t, modifiers: [.command]),
      .keyCombo(key: .tab, modifiers: [.control]), .keyCombo(key: .plus, modifiers: [.command])]
    #expect(scroll.runsDirectly(in: .drive) && scroll.runsDirectly(in: .background))
    for key in keys { #expect(key.runsDirectly(in: .drive) && !key.runsDirectly(in: .background)) }
    // Guide and Dry-run never act, so the request stops before any capture or planning.
    for mode in [ComputerUseMode.guide, .dryRun] {
      for action in keys + [scroll] { #expect(!action.runsDirectly(in: mode)) }
    }
  }
}

struct TakeoverMovementTests {
  @Test func movingAwayFromConfirmIsNotATakeover() {
    let t = Instant.now
    var filter = MovementFilter()
    func moved(_ x: Double, _ ms: Int) -> Bool {
      filter.isTakeover(CGPoint(x: x, y: 0), from: .zero, at: t.advanced(by: .milliseconds(ms)))
    }
    #expect(!moved(4, 0))
    #expect(moved(5, 1))
    filter.settle(until: t.advanced(by: .seconds(2)))
    #expect(!moved(400, 100))
    #expect(!moved(800, 1999))
    // Still from the settled position once the allowance ends, so a small twitch is not a takeover.
    #expect(!moved(803, 2000))
    #expect(moved(820, 2001))
  }
}

struct PageAddressTests {
  @Test func addressesReduceToAHost() {
    #expect(AXInspector.host(URL(string: "https://Secure.Chase.com/a?token=1") as CFTypeRef?) == "secure.chase.com")
    #expect(AXInspector.host("https://example.com:8443/path" as CFString) == "example.com")
    for value: CFTypeRef? in [nil, "about:blank" as CFString, "" as CFString, 4 as CFNumber,
      URL(filePath: "/tmp/a.html") as CFTypeRef] {
      #expect(AXInspector.host(value) == nil)
    }
  }

  @Test func captureStopsOnABankAddress() {
    let id = "com.google.Chrome"
    #expect(ScreenCapturer.pageAllowsCapture(id: id, title: "Docs", hosts: []))
    #expect(ScreenCapturer.pageAllowsCapture(id: id, title: "Docs", hosts: ["example.com"]))
    #expect(!ScreenCapturer.pageAllowsCapture(id: id, title: "Docs", hosts: ["www.chase.com"]))
    #expect(!ScreenCapturer.pageAllowsCapture(id: id, title: "Chase", hosts: []))
    #expect(!ScreenCapturer.pageAllowsCapture(id: id, title: nil, hosts: ["example.com"]))
    #expect(ScreenCapturer.pageAllowsCapture(id: "com.apple.Notes", title: nil, hosts: []))
  }
}
