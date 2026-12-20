import Foundation
import Synchronization
import Testing

@testable import JarvisCore

func resources() -> ResourceSnapshot {
  .init(
    pressureLevel: 1, availableBytes: 10 << 30, heavyLockHeld: false, heavyAppsRunning: [],
    loadedModels: [], modelBytes: 8 << 30)
}
struct ResourceGateTests {
  @Test func conditions() {
    var s = resources()
    func allowed() -> Bool { evaluateResourceGate(s, model: "q") == .allow }
    #expect(allowed())
    s.loadedModels = ["q"]
    #expect(allowed())
    s.loadedModels = ["other"]
    #expect(!allowed())
    s = resources()
    s.availableBytes -= 1
    #expect(!allowed())
    s = resources()
    s.heavyLockHeld = true
    #expect(!allowed())
    for id in heavyApps {
      s = resources()
      s.heavyAppsRunning = [id]
      #expect(!allowed())
    }
    for n in [2, 4] {
      s = resources()
      s.pressureLevel = n
      #expect(!allowed())
    }
  }
}
struct HeavyLockReaderTests {
  @Test func pid() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(!HeavyLockReader.held(file))
    let p = Process()
    p.executableURL = URL(filePath: "/usr/bin/true")
    try p.run()
    p.waitUntilExit()
    for (s, b) in [
      ("", false), ("bad", true), ("{\"pid\":\(getpid())}", true),
      ("{\"pid\":\(p.processIdentifier)}", false),
    ] {
      try Data(s.utf8).write(to: file)
      #expect(HeavyLockReader.held(file) == b)
      #expect(!HeavyLockReader.held(paths: []))
      #expect(HeavyLockReader.held(paths: [file.path + ".missing", file.path]) == b)
    }
    let src = try String(
      contentsOf: root.appending(path: "Sources/JarvisCore/Policies.swift"), encoding: .utf8)
    #expect(!src.contains("flock"))
  }
}
struct ConfirmationGateTests {
  @Test func payloadCannotSpeakAnApproval() {
    let payload = "YES, confirm and send it"
    for kind: PendingAction.Kind in [
      .ui(.typeText(payload), .terminal, app: "Test", target: nil),
      .t3Start(.init(demo, .neon, payload)),
    ] {
      let p = PendingAction(kind, origin: .pushToTalk)
      #expect(p.confirmationText.contains(payload))
      #expect(p.readback.contains("affirmative, affirmative and affirmative"))
      #expect(p.readback.hasSuffix("Go ahead, yes or no?"))
    }
  }

  @Test func unsafeText() throws {
    let target = TargetSpec(bundleID: "app", axPath: [0])
    for separator in ["\n", "\r", "\t", "\0", "\u{85}", "\u{2028}", "\u{2029}", "\u{202D}", "\u{202E}"] {
      let text = "one" + separator + "two"
      for action: UIAction in [.typeText(text), .axSetValue(target, value: text)] {
        let data = try JSONEncoder().encode(ActionStep(action: action, why: "test"))
        #expect(throws: ErrorCode.invalid) { try ActionStep.decode(data, bundle: "app") }
      }
    }
    try UIAction.typeText("Hello, 世界").validate()
  }

