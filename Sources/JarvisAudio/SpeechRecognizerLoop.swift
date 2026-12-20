import JarvisCore
import Speech

public final class SpeechRecognizerLoop: SpeechRecognizing {
  private var recognizer: SFSpeechRecognizer?
  public private(set) var localeID = SpeechLocale.defaultID
  private var task: SFSpeechRecognitionTask?, request: SFSpeechAudioBufferRecognitionRequest?,
    generation = 0
  public var onPartial: ((String) -> Void)?, onFinal: ((String) -> Void)?, onFailure: (() -> Void)?
  /// Off while waiting for the wake word, so earlier room talk is dropped.
  public var joinsSegments = false
  private var joiner = SegmentJoiner()
  /// Timed words of the segment that just closed. Empty while one is still open.
  public private(set) var closedWords = [HeardWord]()
  public var available: Bool { recognizer?.supportsOnDeviceRecognition == true }
  public init(localeID: String = SpeechLocale.defaultID) {
    setLocale(localeID)
  }
  public func setLocale(_ id: String) {
    let clean = SpeechLocale.sanitize(id)
    guard recognizer == nil || localeID != clean else { return }
    cancel()
    localeID = clean
    recognizer = SFSpeechRecognizer(locale: Locale(identifier: clean))
  }
  public static func isOnDeviceAvailable(_ id: String) -> Bool {
    let clean = SpeechLocale.sanitize(id)
    return SFSpeechRecognizer(locale: Locale(identifier: clean))?.supportsOnDeviceRecognition == true
  }
  public static func onDeviceEnglishLocales() -> [SpeechLocaleOption] {
    let english = SFSpeechRecognizer.supportedLocales()
      .filter { $0.language.languageCode?.identifier == "en" }
      .map(\.identifier)
    return SpeechLocale.options(from: english) { id in
      SFSpeechRecognizer(locale: Locale(identifier: id))?.supportsOnDeviceRecognition == true
    }
  }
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
          // Only a closed segment carries metadata and word times.
          let closes = result.isFinal || result.speechRecognitionMetadata != nil
          let spoken = result.bestTranscription
          let words = !closes ? [] : spoken.segments.map {
            HeardWord($0.substring, $0.timestamp, $0.timestamp + $0.duration)
          }
          self.closedWords = words
          let text = self.joiner.add(
            spoken.formattedString, words: words, closes: closes, joins: self.joinsSegments)
          if result.isFinal {
            self.cancel()
            self.closedWords = words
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
    joiner = SegmentJoiner()
    closedWords = []
    task?.cancel()
    task = nil
    request = nil
  }
}
