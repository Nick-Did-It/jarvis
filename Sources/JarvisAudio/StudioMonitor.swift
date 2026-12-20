import AppKit
import CoreAudio
import JarvisCore

public final class StudioMonitor {
  private let system = AudioObjectID(kAudioObjectSystemObject)
  private var policy = StudioPolicy(), activity = InputActivity(), objects = Set<AudioObjectID>(),
    observer: NSObjectProtocol?, wakeObserver: NSObjectProtocol?, delayed: DispatchWorkItem?
  private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.update()
  }
  public var other = true, onChange: ((StudioCause?) -> Void)?
  public private(set) var cause: StudioCause?
  public init() {}
  deinit {
    let nc = NSWorkspace.shared.notificationCenter
    if let observer { nc.removeObserver(observer) }
    if let wakeObserver { nc.removeObserver(wakeObserver) }
    listen(system, kAudioHardwarePropertyProcessObjectList, add: false)
    for id in objects { listen(id, kAudioProcessPropertyIsRunningInput, add: false) }
  }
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
    let nc = NSWorkspace.shared.notificationCenter
    observer = nc.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.update() }
    wakeObserver = nc.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.update() }
    listen(system, kAudioHardwarePropertyProcessObjectList, add: true)
    update()
  }
  private func processObjects() -> [AudioObjectID]? {
    var a = address(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr else { return nil }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    if size > 0 && AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) != noErr {
      return nil
    }
    return Array(ids.prefix(Int(size) / 4))
  }
  private func read(_ id: AudioObjectID) -> InputReading {
    func failure(_ status: OSStatus) -> InputReading {
      status == kAudioHardwareBadObjectError ? .gone : .failed
    }
    var pid: Int32 = 0
    var active: UInt32 = 0
    var n: UInt32 = 4
    var key = address(kAudioProcessPropertyIsRunningInput)
    var status = AudioObjectGetPropertyData(id, &key, 0, nil, &n, &active)
    guard status == noErr else { return failure(status) }
    guard active != 0 else { return .idle }
    key = address(kAudioProcessPropertyPID)
    n = 4
    status = AudioObjectGetPropertyData(id, &key, 0, nil, &n, &pid)
    guard status == noErr else { return failure(status) }
    guard pid != getpid() else { return .idle }
    key = address(kAudioProcessPropertyBundleID)
    var bundle: Unmanaged<CFString>?
    n = UInt32(MemoryLayout.size(ofValue: bundle))
    guard AudioObjectGetPropertyData(id, &key, 0, nil, &n, &bundle) == noErr,
      let name = bundle?.takeRetainedValue()
    else { return .active(pid: pid, bundle: nil) }
    return .active(pid: pid, bundle: name as String)
  }
  private func schedule() {
    let job = DispatchWorkItem { [weak self] in self?.update() }
    delayed = job
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.51, execute: job)
  }
  public func update() {
    delayed?.cancel()
    // Keep the current state if the list is unavailable, and ask again shortly.
    guard let ids = processObjects() else { return schedule() }
    let set = Set(ids)
    for id in objects.symmetricDifference(set) {
      listen(id, kAudioProcessPropertyIsRunningInput, add: set.contains(id))
    }
    objects = set
    let inputs = activity.update(Dictionary(set.map { ($0, read($0)) }, uniquingKeysWith: { $1 }))
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
    let next = policy.update(front: front, inputs: inputs, own: getpid(), other: other, now: .now)
    if cause != next {
      cause = next
      onChange?(next)
    }
    if policy.waitingToClear || activity.needsRetry { schedule() }
  }
}
