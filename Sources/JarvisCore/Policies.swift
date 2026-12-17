import Foundation

public let heavyApps: Set<String> = [
  "com.ableton.live", "org.blenderfoundation.blender", "com.epicgames.UnrealEditor",
]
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
      return
        (id.contains("blender") ? "Blender" : id.contains("ableton") ? "Ableton" : "Unreal Editor")
        + " is open"
    }
  }
}
public func evaluateResourceGate(_ s: ResourceSnapshot, model: String) -> GateVerdict {
  guard s.pressureLevel == 1 else { return .deny(.memory) }
  if s.heavyLockHeld { return .deny(.render) }
  if let id = s.heavyAppsRunning.intersection(heavyApps).first { return .deny(.app(id)) }
  guard s.modelBytes > 0, s.availableBytes >= s.modelBytes,
    s.availableBytes - s.modelBytes >= 2 << 30
  else { return .deny(.memory) }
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
    if mode == .drive || mode == .background { p.insert(.accessibility) }
  }
  return p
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
    if front == live {
      cause = .abletonFrontmost
    } else if ids.contains(live) {
      cause = .abletonInput
    } else if let id = ids.first(where: Self.calls.contains) {
      cause = .callApp(id)
    } else if other, let id = ids.first {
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