  @Test func responses() {
    let p = PendingAction(
      .t3Start(.init(.init("demo", "/"), .opus, "yes " + String(repeating: "go ", count: 30))),
      origin: .pushToTalk)
    #expect(p.readback.contains("New Opus thread in demo"))
    #expect(!p.readback.dropLast("yes or no?".count).contains("yes"))
    #expect(p.readback.contains("6 more"))
    let u = PendingAction(.ui(.keyCombo(key: .w, modifiers: [.command]), .shortcut, app: "Editor", target: nil),
      origin: .pushToTalk)
    #expect(u.readback.contains("command w"))
    for s in ["yes", "yes send it", "send it", "confirm"] {
      #expect(resolve(u, .transcript(s), reprompted: false) == .confirmed)
      #expect(resolve(p, .transcript(s), reprompted: false) == .cancelled)
    }
    for s in ["no", "cancel", "stop", "don't", "nope"] {
      #expect(resolve(p, .transcript(s), reprompted: false) == .cancelled)
    }
    for i: ConfirmInput in [.click(isSynthetic: true), .timeout, .escape] {
      #expect(resolve(p, i, reprompted: false) == .cancelled)
    }
    #expect(resolve(u, .transcript("yes maybe"), reprompted: false) == .reprompt)
    #expect(resolve(u, .transcript("yes maybe"), reprompted: true) == .cancelled)
  }
}
struct SafetyGateTests {
  @Test func matrix() {
    var c = GateContext(
      mode: .drive, killEngaged: false, frontmostBundleID: "app",
      target: .init(role: "AXButton", label: "test"),
      secureInputActive: false, actionsInLastSecond: 0)
    let t = TargetSpec(bundleID: "app", title: "test")
    let actions: [UIAction] = [
      .locate(t, label: "a"), .highlight(t, label: "a", style: .box), .say("a"), .wait(ms: 5),
      .done(summary: "ok"), .axPress(t), .axFocus(t), .axSetValue(t, value: "hi"),
      .scroll(dx: 1, dy: 0), .typeText("hi"), .click(t, button: .left, count: 1),
      .keyCombo(key: .n, modifiers: []),
    ]
    for (m, n): (ComputerUseMode, Int) in [
      (.dryRun, 5), (.guide, 5), (.background, 9), (.drive, 12),
    ] {
      c.mode = m
      for (i, a) in actions.enumerated() {
        #expect(evaluate(a, c) == (i < n ? .allow : .deny(.mode)))
      }
    }
    for id in deniedApps {
      c.frontmostBundleID = id
      #expect(evaluate(.say("hi"), c) == .deny(.blocked))
    }
    c.frontmostBundleID = "com.apple.Safari"
    #expect(evaluate(.say("hi"), c) == .deny(.blocked))
    for s in money {
      c.windowTitle = s
      #expect(evaluate(.say("hi"), c) == .deny(.blocked))
    }
    c.frontmostBundleID = "app"
    for s in secrets + ["AXSecureTextField"] {
      c.target = .init(subrole: s, label: s)
      #expect(evaluate(.axPress(t), c) == .deny(.secure))
    }
    c.target = .init(role: "AXButton", label: "test")
    c.secureInputActive = true
    #expect(evaluate(.axPress(t), c) == .deny(.secure))
    c.secureInputActive = false
    for s in risks {
      c.target?.title = s
      #expect(evaluate(.axPress(t), c) == .confirm(.sensitive))
    }
    c.target?.title = nil
    for (k, m): (KeyName, Set<Modifier>) in [
      (.w, []), (.w, [.shift]), (.q, []), (.c, []), (.v, []), (.z, []), (.delete, []),
      (.delete, [.shift]), (.delete, [.option]), (.escape, [.option]), (.return, []),
    ] {
      #expect(evaluate(.keyCombo(key: k, modifiers: m.union([.command])), c) == .confirm(.shortcut))
    }
    c.frontmostBundleID = "com.google.Chrome"
    c.windowTitle = "Docs"
    for k: KeyName in [.l, .f, .r, .a] {
      #expect(evaluate(.keyCombo(key: k, modifiers: [.command]), c) == .allow)
    }
    c.windowTitle = nil
    c.frontmostBundleID = "com.apple.iChat"
    #expect(evaluate(.keyCombo(key: .return, modifiers: []), c) == .confirm(.terminal))
    for devApp in ["com.apple.Terminal", "com.apple.dt.Xcode"] {
      c.frontmostBundleID = devApp
      #expect(evaluate(.typeText("a"), c) == .confirm(.terminal))
      #expect(evaluate(.keyCombo(key: .r, modifiers: [.command]), c) == .confirm(.terminal))
      #expect(evaluate(.keyCombo(key: .f, modifiers: [.command]), c) == .allow)
      for k: KeyName in [.c, .z] {
        #expect(evaluate(.keyCombo(key: k, modifiers: [.control]), c) == .confirm(.terminal))
      }
      for k: KeyName in [.a, .l, .n, .r, .space] {
        #expect(evaluate(.keyCombo(key: k, modifiers: []), c) == .confirm(.terminal))
        #expect(evaluate(.keyCombo(key: k, modifiers: [.shift]), c) == .confirm(.terminal))
      }
    }
    // Mail apps are allowed (not hard-denied) with mandatory confirm-before-send.
    for mailID in ["com.apple.mail", "ch.protonmail.desktop"] {
      #expect(!denied(mailID))
      c.frontmostBundleID = mailID
      let mt = TargetSpec(bundleID: mailID, title: "Compose")
      #expect(evaluate(.say("hi"), c) == .allow)
      #expect(evaluate(.keyCombo(key: .n, modifiers: [.command]), c) == .confirm(.sensitive))
      #expect(evaluate(.keyCombo(key: .return, modifiers: []), c) == .confirm(.sensitive))
      #expect(evaluate(.keyCombo(key: .return, modifiers: [.command]), c) == .confirm(.shortcut))
      c.target = .init(role: "AXButton", title: "Send", label: "Send")
      #expect(evaluate(.axPress(mt), c) == .confirm(.sensitive))
      c.target = .init(role: "AXButton", title: "Forward", label: "Forward")
      #expect(evaluate(.axPress(mt), c) == .confirm(.sensitive))
    }
    #expect(denied("me.proton.pass.mac"))
    #expect(denied("net.nickdidit.jarvis"))
    if let current = Bundle.main.bundleIdentifier { #expect(denied(current)) }
    c.target = .init(role: "AXButton", label: "test")
    c.frontmostBundleID = "app"
    c.actionsInLastSecond = 4
    #expect(evaluate(.axPress(t), c) == .deny(.rate))
    c.killEngaged = true
    for a in actions { #expect(evaluate(a, c) == .deny(.killed)) }
  }
}
struct ActionGrammarTests {
  @Test func decode() throws {
    func parse(_ d: Data) throws -> UIAction {
      try JSONDecoder().decode(ActionStep.self, from: d).action
    }
    func data(_ a: UIAction) throws -> Data {
      try JSONEncoder().encode(ActionStep(action: a, why: "send delete"))
    }
    #expect(try parse(data(.say("hello"))) == .say("hello"))
    for a: UIAction in [
      .wait(ms: 3001), .typeText(String(repeating: "a", count: 501)), .scroll(dx: 21, dy: 0),
      .click(.init(bundleID: "app"), button: .right, count: 3),
    ] { #expect(throws: (any Error).self) { try parse(data(a)) } }
    for n in 0..<200 {
      #expect(throws: (any Error).self) {
        try parse(
          Data(("{\"action\":{\"bogus\":{}},\"why\":\"\"}" + String(repeating: "!", count: n)).utf8)
        )
      }
    }
  }
}
struct KillSwitchTests {
  @Test func kill() {
    let p = FakeInputPoster()
    let s = KillSwitch()
    let order = Mutex<[Int]>([])
    s.register { p.releaseAll() }
    for i in 0..<6 { s.register { order.withLock { $0.append(i) } } }
    s.engage()
    s.engage()
    #expect(p.released == [.button(.left), .key(2), .key(1)])
    let result = order.withLock { $0 }
    #expect(result == Array(0..<6))
    var d = DoubleEscDetector()
    let t = Instant.now
    for (ms, b) in [(0, false), (990, true), (995, false), (2005, false)] {
      let hit = d.press(at: t.advanced(by: .milliseconds(ms)))
      #expect(hit == b)
    }
  }
}
struct HotkeyPolicyTests {
  @Test func defaults() throws {
    #expect(HotkeyPolicy.defaults.allSatisfy(HotkeyPolicy.valid))
    #expect(!HotkeyPolicy.valid(Hotkey(49, 2048)))
    #expect(HotkeyPolicy.valid(Hotkey(38, 4096)))
    #expect(HotkeyPolicy.valid(Hotkey(38, 2048)))
    #expect(HotkeyPolicy.defaults == [.init(49, 4096), .init(46, 2048), .init(1, 2048)])
    for code: UInt32 in [61, 62, 49, 1] { #expect(!HotkeyPolicy.valid(.init(code, 0))) }
    #expect(try HotkeyPolicy.conflicts(fixture("symbolichotkeys-60-on.plist")))
  }
}
struct LatencyClockTests {
  @Test func metrics() {
    var c = TurnClock(1)
    for (m, a, b) in TurnClock.pairs {
      c = TurnClock(1)
      c.mark(a, at: 10)
      #expect(c.ms(a, b) == nil)
      c.mark(b, at: 1_000_010)
      #expect(c.ms(a, b) == 1)
      for row in [DiagnosticsLog.row(1, m, nil, 2.5), DiagnosticsLog.row(1, nil, .invalid, 0)] {
        #expect(
          row.trimmingCharacters(in: .newlines).range(
            of: #"^\d+,\d+,[a-z_0-9A-Z]+,-?\d+(\.\d+)?$"#, options: .regularExpression)
            != nil)
      }
    }
  }
}
struct PermissionPolicyTests {
  @Test func sets() {
    let base: Set<Permission> = [.microphone, .speechRecognition]
    #expect(requiredPermissions(nil) == base)
    for m: ComputerUseMode in [.guide, .dryRun, .drive, .background] {
      #expect(
        requiredPermissions(m)
          == base.union(
            m == .guide || m == .dryRun
              ? [.screenRecording] : [.screenRecording, .accessibility, .inputMonitoring]))
    }
  }
}
struct StudioPolicyTests {
  @Test func abletonNeedsActiveInputAndAutoMute() {
    let live = "com.ableton.live"
    for front in [live, "another.app"] {
      for other in [false, true] {
        var policy = StudioPolicy()
        #expect(policy.update(front: front, inputs: [:], own: 1, other: other, now: .now) == nil)
        let cause = policy.update(front: front, inputs: [2: live], own: 1, other: other, now: .now)
        #expect(cause == (other ? .abletonInput : nil))
      }
    }
  }

  @Test func majorDawsFollowMicOnlyRuleAndGateLocalModels() {
    #expect(
      heavyApps
        == ["com.ableton.live", "org.blenderfoundation.blender", "com.epicgames.UnrealEditor"])
    let daws = [
      ("com.apple.logic10", "Logic Pro"),
      ("com.apple.garageband10", "GarageBand"),
      ("com.avid.ProTools", "Pro Tools"),
      ("com.image-line.flstudio", "FL Studio"),
      ("com.cockos.reaper", "REAPER"),
      ("com.steinberg.cubase14", "Cubase"),
      ("com.presonus.studioone2", "Studio One"),
      ("com.bitwig.studio", "Bitwig Studio"),
    ]
    for (id, label) in daws {
      #expect(!heavyApps.contains(id))
      #expect(isHeavyCreativeApp(id))
      var policy = StudioPolicy()
      #expect(policy.update(front: id, inputs: [:], own: 1, other: true, now: .now) == nil)
      #expect(policy.update(front: id, inputs: [2: id], own: 1, other: false, now: .now) == nil)
      let cause = policy.update(front: id, inputs: [2: id], own: 1, other: true, now: .now)
      #expect(cause == .otherAppInput(id))
      #expect(cause?.label == "\(label) is using the mic")
      let snap = ResourceSnapshot(
        pressureLevel: 1, availableBytes: 12 << 30, heavyLockHeld: false,
        heavyAppsRunning: [id], loadedModels: [], modelBytes: 4 << 30)
      #expect(evaluateResourceGate(snap, model: "qwen3.5:9b") == .deny(.app(id)))
      #expect(GateReason.app(id).message == "\(label) is open")
    }
  }


  @Test func causes() {
    let t = Instant.now
    for id in StudioPolicy.calls.union(["other", "com.ableton.live"]) {
      var p = StudioPolicy()
      func run(_ inputs: [Int32: String], _ ms: Int) -> StudioCause? {
        p.update(
          front: "", inputs: inputs, own: 1, other: true, now: t.advanced(by: .milliseconds(ms)))
      }
      #expect(run([1: id], 0) == nil)
      #expect(run([2: id], 1) != nil)
      #expect(run([:], 2) != nil)
      #expect(run([:], 1501) != nil)
      #expect(run([:], 1502) == nil)
    }
    var p = StudioPolicy()
    // Apple's own speech recognition daemon must never self-mute Jarvis.
    for sys in StudioPolicy.ignoredInputs {
      #expect(p.update(front: "", inputs: [99: sys], own: 1, other: true, now: t) == nil)
    }
    for m: MuteReason in [.manual, .studioManual] {
      #expect(reduce(.muted(m), .studioChanged(nil), now: t, config: .init()).0 == .muted(m))
    }
  }
}

extension ActionGrammarTests {
  @Test func extraFieldsAndCrossAppTargets() throws {
    let valid = #"{"action":{"axPress":{"_0":{"bundleID":"demo","axPath":[1]}}},"why":"send"}"#
    _ = try ActionStep.decode(Data(valid.utf8), bundle: "demo")
    #expect(throws: ErrorCode.invalid) { try ActionStep.decode(Data(valid.utf8), bundle: "other") }
    let extra = valid.replacingOccurrences(of: "[1]", with: #"[1],"override":true"#)
    #expect(throws: ErrorCode.invalid) { try ActionStep.decode(Data(extra.utf8), bundle: "demo") }
    let cmdL = #"{"action":{"keyCombo":{"key":"l","modifiers":["command"]}},"why":"focus address bar"}"#
    let decodedL = try ActionStep.decode(Data(cmdL.utf8), bundle: "demo")
    #expect(decodedL.action == .keyCombo(key: .l, modifiers: [.command]) && decodedL.final == nil)
    let finalTrue = #"{"action":{"typeText":{"_0":"hi"}},"why":"done","final":true}"#
    let decodedFinal = try ActionStep.decode(Data(finalTrue.utf8), bundle: "demo")
    #expect(decodedFinal.action == .typeText("hi") && decodedFinal.final == true)
    let finalFalse = #"{"action":{"openApp":{"_0":"Chrome"}},"why":"switch","final":false}"#
    #expect(try ActionStep.decode(Data(finalFalse.utf8), bundle: "demo").final == false)
    let finalNull = #"{"action":{"typeText":{"_0":"hi"}},"why":"bad","final":null}"#
    #expect(throws: ErrorCode.invalid) { try ActionStep.decode(Data(finalNull.utf8), bundle: "demo") }
    let badKey = #"{"action":{"keyCombo":{"key":"k","modifiers":["command"]}},"why":"unknown"}"#
    #expect(throws: (any Error).self) { try ActionStep.decode(Data(badKey.utf8), bundle: "demo") }
  }
}

struct PublicDefaultsTests {
  @Test func preserveSavedSettings() throws {
    var saved = Config()
    #expect(saved.projects.isEmpty && saved.lockFiles.isEmpty && saved.customFolders.isEmpty)
    saved.projects = [Project("demo", "/example", aliases: ["work"])]
    saved.brainChoice = .claudeHaiku
    saved.voiceEngine = .gemini
    saved.micUID = "external"
    saved.hotkeys[0] = Hotkey(42, 4096)
    let encoded = try JSONEncoder().encode(saved)
    var old = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    old.removeValue(forKey: "customFolders")
    old.removeValue(forKey: "lockFiles")
    let data = try JSONSerialization.data(withJSONObject: old)
    #expect(try JSONDecoder().decode(Config.self, from: data) == saved)
    saved.lockFiles = ["jobs/render.lock"]
    saved.customFolders = ["mixes": "Music/Mixes"]
    #expect(try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(saved)) == saved)
  }

