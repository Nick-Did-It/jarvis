import AppKit
import CoreAudio
import JarvisCore

public final class StudioMonitor {
  private let system = AudioObjectID(kAudioObjectSystemObject)
  private var policy = StudioPolicy(), objects = Set<AudioObjectID>(), observer: NSObjectProtocol?,
    delayed: DispatchWorkItem?
  private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.update()
  }
  public var other = true, onChange: ((StudioCause?) -> Void)?
  public private(set) var cause: StudioCause?
  public init() {}
  private func address(_ key: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    .init(
      mSelector: key, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
  }
  private func listen(_ id: AudioObjectID, _ key: AudioObjectPropertySelector, add: Bool) {
    var a = address(key)
    if add {
      AudioObjectAddPropertyListenerBlock(id, &a, .main, listener)
    } else {
      AudioObjectRemovePropertyListenerBlock(id, &a, .main, listener)
    }
  }
  public func start() {
    observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.update() }
    listen(system, kAudioHardwarePropertyProcessObjectList, add: true)
    update()
  }
  public func update() {
    var a = address(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr else { return }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    if size > 0 && AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) != noErr { return }
    let set = Set(ids)
    for id in objects.symmetricDifference(set) {
      listen(id, kAudioProcessPropertyIsRunningInput, add: set.contains(id))
    }
    objects = set
    var inputs = [Int32: String]()
    for id in ids {
      var pid: Int32 = 0
      var active: UInt32 = 0
      var n: UInt32 = 4
      var key = address(kAudioProcessPropertyIsRunningInput)
      guard AudioObjectGetPropertyData(id, &key, 0, nil, &n, &active) == noErr, active != 0 else {
        continue
      }
      key = address(kAudioProcessPropertyPID)
      guard AudioObjectGetPropertyData(id, &key, 0, nil, &n, &pid) == noErr, pid != getpid() else {
        continue
      }
      key = address(kAudioProcessPropertyBundleID)
      var bundle: Unmanaged<CFString>?
      n = UInt32(MemoryLayout.size(ofValue: bundle))
      if AudioObjectGetPropertyData(id, &key, 0, nil, &n, &bundle) == noErr,
        let name = bundle?.takeRetainedValue()
      {
        inputs[pid] = name as String
      } else {
        inputs[pid] = "unknown"
      }
    }
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
    let next = policy.update(front: front, inputs: inputs, own: getpid(), other: other, now: .now)
    if cause != next {
      cause = next
      onChange?(next)
    }
    delayed?.cancel()
    if policy.waitingToClear {
      let job = DispatchWorkItem { [weak self] in self?.update() }
      delayed = job
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.51, execute: job)
    }
  }
}
