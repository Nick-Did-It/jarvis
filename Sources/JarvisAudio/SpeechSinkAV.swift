import AVFoundation
import JarvisCore

public struct EnglishVoices: VoiceCatalog {
  public init() {}
  public func voices() -> [VoiceInfo] {
    AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en-") }.map {
      let tag = $0.quality.rawValue >= 2 ? " (Neural)" : ""
      return VoiceInfo($0.identifier, $0.name + tag, Int($0.quality.rawValue))
    }.sorted { $0.quality != $1.quality ? $0.quality > $1.quality : $0.name < $1.name }
  }
}
final class SpeechVoiceSelection {
  private let catalog: any VoiceCatalog, center: NotificationCenter
  private var fallbackID: String?, observer: NSObjectProtocol?

  init(_ catalog: any VoiceCatalog, center: NotificationCenter = .default) {
    self.catalog = catalog
    self.center = center
    observer = center.addObserver(
      forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.fallbackID = nil }
  }

  deinit {
    if let observer { center.removeObserver(observer) }
  }

  func voice<T>(_ id: String, using lookup: (String) -> T?) -> T? {
    if !id.isEmpty, let selected = lookup(id) { return selected }
    if let fallbackID, let cached = lookup(fallbackID) { return cached }
    fallbackID = catalog.voices().first?.id
    return fallbackID.flatMap(lookup)
  }
}