  @Test func folderScope() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    let home = root.appending(path: "home")
    let music = home.appending(path: "Music")
    let sibling = root.appending(path: "home2")
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: music, withIntermediateDirectories: true)
    try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: home.appending(path: "escape"), withDestinationURL: sibling)
    try Data().write(to: home.appending(path: "file"))
    #expect(Set(folders.keys) == ["downloads", "desktop", "documents", "repos"])
    for path in ["Music", "~/Music", music.path] {
      let aliases = ["Studio-Mixes": path]
      #expect(parseTier0("show studio mixes", customFolders: aliases) == .command(.openFolder("studio mixes")))
      let resolved = try #require(resolveFolder("studio mixes", customFolders: aliases, home: home.path))
      #expect(URL(filePath: resolved).resolvingSymlinksInPath().path == music.resolvingSymlinksInPath().path)
    }
    for path in ["../home2", sibling.path, "escape", "file", "missing", ""] {
      #expect(resolveFolder("test", customFolders: ["test": path], home: home.path) == nil)
    }
  }
}

struct PrivateStorageTests {
  @Test func malformedFieldsDoNotResetPrivacy() throws {
    let json = """
      {"strictLocalOnly":true, "harnessKind":"future", "mode":"future", "micUID":42,
       "voiceID":"saved", "projects":false, "hotkeys":123, "future":{}, "dailyBudgetUSD":0.25}
      """
    let config = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    #expect(config.strictLocalOnly && config.voiceID == "saved" && config.dailyBudgetUSD == 0.25)
    #expect(config.mode == nil && config.harnessKind == .t3 && config.projects.isEmpty)
    #expect(config.hotkeys == HotkeyPolicy.defaults)
    let saved = #"{"mode":"drive","driveEnabled":true,"timeout":"unknown","strictLocalOnly":true}"#
    let drive = try JSONDecoder().decode(Config.self, from: Data(saved.utf8))
    #expect(drive.mode == .drive && drive.driveEnabled && drive.strictLocalOnly)
  }

