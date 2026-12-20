import AVFoundation
import AudioToolbox
import CoreAudio
import JarvisCore
import Synchronization

public struct MicDevice: Identifiable, Hashable, Sendable {
  public let id: String, name: String, deviceID: AudioDeviceID, channels: Int
  public init(_ id: String, _ name: String, _ deviceID: AudioDeviceID, channels: Int = 1) {
    self.channels = channels
    self.id = id
    self.name = name
    self.deviceID = deviceID
  }
}
public enum MicCatalog {
  public static func devices() -> [MicDevice] {
    let sys = AudioObjectID(kAudioObjectSystemObject)
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var sz: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &sz) == noErr, sz > 0 else {
      return []
    }
    var ids = [AudioDeviceID](repeating: 0, count: Int(sz) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &sz, &ids) == noErr else { return [] }
    var result = [MicDevice]()
    for d in ids {
      var inAddr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput,
        mElement: kAudioObjectPropertyElementMain)
      var bsz: UInt32 = 0
      guard AudioObjectGetPropertyDataSize(d, &inAddr, 0, nil, &bsz) == noErr, bsz > 0 else {
        continue
      }
      let raw = UnsafeMutableRawPointer.allocate(
        byteCount: Int(bsz), alignment: MemoryLayout<AudioBufferList>.alignment)
      defer { raw.deallocate() }
      guard AudioObjectGetPropertyData(d, &inAddr, 0, nil, &bsz, raw) == noErr else { continue }
      let abl = UnsafeMutableAudioBufferListPointer(
        raw.assumingMemoryBound(to: AudioBufferList.self))
      let channels = abl.reduce(0) { $0 + Int($1.mNumberChannels) }
      guard channels > 0 else { continue }
      var nRef: Unmanaged<CFString>?
      var nsz = UInt32(MemoryLayout.size(ofValue: nRef))
      var na = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var uRef: Unmanaged<CFString>?
      var usz = UInt32(MemoryLayout.size(ofValue: uRef))
      var ua = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      guard AudioObjectGetPropertyData(d, &na, 0, nil, &nsz, &nRef) == noErr,
        AudioObjectGetPropertyData(d, &ua, 0, nil, &usz, &uRef) == noErr,
        let name = nRef?.takeRetainedValue() as String?,
        let uid = uRef?.takeRetainedValue() as String?
      else { continue }
      result.append(MicDevice(uid, name, d, channels: channels))
    }
    return result.sorted { $0.name < $1.name }
  }
  public static func defaultInputName() -> String {
    var def = AudioDeviceID(0)
    var sz = UInt32(MemoryLayout<AudioDeviceID>.size)
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    guard
      AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz, &def)
        == noErr
    else { return "System Default" }
    return devices().first(where: { $0.deviceID == def })?.name ?? "System Default"
  }
}

enum ChannelMix {
  /// Channel 0 sums the first two, so a mic on either input of a small interface works. Any
  /// other number picks that channel alone and falls back to the sum if the mic lacks it.
  static func write(
    _ source: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, channel: Int,
    frames: Int, to out: UnsafeMutablePointer<Float>
  ) {
    if (1...channels).contains(channel) {
      out.update(from: source[channel - 1], count: frames)
    } else if channels == 1 {
      out.update(from: source[0], count: frames)
    } else {
      let a = source[0], b = source[1]
      for i in 0..<frames { out[i] = max(-1, min(1, a[i] + b[i])) }
    }
  }
}

let inputFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
let playback = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!