private final class SynthDelegate: NSObject, AVSpeechSynthesizerDelegate {
  var onDone: ((AVSpeechUtterance) -> Void)?
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance)
  {
    DispatchQueue.main.async { [weak self] in self?.onDone?(utterance) }
  }
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance)
  {
    DispatchQueue.main.async { [weak self] in self?.onDone?(utterance) }
  }
}
public final class SpeechSinkAV: SpeechSink {
  private let player: AVAudioPlayerNode, delegate = SynthDelegate()
  private let selection = SpeechVoiceSelection(EnglishVoices())
  private var synth = AVSpeechSynthesizer()
  private let resampleQueue = DispatchQueue(label: "jarvis.tts.resample", qos: .userInteractive)
  private var cachedConverter: AVAudioConverter?, cachedFormat: AVAudioFormat?
  private enum Source {
    case system(String)
    case audio(AVAudioPCMBuffer, String)
  }
  private var queue = [(Source, UInt32)](), bufferChunks = [(text: String, duration: Double)?](),
    generation = 0, utteranceSeq = 0, outstanding = 0,
    rendering = false, started = false, notified = false, producedAudio = false
  private var progress = Instant.now
  public var onFailure: ((UInt32) -> Void)?
  public var onChunkStarted: ((String, Double) -> Void)?
  public var speechRate = 1.0
  public var voiceID = "", onStarted: ((UInt32) -> Void)?, onFinished: ((UInt32) -> Void)?
  public var isSpeaking: Bool { rendering || outstanding > 0 || !queue.isEmpty }
  public init(_ player: AVAudioPlayerNode) {
    self.player = player
    synth.delegate = delegate
  }
  public func enqueue(_ chunk: String, turn: UInt32) {
    enqueue(.system(chunk), turn: turn)
  }
  func play(_ buffer: AVAudioPCMBuffer, turn: UInt32, text: String = "") {
    enqueue(.audio(buffer, text), turn: turn)
  }
  private func enqueue(_ chunk: Source, turn: UInt32) {
    let idle = !isSpeaking
    queue.append((chunk, turn))
    if idle {
      progress = .now
      monitor(generation, turn)
    }
    if !rendering { next() }
  }
  private func convertToPlayback(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    if cachedFormat != b.format || cachedConverter == nil {
      cachedFormat = b.format
      cachedConverter = AVAudioConverter(from: b.format, to: playback)
      cachedConverter?.primeMethod = .none
    }
    guard let converter = cachedConverter,
      let out = AVAudioPCMBuffer(
        pcmFormat: playback,
        frameCapacity: AVAudioFrameCount(
          ceil(Double(b.frameLength) * 44100 / b.format.sampleRate)) + 128)
    else { return nil }
    var used = false
    let result = converter.convert(to: out, error: nil) { _, state in
      if used {
        state.pointee = .noDataNow
        return nil
      }
      state.pointee = .haveData
      used = true
      return b
    }
    if result == .error {
      converter.reset()
      return nil
    }
    return out.frameLength > 0 ? out : nil
  }
  private func finishUtterance(gen id: Int, seq: Int, turn: UInt32) {
    resampleQueue.async { [weak self] in
      guard let self else { return }
      self.cachedConverter?.reset()
      DispatchQueue.main.async {
        guard id == self.generation, seq == self.utteranceSeq, self.rendering else { return }
        guard self.producedAudio else {
          self.fail(turn)
          return
        }
        self.delegate.onDone = nil
        self.rendering = false
        self.next()
        self.complete(turn)
      }
    }
  }
  private func next() {
    guard !queue.isEmpty else { return }
    let (source, turn) = queue.removeFirst()
    let text: String
    switch source {
    case .audio(let buffer, let label):
      guard player.engine?.isRunning == true else {
        fail(turn)
        return
      }
      let dur = Double(buffer.frameLength) / buffer.format.sampleRate
      schedule(buffer, turn: turn, chunk: label.isEmpty ? nil : (label, dur))
      next()
      return
    case .system(let chunk): text = chunk
    }
    let id = generation
    utteranceSeq += 1
    let seq = utteranceSeq
    producedAudio = false
    let u = AVSpeechUtterance(string: text)
    u.voice = selection.voice(voiceID) { AVSpeechSynthesisVoice(identifier: $0) }
    u.rate = 0.52 * Float(speechRate)
    u.pitchMultiplier = 1
    u.preUtteranceDelay = 0
    u.postUtteranceDelay = 0
    rendering = true
    // macOS 27.3 signals end-of-utterance on `write(_:)` via didFinish rather than a 0-frame buffer.
    delegate.onDone = { [weak self] completed in
      guard completed === u else { return }
      self?.finishUtterance(gen: id, seq: seq, turn: turn)
    }
    synth.write(u) { [weak self] raw in
      guard let self, let b = raw as? AVAudioPCMBuffer else { return }
      if b.frameLength == 0 {
        self.finishUtterance(gen: id, seq: seq, turn: turn)
        return
      }
      // A one-frame sentinel is not playable speech.
      guard b.frameLength > 1 else { return }
      self.resampleQueue.async {
        guard let out = self.convertToPlayback(b) else { return }
        DispatchQueue.main.async {
          guard id == self.generation, seq == self.utteranceSeq, self.rendering,
            self.player.engine?.isRunning == true
          else { return }
          let firstForUtterance = !self.producedAudio
          self.producedAudio = true
          let estDur = max(0.5, Double(text.count) / (15.5 * max(0.85, self.speechRate)))
          self.schedule(
            out, turn: turn, chunk: firstForUtterance ? (text, estDur) : nil)
        }
      }
    }
  }
  private func schedule(
    _ out: AVAudioPCMBuffer, turn: UInt32, chunk: (text: String, duration: Double)? = nil
  ) {
    let id = generation
    // A whole cloud sentence may play for longer than the eight-second stall timeout.
    let duration = Double(out.frameLength) / out.format.sampleRate
    self.progress = max(self.progress, Instant.now).advanced(by: .seconds(duration))
    let startsNow = self.bufferChunks.isEmpty
    self.bufferChunks.append(chunk)
    if startsNow, let chunk {
      self.onChunkStarted?(chunk.text, chunk.duration)
    }
    self.outstanding += 1
    self.player.scheduleBuffer(out, completionCallbackType: .dataPlayedBack) { _ in
      DispatchQueue.main.async {
        guard self.generation == id else { return }
        self.notifyStarted(turn)
        if !self.bufferChunks.isEmpty { self.bufferChunks.removeFirst() }
        if let next = self.bufferChunks.first ?? nil {
          self.onChunkStarted?(next.text, next.duration)
        }
        self.outstanding -= 1
        self.complete(turn)
      }
    }
    if !self.player.isPlaying { self.player.play() }
    if !self.started {
      self.started = true
      self.checkPlayback(id, turn)
    }
  }
  private func monitor(_ id: Int, _ turn: UInt32) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      guard let self, self.generation == id, self.isSpeaking else { return }
      if self.player.engine?.isRunning != true || self.progress.duration(to: .now) >= .seconds(8) {
        self.fail(turn)
      } else {
        self.monitor(id, turn)
      }
    }
  }
  private func fail(_ turn: UInt32) {
    stopNow()
    onFailure?(turn)
    onFinished?(turn)
  }
  private func notifyStarted(_ turn: UInt32) {
    guard !notified else { return }
    notified = true
    onStarted?(turn)
  }
  private func checkPlayback(_ id: Int, _ turn: UInt32) {
    guard id == generation, started, !notified else { return }
    if let time = player.lastRenderTime, let played = player.playerTime(forNodeTime: time),
      played.sampleTime > 0
    {
      notifyStarted(turn)
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) { [weak self] in
        self?.checkPlayback(id, turn)
      }
    }
  }
  private func complete(_ turn: UInt32) {
    if !isSpeaking {
      generation += 1
      started = false
      notified = false
      bufferChunks.removeAll()
      player.stop()
      onFinished?(turn)
    }
  }
  public func stopNow() {
    generation += 1
    utteranceSeq += 1
    delegate.onDone = nil
    player.stop()
    // A cancelled write can consume the next utterance when the synth is reused immediately.
    synth.delegate = nil
    synth.stopSpeaking(at: .immediate)
    synth = AVSpeechSynthesizer()
    synth.delegate = delegate
    queue.removeAll()
    bufferChunks.removeAll()
    started = false
    notified = false
    rendering = false
    outstanding = 0
    resampleQueue.async { [weak self] in self?.cachedConverter?.reset() }
  }
}