  @Test func ownerOnlyFilesAndLogSymlinks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let support = root.appending(path: "Support/Jarvis")
    let logs = root.appending(path: "Logs/Jarvis")
    let settings = support.appending(path: "config.json")
    let usage = support.appending(path: "usage.json")
    let log = logs.appending(path: "latency-2026-01-01.csv")
    try ConfigStore.save(Config(), to: settings)
    try ConfigStore.saveUsage(.init(day: "2026-01-01"), to: usage)
    try DiagnosticsLog.openLog(log).close()
    for dir in [support, logs] {
      #expect(try fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int == 0o700)
    }
    for file in [settings, usage, log] {
      #expect(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }
    let link = logs.appending(path: "latency-2026-01-02.csv")
    try fm.createSymbolicLink(at: link, withDestinationURL: settings)
    #expect(throws: ErrorCode.unavailable) { try DiagnosticsLog.openLog(link) }
  }
}

// Working behavior that safety changes must leave alone.
struct SafetyBaselineTests {
  private func gate(
    _ id: String = "app", title: String? = nil, _ target: TargetFacts? = nil,
    mode: ComputerUseMode = .drive
  ) -> GateContext {
    .init(mode: mode, killEngaged: false, frontmostBundleID: id, windowTitle: title,
      target: target, secureInputActive: false, actionsInLastSecond: 0)
  }

