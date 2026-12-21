import Foundation

// Keep the 3-app screen-capture allowlist documented in SECURITY.md separate from resource gating.
public let heavyApps: Set<String> = [
  "com.ableton.live", "org.blenderfoundation.blender", "com.epicgames.UnrealEditor",
]
public func dawName(for bundleID: String) -> String? {
  let id = bundleID.lowercased()
  let prefixes: [(String, String)] = [
    ("com.ableton.live", "Ableton Live"),
    ("com.apple.logic", "Logic Pro"),
    ("com.apple.garageband", "GarageBand"),
    ("com.avid.protools", "Pro Tools"),
    ("com.image-line.flstudio", "FL Studio"),
    ("com.cockos.reaper", "REAPER"),
    ("com.steinberg.cubase", "Cubase"),
    ("com.presonus.studioone", "Studio One"),
    ("com.bitwig.studio", "Bitwig Studio"),
    ("se.propellerheads.reason", "Reason"),
    ("se.reasonstudios.reason", "Reason"),
  ]
  return prefixes.first { id.hasPrefix($0.0) }?.1
}
public func heavyAppName(for bundleID: String) -> String? {
  if let daw = dawName(for: bundleID) { return daw }
  let id = bundleID.lowercased()
  if id.contains("blender") { return "Blender" }
  if id.contains("unrealeditor") { return "Unreal Editor" }
  if id.contains("davinciresolve") { return "DaVinci Resolve" }
  return nil
}
public func isHeavyCreativeApp(_ bundleID: String) -> Bool {
  heavyApps.contains(bundleID) || heavyAppName(for: bundleID) != nil
}
public enum GateReason: Equatable, Sendable {
  case memory, render
  case app(String)
  case model
  public var message: String {
    switch self {
    case .memory: return "memory is tight"
    case .render: return "a render is running"
    case .model: return "another model is loaded"
    case .app(let id):
      let name = heavyAppName(for: id) ?? "a creative app"
      return (name == "Ableton Live" ? "Ableton" : name) + " is open"
    }
  }
}
public func evaluateResourceGate(_ s: ResourceSnapshot, model: String) -> GateVerdict {
  guard s.pressureLevel == 1 else { return .deny(.memory) }
  if s.heavyLockHeld { return .deny(.render) }
  if let id = s.heavyAppsRunning.first(where: isHeavyCreativeApp) {
    return .deny(.app(id))
  }
  // A warm model already holds its memory, so only a cold load needs headroom.
  if !s.loadedModels.contains(model) {
    guard s.modelBytes > 0, s.availableBytes >= s.modelBytes,
      s.availableBytes - s.modelBytes >= 2 << 30
    else { return .deny(.memory) }
  }
  return s.loadedModels.allSatisfy { $0 == model } ? .allow : .deny(.model)
}
public enum HeavyLockReader {
  struct Owner: Decodable { let pid: Int32 }
  public static func held(paths: [String]) -> Bool {
    paths.contains { path in
      let relative = path.hasPrefix("~/") ? String(path.dropFirst(2)) : path
      return held(URL(filePath: path.hasPrefix("/") ? path : NSHomeDirectory() + "/" + relative))
    }
  }
  public static func held(_ file: URL) -> Bool {
    do {
      let d = try Data(contentsOf: file)
      if d.isEmpty { return false }
      let pid = try JSONDecoder().decode(Owner.self, from: d).pid
      return pid <= 0 || kill(pid, 0) == 0 || errno != ESRCH
    } catch CocoaError.fileReadNoSuchFile { return false } catch { return true }
  }
}
public func requiredPermissions(_ mode: ComputerUseMode?) -> Set<Permission> {
  var p: Set<Permission> = [.microphone, .speechRecognition]
  if let mode {
    p.insert(.screenRecording)
    if mode == .drive || mode == .background {
      p.formUnion([.accessibility, .inputMonitoring])
    }
  }
  return p
}
public enum InputReading: Equatable, Sendable {
  case active(pid: Int32, bundle: String?)
  case idle
  case gone  // the process object no longer exists
  case failed  // Core Audio did not answer
}
/// Which processes are using a microphone. A failed read keeps the last known answer, so an
/// error during a recording never looks like the recording stopped.
public struct InputActivity {
  private var known = [UInt32: (pid: Int32, bundle: String)]()
  public private(set) var needsRetry = false
  public init() {}
  public mutating func update(_ readings: [UInt32: InputReading]) -> [Int32: String] {
    needsRetry = false
    var next = [UInt32: (pid: Int32, bundle: String)]()
    for (id, reading) in readings {
      switch reading {
      case .active(let pid, let bundle):
        // A missing name is also just a failed read if this process had one before.
        let old = known[id].flatMap { $0.pid == pid ? $0.bundle : nil }
        next[id] = (pid, bundle ?? old ?? "unknown")
      case .idle, .gone: break
      case .failed:
        needsRetry = true
        next[id] = known[id]
      }
    }
    known = next
    return Dictionary(next.values.map { ($0.pid, $0.bundle) }, uniquingKeysWith: { first, _ in first })
  }
}
public struct StudioPolicy {
  public static let calls: Set<String> = [
    "com.apple.FaceTime", "us.zoom.xos", "com.microsoft.teams2", "com.tinyspeck.slackmacgap",
    "com.hnc.Discord", "net.whatsapp.WhatsApp",
  ]
  // System speech/audio daemons used by macOS and Jarvis itself must never self-mute Jarvis.
  public static let ignoredInputs: Set<String> = [
    "com.apple.SpeechRecognitionCore.speechrecognitiond",
    "com.apple.speech.speechsynthesisd",
    "com.apple.audio.CoreAudio",
  ]
  private var cause: StudioCause?, clearSince: Instant?
  public var waitingToClear: Bool { cause != nil && clearSince != nil }
  public init() {}
  public mutating func update(
    front: String, inputs: [Int32: String], own: Int32, other: Bool, now: Instant
  ) -> StudioCause? {
    let ids = inputs.filter { $0.key != own && !Self.ignoredInputs.contains($0.value) }.values
    let live = "com.ableton.live"
    if other && ids.contains(live) {
      cause = .abletonInput
    } else if let id = ids.first(where: Self.calls.contains) {
      cause = .callApp(id)
    } else if other, let id = ids.first(where: { dawName(for: $0) != nil }) ?? ids.first {
      cause = .otherAppInput(id)
    } else {
      if clearSince == nil { clearSince = now }
      if let t = clearSince, t.duration(to: now) >= .milliseconds(1500) { cause = nil }
      return cause
    }
    clearSince = nil
    return cause
  }
}
public struct Hotkey: Codable, Hashable, Sendable {
  public var code, mods: UInt32
  public init(_ key: UInt32, _ mods: UInt32) {
    code = key
    self.mods = mods
  }
}
public enum HotkeyPolicy {
  // Default hotkeys: Control+Space (PTT), Option+M (Mute), Option+S (Studio).
  public static let defaults = [Hotkey(49, 4096), Hotkey(46, 2048), Hotkey(1, 2048)]
  public static func valid(_ h: Hotkey) -> Bool {
    h != Hotkey(49, 2048) && h.code < 128 && !(54...63).contains(h.code) && (h.code == 53 || h.mods & 7936 != 0)
  }
  /// Push-to-talk with Shift opens the typing box. Nil if that is already taken.
  public static func typing(_ keys: [Hotkey]) -> Hotkey? {
    guard let talk = keys.first, talk.mods & 512 == 0 else { return nil }
    let key = Hotkey(talk.code, talk.mods | 512)
    return valid(key) && !keys.contains(key) ? key : nil
  }
  /// Whether these keys are one of Jarvis's own shortcuts, the typing one included.
  public static func owns(_ key: KeyName, _ modifiers: Set<Modifier>, in keys: [Hotkey]) -> Bool {
    let bits: [Modifier: UInt32] = [.command: 256, .shift: 512, .option: 2048, .control: 4096]
    let mods = modifiers.reduce(0) { $0 | (bits[$1] ?? 0) }
    return (keys + [typing(keys)].compactMap { $0 }).contains {
      // 6912 is all four together.
      $0.code == UInt32(key.code) && $0.mods & 6912 == mods
    }
  }
  public static func conflicts(_ data: Data) -> Bool {
    let dict =
      try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    guard let binding = (dict?["AppleSymbolicHotKeys"] as? [String: Any])?["60"] as? [String: Any],
      binding["enabled"] as? Bool == true else { return false }
    guard let params = (binding["value"] as? [String: Any])?["parameters"] as? [Int],
      params.count == 3 else { return true }
    return params[1] == 49 && params[2] == 262144
  }
}