// One producer on the tap, one consumer on the main queue. Never overwrite unread frames.
private final class FIFO {
  let read = Atomic(0), written = Atomic(0)
  let samples = UnsafeMutablePointer<Float>.allocate(capacity: 320 * 100)
  let times = UnsafeMutablePointer<Instant>.allocate(capacity: 100)
  let ready = DispatchSource.makeUserDataAddSource(queue: .main)
  var offset = 0
  init() {
    samples.initialize(repeating: 0, count: 32000)
    times.initialize(repeating: .now, count: 100)
  }
  deinit {
    samples.deinitialize(count: 32000)
    samples.deallocate()
    times.deinitialize(count: 100)
    times.deallocate()
  }
  func push(_ buffer: AVAudioPCMBuffer) {
    guard let input = buffer.floatChannelData?[0] else { return }
    var w = written.load(ordering: .relaxed)
    for i in 0..<Int(buffer.frameLength) {
      if w - read.load(ordering: .acquiring) >= 100 { return }
      let slot = w % 100
      samples[slot * 320 + offset] = input[i]
      offset += 1
      if offset == 320 {
        offset = 0
        times[slot] = .now
        w += 1
        written.store(w, ordering: .releasing)
        ready.add(data: 1)
      }
    }
  }
  func drain(_ body: (UnsafeBufferPointer<Float>, Instant) -> Void) {
    var r = read.load(ordering: .relaxed)
    while r < written.load(ordering: .acquiring) {
      let slot = r % 100
      body(.init(start: samples + slot * 320, count: 320), times[slot])
      r += 1
      read.store(r, ordering: .releasing)
    }
  }
}
public final class AudioPipeline: AudioInput {
  public let engine = AVAudioEngine(), player = AVAudioPlayerNode()
  private let tones = AVAudioPlayerNode(), speed = AVAudioUnitTimePitch()
  public var speechRate = 1.0 { didSet { speed.rate = Float(speechRate) } }
  public var bargeInEnabled = true
  public var onBargeIn: (() -> Void)?
  private var bargeRing = RingBuffer<Float>(capacity: 6400, repeating: 0)
  private var detector = BargeInDetector()
  private var fifo: FIFO?, ring = RingBuffer<Float>(capacity: 32000, repeating: 0)
  public var voiceProcessing = true, micUID = "", micChannel = 0
  public var onFrames: ((UnsafeBufferPointer<Float>, Instant) -> Void)?,
    onEvent: ((AudioEvent, Instant) -> Void)?, onLevel: ((Float) -> Void)?
  public var onConfigChange: (() -> Void)?, onDevicesChanged: (() -> Void)?
  public private(set) var activeMicName = "", activeChannels = 1
  public private(set) var selectedMicMissing = false
  public var hang = 600, capturing = false
  public private(set) var usingVoiceProcessing = false
  private var vad = EnergyVAD(), echo = EchoGate(), explicitDevice = false
  private var configObserver: NSObjectProtocol?, hardwareListener: AudioObjectPropertyListenerBlock?
  public func speechBegan() {
    guard !usingVoiceProcessing, !echo.playing else { return }
    echo.begin()
    clear()
  }
  public func speechEnded() {
    echo.end(at: .now)
  }
  public func openEchoGate() {
    echo.open()
  }
  public init() {
    engine.attach(player)
    engine.attach(speed)
    engine.attach(tones)
    speed.pitch = 0
    connectOutput()
  }
  deinit {
    if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    if let listener = hardwareListener {
      let sys = AudioObjectID(kAudioObjectSystemObject)
      for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
        var addr = AudioObjectPropertyAddress(
          mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
          mElement: kAudioObjectPropertyElementMain)
        AudioObjectRemovePropertyListenerBlock(sys, &addr, .main, listener)
      }
    }
  }
  public func startMonitoring() {
    guard configObserver == nil else { return }
    configObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
    ) { [weak self] _ in self?.onConfigChange?() }
    let listener: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
      guard let self else { return }
      var devicesChanged = false
      var defaultChanged = false
      for i in 0..<Int(count) {
        switch addresses[i].mSelector {
        case kAudioHardwarePropertyDevices: devicesChanged = true
        case kAudioHardwarePropertyDefaultInputDevice: defaultChanged = true
        default: break
        }
      }
      if defaultChanged && self.micUID.isEmpty { self.onConfigChange?() }
      if devicesChanged {
        self.onDevicesChanged?()
        if !self.micUID.isEmpty, self.engine.isRunning,
          !MicCatalog.devices().contains(where: { $0.id == self.micUID })
        {
          self.onConfigChange?()
        }
      }
    }
    hardwareListener = listener
    let sys = AudioObjectID(kAudioObjectSystemObject)
    for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
      var addr = AudioObjectPropertyAddress(
        mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      AudioObjectAddPropertyListenerBlock(sys, &addr, .main, listener)
    }
  }
  private func connectOutput() {
    engine.connect(player, to: speed, format: playback)
    engine.connect(speed, to: engine.mainMixerNode, format: playback)
    engine.connect(tones, to: engine.mainMixerNode, format: playback)
  }
  public func start() throws {
    selectedMicMissing = false
    if fifo != nil {
      if engine.isRunning { return }
      stop()
    }
    var selectedName: String?
    let node = engine.inputNode
    if node.isVoiceProcessingEnabled { try node.setVoiceProcessingEnabled(false) }
    // Leave the system route untouched unless switching back from an explicit picker choice.
    if !micUID.isEmpty || explicitDevice {
      guard let au = node.audioUnit else { throw ErrorCode.audio }
      var devID = AudioDeviceID(0)
      if micUID.isEmpty {
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
          mSelector: kAudioHardwarePropertyDefaultInputDevice,
          mScope: kAudioObjectPropertyScopeGlobal,
          mElement: kAudioObjectPropertyElementMain)
        guard
          AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
            &size, &devID) == noErr
        else { throw ErrorCode.audio }
      } else if let dev = MicCatalog.devices().first(where: { $0.id == micUID }) {
        selectedName = dev.name
        devID = dev.deviceID
      } else {
        selectedMicMissing = true
        throw ErrorCode.audio
      }
      guard
        AudioUnitSetProperty(
          au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &devID,
          UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr
      else { throw ErrorCode.audio }
      explicitDevice = !micUID.isEmpty
    }
    activeMicName = selectedName ?? MicCatalog.defaultInputName()
    // Apple VoiceProcessingIO on multi-channel USB audio interfaces (e.g. Scarlett 2i2) only reads
    // channel 1 and drops channel 2. Bypass VoiceProcessing when the selected input has 2+ channels
    // so stereo/dual-preamp studio mics work at full gain out of the box.
    let rawFormat = node.outputFormat(forBus: 0)
    activeChannels = max(1, Int(rawFormat.channelCount))
    let useVP = voiceProcessing && rawFormat.channelCount == 1
    try node.setVoiceProcessingEnabled(useVP)
    usingVoiceProcessing = node.isVoiceProcessingEnabled
    if usingVoiceProcessing {
      node.voiceProcessingOtherAudioDuckingConfiguration = .init(
        enableAdvancedDucking: false, duckingLevel: .min)
    }
    let format = node.outputFormat(forBus: 0)
    guard format.channelCount > 0, format.sampleRate > 0,
      let monoInFormat = AVAudioFormat(
        standardFormatWithSampleRate: format.sampleRate, channels: 1),
      let converter = AVAudioConverter(from: monoInFormat, to: inputFormat),
      let monoIn = AVAudioPCMBuffer(pcmFormat: monoInFormat, frameCapacity: 16384),
      let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 8192)
    else { throw ErrorCode.audio }
    let q = FIFO()
    q.ready.setEventHandler { [weak self, weak q] in
      guard let self, let q, self.fifo === q else { return }
      q.drain { frames, time in
        guard self.fifo === q else { return }
        if let onLevel = self.onLevel, !frames.isEmpty {
          var peak: Float = 0
          for s in frames {
            let a = abs(s)
            if a > peak { peak = a }
          }
          onLevel(peak)
        }
        // Gate before pre-roll and VAD so playback cannot seed the next utterance.
        guard self.echo.accepts(time) else {
          if self.echo.playing && !self.usingVoiceProcessing && self.bargeInEnabled {
            self.bargeRing.append(contentsOf: frames)
            if self.detector.feed(frames) {
              self.echo.reset()
              self.bargeRing.last(6400).withUnsafeBufferPointer { self.ring.append(contentsOf: $0) }
              self.onBargeIn?()
            }
          }
          return
        }
        self.ring.append(contentsOf: frames)
        let event = self.vad.feed(frames, hang: self.hang, capturing: self.capturing)
        self.onFrames?(frames, time)
        if let event { self.onEvent?(event, time) }
      }
    }
    q.ready.resume()
    fifo = q
    let channel = micChannel
    node.installTap(onBus: 0, bufferSize: 1024, format: format) { input, _ in
      // VoiceProcessingIO on multi-channel studio interfaces exposes 10+ channels where
      // AVAudioConverter(N-ch -> 1-ch) outputs silence without a channel map. Pick or sum
      // channels first without halving single-mic gain, then resample.
      let n = Int(min(input.frameLength, monoIn.frameCapacity))
      let chCount = Int(input.format.channelCount)
      guard n > 0, chCount > 0, let src = input.floatChannelData,
        let dst = monoIn.floatChannelData?[0]
      else { return }
      monoIn.frameLength = AVAudioFrameCount(n)
      ChannelMix.write(src, channels: chCount, channel: channel, frames: n, to: dst)
      var supplied = false
      buffer.frameLength = buffer.frameCapacity
      let status = converter.convert(to: buffer, error: nil) { _, state in
        if supplied {
          state.pointee = .noDataNow
          return nil
        }
        supplied = true
        state.pointee = .haveData
        return monoIn
      }
      if status != .error { q.push(buffer) }
    }
    do { try engine.start() } catch {
      stop()
      throw error
    }
  }
  public func preRoll(_ ms: Int) -> [Float] { ring.last(ms * 16) }
  public func clear() {
    detector = BargeInDetector()
    bargeRing = RingBuffer(capacity: 6400, repeating: 0)
    ring = RingBuffer(capacity: 32000, repeating: 0)
    vad = EnergyVAD()
  }
  public func stop() {
    if let fifo {
      fifo.ready.cancel()
      engine.inputNode.removeTap(onBus: 0)
      self.fifo = nil
    }
    player.stop()
    tones.stop()
    engine.stop()
    usingVoiceProcessing = false
    echo = EchoGate()
    engine.reset()
    connectOutput()
    clear()
  }
  public func play(_ sound: Earcon) {
    guard engine.isRunning, let b = AVAudioPCMBuffer(pcmFormat: playback, frameCapacity: 2205),
      let p = b.floatChannelData?[0]
    else { return }
    b.frameLength = 2205
    let frequency: Double =
      sound == .listen ? 880 : sound == .done ? 660 : sound == .cancel ? 440 : 220
    for i in 0..<2205 {
      p[i] = Float(
        0.035 * sin(Double(i) * frequency * 2 * Double.pi / 44100)
          * sin(Double(i) * Double.pi / 2205))
    }
    tones.scheduleBuffer(b)
    tones.play()
  }
}
