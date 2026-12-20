import Carbon
import Foundation
import JarvisCore

public final class HotkeyCenter {
  private var refs = [UInt32: EventHotKeyRef](), handler: EventHandlerRef?
  public var onKey: ((UInt32, Bool) -> Void)?
  public init() {
    var events = [
      EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
      EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
    ]
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, ptr in
        guard let ptr, let event else { return OSStatus(eventNotHandledErr) }
        var key = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
          key.signature == OSType(jarvisTag)
        else { return OSStatus(eventNotHandledErr) }
        Unmanaged<HotkeyCenter>.fromOpaque(ptr).takeUnretainedValue().onKey?(
          key.id, GetEventKind(event) == kEventHotKeyPressed)
        return noErr
      }, 2, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
  }
  deinit {
    for ref in refs.values { UnregisterEventHotKey(ref) }
    if let handler { RemoveEventHandler(handler) }
  }
  private func register(_ key: Hotkey, _ id: UInt32) -> Bool {
    if let old = refs.removeValue(forKey: id) { UnregisterEventHotKey(old) }
    guard HotkeyPolicy.valid(key) else { return false }
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(
      key.code, key.mods, .init(signature: OSType(jarvisTag), id: id), GetApplicationEventTarget(),
      0, &ref)
    refs[id] = ref
    return status == noErr
  }
  public var pushToTalkRegistered: Bool { refs[0] != nil }
  public func configure(_ keys: [Hotkey]) -> Bool {
    var ok = true
    for (i, key) in keys.enumerated() { if !register(key, UInt32(i)) { ok = false } }
    return ok
  }
  public func configureTyping(_ key: Hotkey?) -> Bool {
    if let key { return register(key, 4) }
    if let ref = refs.removeValue(forKey: 4) { UnregisterEventHotKey(ref) }
    return false
  }
  public func arm(_ armed: Bool) {
    if armed {
      if refs[3] == nil { _ = register(.init(53, 0), 3) }
    } else if let ref = refs.removeValue(forKey: 3) {
      UnregisterEventHotKey(ref)
    }
  }
  public static func conflict() -> Bool {
    let process = Process()
    let out = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/defaults")
    process.arguments = ["export", "com.apple.symbolichotkeys", "-"]
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      return HotkeyPolicy.conflicts(out.fileHandleForReading.readDataToEndOfFile())
    } catch { return false }
  }
}
