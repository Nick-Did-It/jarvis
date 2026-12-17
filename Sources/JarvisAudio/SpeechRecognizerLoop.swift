import JarvisCore
import Speech

public final class SpeechRecognizerLoop: SpeechRecognizing {
  private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
  private var task: SFSpeechRecognitionTask?, request: SFSpeechAudioBufferRecognitionRequest?,
    generation = 0
  public var onPartial: ((String) -> Void)?, onFinal: ((String) -> Void)?, onFailure: (() -> Void)?
  public var available: Bool { recognizer?.supportsOnDeviceRecognition == true }
  public init() {}
  public func begin(preRoll: [Float], contextualStrings: [String]) throws {
    cancel()
    guard let recognizer, available else { throw ErrorCode.asrOnDeviceUnavailable }
    let id = generation
    let r = SFSpeechAudioBufferRecognitionRequest()
    r.requiresOnDeviceRecognition = true
    r.shouldReportPartialResults = true
    r.addsPunctuation = false
    r.taskHint = .dictation
    r.contextualStrings = contextualStrings
    request = r
    task = recognizer.recognitionTask(with: r) { [weak self] result, error in
      DispatchQueue.main.async {
        guard let self, self.generation == id else { return }
        if let result {
          let text = result.bestTranscription.formattedString
          if result.isFinal {
            self.cancel()
            self.onFinal?(text)
            return
          }
          self.onPartial?(text)
        }
        if error != nil, self.generation == id {
          self.cancel()
          self.onFailure?()
        }
      }
    }
    if !preRoll.isEmpty { preRoll.withUnsafeBufferPointer(append) }
  }
  public func append(_ frames: UnsafeBufferPointer<Float>) {
    guard let request, let src = frames.baseAddress,
      let buffer = AVAudioPCMBuffer(
        pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frames.count))
    else { return }
    buffer.frameLength = buffer.frameCapacity
    buffer.floatChannelData?[0].update(from: src, count: frames.count)
    request.append(buffer)
  }
  public func end() {
    request?.endAudio()
    request = nil
  }
  public func cancel() {
    generation += 1
    task?.cancel()
    task = nil
    request = nil
  }
}
