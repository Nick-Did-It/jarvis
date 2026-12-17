import AVFoundation
import JarvisCore

// All enqueue, playback and stop operations run on the main thread. Only the
// first three slots may render. Completed slots wait for their predecessors.
public final class HybridSpeechSink: SpeechSink {
  public typealias Synthesize = @MainActor (String, String) async throws -> (Data, Double)
  private let system: SpeechSink
  private let play: (AVAudioPCMBuffer, UInt32, String) -> Void
  private let synthesize: Synthesize
  private let resampleQueue = DispatchQueue(label: "jarvis.gemini.resample", qos: .userInitiated)
  private final class Slot {
    let text: String, turn: UInt32, voice: String?
    var task: Task<Void, Never>?
    var buffer: AVAudioPCMBuffer?
    var ready: Bool
    init(_ text: String, _ turn: UInt32, _ voice: String?) {
      self.text = text
      self.turn = turn
      self.voice = voice
      ready = voice == nil
    }
  }
  private var queue = [Slot]()
  private var started = false
  public var voiceEngine = VoiceEngine.system
  public var geminiVoice = "Charon"
  public var onStarted: ((UInt32) -> Void)?, onFinished: ((UInt32) -> Void)?
  public var onChunkStarted: ((String, Double) -> Void)?
  public var isSpeaking: Bool { !queue.isEmpty || system.isSpeaking }

  public convenience init(_ system: SpeechSinkAV, synthesize: @escaping Synthesize) {
    self.init(
      system: system,
      play: { buffer, turn, text in system.play(buffer, turn: turn, text: text) },
      synthesize: synthesize)
    system.onChunkStarted = { [weak self] text, duration in
      self?.onChunkStarted?(text, duration)
    }
  }

  convenience init(
    system: SpeechSink, play: @escaping (AVAudioPCMBuffer, UInt32) -> Void,
    synthesize: @escaping Synthesize
  ) {
    self.init(
      system: system, play: { buffer, turn, _ in play(buffer, turn) }, synthesize: synthesize)
  }

  private init(
    system: SpeechSink, play: @escaping (AVAudioPCMBuffer, UInt32, String) -> Void,
    synthesize: @escaping Synthesize
  ) {
    self.system = system
    self.play = play
    self.synthesize = synthesize
    system.onStarted = { [weak self] turn in
      guard let self, !started else { return }
      started = true
      onStarted?(turn)
    }
    system.onFinished = { [weak self] turn in
      guard let self, !isSpeaking else { return }
      started = false
      onFinished?(turn)
    }
  }

  public func enqueue(_ chunk: String, turn: UInt32) {
    enqueue(chunk, turn: turn, localOnly: false)
  }

  public func enqueue(_ chunk: String, turn: UInt32, localOnly: Bool) {
    queue.append(Slot(chunk, turn, voiceEngine == .gemini && !localOnly ? geminiVoice : nil))
    next()
  }

  private func next() {
    while let slot = queue.first, slot.ready {
      queue.removeFirst()
      if let buffer = slot.buffer {
        play(buffer, slot.turn, slot.text)
      } else {
        system.enqueue(slot.text, turn: slot.turn)
      }
    }
    for slot in queue.prefix(3) where !slot.ready && slot.task == nil {
      guard let voice = slot.voice else { continue }
      slot.task = Task { @MainActor [weak self, synthesize, resampleQueue] in
        let buffer: AVAudioPCMBuffer?
        do {
          try Task.checkCancellation()
          let (data, rate) = try await synthesize(slot.text, voice)
          try Task.checkCancellation()
          buffer = await withCheckedContinuation { continuation in
            resampleQueue.async {
              continuation.resume(returning: Self.convert(data, rate: rate))
            }
          }
        } catch { buffer = nil }
        guard let self, !Task.isCancelled else { return }
        slot.buffer = buffer
        slot.ready = true
        slot.task = nil
        next()
      }
    }
  }

  public func stopNow() {
    for slot in queue { slot.task?.cancel() }
    queue.removeAll()
    started = false
    if system.isSpeaking { system.stopNow() }
  }

  static func convert(_ data: Data, rate: Double) -> AVAudioPCMBuffer? {
    guard (8000...96000).contains(rate), data.count.isMultiple(of: 2),
      (2...16_000_000).contains(data.count),
      let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: rate,
        channels: 1, interleaved: false),
      let input = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: AVAudioFrameCount(data.count / 2)),
      let samples = input.int16ChannelData?[0],
      let converter = AVAudioConverter(from: format, to: playback),
      let output = AVAudioPCMBuffer(
        pcmFormat: playback,
        frameCapacity: AVAudioFrameCount(
          ceil(Double(input.frameCapacity) * playback.sampleRate / rate)) + 128)
    else { return nil }
    input.frameLength = input.frameCapacity
    data.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples, count: data.count))
    var used = false
    let result = converter.convert(to: output, error: nil) { _, status in
      if used {
        status.pointee = .endOfStream
        return nil
      }
      used = true
      status.pointee = .haveData
      return input
    }
    return result != .error && output.frameLength > 0 ? output : nil
  }
}