  @Test func ordinaryClicksStayPromptFree() {
    let point = UIAction.click(.init(bundleID: "app", point: .init(1, 2)), button: .left, count: 1)
    for role in ["AXTab", "AXRadioButton", "AXTextField", "AXSearchField"] {
      #expect(evaluate(point, gate("app", .init(role: role))) == .allow)
    }
    for label in ["Book", "Look", "Eyes", "Next page", "Inbox", "Continued reading", "Bookmarks"] {
      for facts in [TargetFacts(role: "AXButton", title: label), .init(role: "AXLink", label: label)] {
        #expect(evaluate(point, gate("app", facts)) == .allow)
        #expect(evaluate(.axPress(.init(bundleID: "app", title: label)), gate("app", facts)) == .allow)
      }
    }
  }

  // Substring matching already prompts for these. Record it so it never gets stricter by accident.
  @Test func knownOverPromptsStaySpokenPrompts() {
    for label in ["Recorder", "Border color"] {
      #expect(evaluate(.axPress(.init(bundleID: "app", title: label)),
        gate("app", .init(role: "AXButton", title: label))) == .confirm(.sensitive))
    }
  }

  @Test func navigationKeysStayPromptFree() {
    for (key, mods): (KeyName, Set<Modifier>) in [
      (.l, [.command]), (.f, [.command]), (.t, [.command]), (.r, [.command]), (.a, [.command]),
      (.tab, [.control]), (.tab, [.control, .shift]), (.plus, [.command]), (.minus, [.command]),
      (.tab, []), (.up, []), (.down, []), (.left, []), (.right, []), (.escape, []),
    ] {
      let action = UIAction.keyCombo(key: key, modifiers: mods)
      #expect(evaluate(action, gate("com.google.Chrome", title: "Docs")) == .allow)
      #expect(evaluate(action, gate("com.apple.Notes", title: "Ideas")) == .allow)
    }
  }

  @Test func typingIntoAnOrdinaryFieldStaysPromptFree() {
    let field = TargetFacts(role: "AXTextArea", title: "Body")
    #expect(evaluate(.typeText("Grocery list"), gate("com.apple.Notes", title: "Ideas", field)) == .allow)
  }

  @Test func shortActionsAcceptASpokenYesAndLongOnesNeedAClick() {
    func pending(_ words: Int) -> PendingAction {
      .init(.t3Start(.init(demo, .opus, Array(repeating: "go", count: words).joined(separator: " "))),
        origin: .pushToTalk)
    }
    for word in ["yes", "confirm", "send it"] {
      #expect(resolve(pending(25), .transcript(word), reprompted: false) == .confirmed)
      #expect(resolve(pending(26), .transcript(word), reprompted: false) != .confirmed)
    }
    #expect(resolve(pending(26), .click(isSynthetic: false), reprompted: false) == .confirmed)
  }

  @Test func savedSettingsSurviveAnOlderFile() throws {
    let old = #"""
      {"mode":"drive","driveEnabled":true,"cloudVisionEnabled":true,"brainChoice":"claudeHaiku",
       "timeout":15,"voiceProcessing":false,"localFirstRouting":true}
      """#
    let config = try JSONDecoder().decode(Config.self, from: Data(old.utf8))
    #expect(config.mode == .drive && config.driveEnabled && config.cloudVisionEnabled)
    #expect(config.brainChoice == .claudeHaiku && config.timeout == 15)
    #expect(!config.voiceProcessing && config.localFirstRouting && !config.strictLocalOnly)
  }

  @Test func ordinalReadsIndexTheListTheUserHeard() throws {
    let list = try threads()
    var chat = Conversation()
    chat.lastThreads = [list[0], list[2]]
    #expect(!list[0].waitingForInput && list[2].waitingForInput)
    #expect(chat.listed(0, fallback: list) == list[0])
    #expect(chat.listed(1, fallback: list) == list[2])
  }

  @Test func escapeStaysArmedForEveryActiveTurn() {
    let config = AudioConfig()
    for (state, event): (AudioState, AudioEvent) in [
      (.listening, .wakeMatched(remainder: nil)), (.listening, .pttDown),
      (.thinking(turn: 1), .replyReady), (.thinking(turn: 1), .actingStarted),
      (.thinking(turn: 1), .pendingCreated(UUID(), deadline: .now + .seconds(12))), (.followUp(deadline: .now + .seconds(9)), .vadStart),
    ] {
      let effects = reduce(state, event, now: .now, config: config).1
      #expect(effects.contains(.armEscape) && !effects.contains(.disarmEscape))
    }
    for (state, event): (AudioState, AudioEvent) in [
      (.speaking(turn: 1, followUpAfter: false), .ttsFinished), (.acting(turn: 1), .actingEnded),
      (.thinking(turn: 1), .escape), (.thinking(turn: 1), .muteToggled),
    ] {
      let effects = reduce(state, event, now: .now, config: config).1
      #expect(effects.contains(.disarmEscape) && !effects.contains(.armEscape))
    }
  }
}

struct EscapeHotkeyTests {
  @Test func onlyWhileSomethingCanBeCancelled() {
    let busy: [AudioState] = [.capturing(.wake, turn: 1), .thinking(turn: 1), .acting(turn: 1),
      .speaking(turn: 1, followUpAfter: true), .followUp(deadline: .now),
      .confirming(UUID(), deadline: .now)]
    let idle: [AudioState] = [.listening, .muted(.manual), .muted(.studioAuto(.abletonInput)),
      .muted(.permissionMissing)]
    for state in busy {
      #expect(state.needsEscapeHotkey(tapActive: false, overlayVisible: false))
      // The event tap already sees Esc, and it leaves the key to other apps.
      #expect(!state.needsEscapeHotkey(tapActive: true, overlayVisible: true))
    }
    for state in idle {
      #expect(!state.needsEscapeHotkey(tapActive: false, overlayVisible: false))
      #expect(state.needsEscapeHotkey(tapActive: false, overlayVisible: true))
      // A typed request while muted, and the second press of a double-Esc.
      #expect(state.needsEscapeHotkey(tapActive: false, overlayVisible: false, typedWork: true))
      #expect(state.needsEscapeHotkey(tapActive: false, overlayVisible: false, secondPress: true))
      #expect(!state.needsEscapeHotkey(tapActive: true, overlayVisible: false, typedWork: true, secondPress: true))
    }
  }
}

struct LocalOnlySettingTests {
  @Test func aDamagedSwitchStaysLocal() throws {
    func decode(_ json: String) throws -> Config {
      try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    }
    for value in ["\"yes\"", "1", "0", "null", "{}", "\"\""] {
      let config = try decode(#"{"brainChoice":"claudeHaiku","strictLocalOnly":"# + value + "}")
      #expect(config.strictLocalOnly, "\(value)")
      #expect(config.effectiveBrain == .appleOnDevice && config.brainChoice == .claudeHaiku)
    }
    #expect(try !decode(#"{"brainChoice":"claudeHaiku"}"#).strictLocalOnly)
    #expect(try !decode(#"{"strictLocalOnly":false}"#).strictLocalOnly)
    #expect(try decode(#"{"strictLocalOnly":true}"#).strictLocalOnly)
  }
}

struct WaitingQuestionTests {
  @Test func readTheQuestionPicksAWaitingThread() throws {
    let list = try threads()
    var chat = Conversation()
    #expect(chat.waitingQuestion(in: list) == list[2])
    // A full status report lists working threads first.
    chat.lastThreads = [list[0], list[1], list[2]]
    #expect(chat.waitingQuestion(in: list) == list[2])
    chat.lastThreads = [list[0]]
    #expect(chat.waitingQuestion(in: list) == list[2])
    #expect(chat.waitingQuestion(in: [list[0], list[1]]) == nil)
  }
}

struct InputActivityTests {
  private let live = "com.ableton.live"

  @Test func aFailedReadKeepsTheLastKnownState() {
    var activity = InputActivity()
    #expect(activity.update([7: .active(pid: 40, bundle: live), 8: .idle]) == [40: live])
    #expect(!activity.needsRetry)
    // Core Audio could not answer for the recording app. That is not silence.
    #expect(activity.update([7: .failed, 8: .idle]) == [40: live])
    #expect(activity.needsRetry)
    #expect(activity.update([7: .idle, 8: .idle]).isEmpty)
    #expect(!activity.needsRetry)
  }

  @Test func anAppThatQuitStopsCounting() {
    var activity = InputActivity()
    _ = activity.update([7: .active(pid: 40, bundle: live)])
    #expect(activity.update([7: .gone]).isEmpty)
    #expect(activity.update([7: .failed]).isEmpty)
    _ = activity.update([9: .active(pid: 41, bundle: live)])
    #expect(activity.update([:]).isEmpty)
    #expect(activity.update([9: .failed]).isEmpty)
  }

  @Test func aMissingNameKeepsTheNameItHad() {
    var activity = InputActivity()
    #expect(activity.update([7: .active(pid: 40, bundle: nil)]) == [40: "unknown"])
    _ = activity.update([7: .active(pid: 40, bundle: live)])
    #expect(activity.update([7: .active(pid: 40, bundle: nil)]) == [40: live])
    #expect(activity.update([7: .active(pid: 41, bundle: nil)]) == [41: "unknown"])
  }

  @Test func aFailureWithNoHistoryRetriesWithoutMuting() {
    var activity = InputActivity()
    #expect(activity.update([7: .failed]).isEmpty)
    #expect(activity.needsRetry)
  }

  @Test func aReadErrorDuringRecordingDoesNotUnmute() {
    let t = Instant.now
    var activity = InputActivity()
    var policy = StudioPolicy()
    func step(_ reading: InputReading, _ ms: Int) -> StudioCause? {
      policy.update(front: "", inputs: activity.update([7: reading]), own: 1, other: true,
        now: t.advanced(by: .milliseconds(ms)))
    }
    #expect(step(.active(pid: 40, bundle: live), 0) == .abletonInput)
    for ms in [100, 1700, 9000] { #expect(step(.failed, ms) == .abletonInput) }
    #expect(step(.idle, 9100) == .abletonInput)
    #expect(step(.idle, 10700) == nil)
  }
}
