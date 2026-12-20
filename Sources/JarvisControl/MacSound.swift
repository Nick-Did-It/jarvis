import AppKit
import AudioToolbox
import JarvisCore

protocol SoundOutput {
  var volume: Float? { get }
  var muted: Bool? { get }
  func setVolume(_ value: Float) -> Bool
  func setMuted(_ value: Bool) -> Bool
}

private struct DefaultOutput: SoundOutput {
  private let device = current()
  private static func current() -> AudioObjectID? {
    read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
      kAudioObjectPropertyScopeGlobal)
  }
  private static func read(_ id: AudioObjectID, _ key: UInt32,
    _ scope: UInt32 = kAudioDevicePropertyScopeOutput) -> UInt32? {
    var address = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var bits: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &bits) == noErr else { return nil }
    return bits
  }
  private func change(_ key: UInt32, _ bits: UInt32? = nil) -> Bool {
    guard let device, device != kAudioObjectUnknown else { return false }
    var address = AudioObjectPropertyAddress(mSelector: key, mScope: kAudioDevicePropertyScopeOutput,
      mElement: kAudioObjectPropertyElementMain)
    var writable: DarwinBoolean = false
    guard AudioObjectIsPropertySettable(device, &address, &writable) == noErr, writable.boolValue
    else { return false }
    guard var bits else { return true }
    guard device == Self.current() else { return false }
    return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: bits)), &bits) == noErr
  }
  private let level = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
  var volume: Float? {
    guard let device, change(level) else { return nil }
    return Self.read(device, level).map(Float.init(bitPattern:))
  }
  var muted: Bool? { device.flatMap { Self.read($0, kAudioDevicePropertyMute) }.map { $0 != 0 } }
  func setVolume(_ value: Float) -> Bool { change(level, value.bitPattern) }
  func setMuted(_ value: Bool) -> Bool { change(kAudioDevicePropertyMute, value ? 1 : 0) }
}

extension VolumeRequest {
  public func perform(origin: TurnOrigin, state: AudioState, kill: KillSwitch) -> String {
    guard !state.isMuted, !kill.isEngaged else { return "Sound controls are paused." }
    return apply(to: DefaultOutput(), origin: origin)
  }
  func apply(to output: SoundOutput, origin: TurnOrigin) -> String {
    let unavailable = "This output has no volume control."
    guard let current = output.volume, (0...1).contains(current) else { return unavailable }
    let requested: Float
    switch self {
    case .query:
      return "Volume is \(Int((current * 100).rounded())) percent." + (output.muted == true ? " Sound is muted." : "")
    case .mute(let mute):
      if !mute && origin == .roomAudio && current > 0.75 {
        return "Lower the volume to 75 percent or use push-to-talk to unmute."
      }
      guard output.setMuted(mute) else { return unavailable }
      return mute ? "Sound muted." : "Sound unmuted."
    case .set(let value):
      guard (0...100).contains(value) else { return "Choose a volume from zero to 100 percent." }
      requested = Float(value) / 100
    case .up: requested = min(1, current + 0.05)
    case .down: requested = max(0, current - 0.05)
    }
    let limit = origin == .roomAudio ? max(0.75, current) : 1
    let target = min(requested, limit)
    guard target == current || output.setVolume(target) else { return unavailable }
    let note = requested > limit ? " Use push-to-talk to go higher." : ""
    return "Volume \(Int((target * 100).rounded())) percent." + note
  }
}

extension MediaKey {
  @MainActor public func send(allowed: Bool, state: AudioState, kill: KillSwitch,
    post: (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) -> String {
    guard !state.isMuted, !kill.isEngaged else { return "Music controls are paused." }
    guard allowed else { return "Jarvis needs Accessibility in System Settings to send music keys." }
    // NX_SUBTYPE_AUX_CONTROL_BUTTONS packs the key and down/up flags into data1.
    let pair = [0xA00, 0xB00].compactMap { flags in
      NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(flags)),
        timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
        data1: rawValue << 16 | flags, data2: -1)?.cgEvent
    }
    guard pair.count == 2, !kill.isEngaged else { return "Couldn't send the music key." }
    for event in pair {
      event.setIntegerValueField(.eventSourceUserData, value: jarvisTag)
      post(event)
    }
    switch self {
    case .playPause: return "Sent play or pause."
    case .next: return "Sent next song."
    case .previous: return "Sent previous song."
    }
  }
}
