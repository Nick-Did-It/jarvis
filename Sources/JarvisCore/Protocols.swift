import Foundation

public protocol AudioInput: AnyObject {  // JarvisAudio.AudioPipeline; tests use FakeAudioInput
  var onFrames: ((UnsafeBufferPointer<Float>, ContinuousClock.Instant) -> Void)? { get set }
  func start() throws
  func stop()
}
public protocol SpeechRecognizing: AnyObject {  // JarvisAudio.SpeechRecognizerLoop
  func begin(preRoll: [Float], contextualStrings: [String]) throws
  func append(_ frames: UnsafeBufferPointer<Float>)
  func end()  // finish; final result via callback
  func cancel()
  var onPartial: ((String) -> Void)? { get set }
  var onFinal: ((String) -> Void)? { get set }
}
public protocol KeywordSpotter: Sendable {  // seam for a CoreML wake model later
  func match(_ partial: String) -> WakeMatch?
}
public struct WakeMatch: Equatable, Sendable { public let remainder: String? }

public protocol SpeechSink: AnyObject {  // JarvisAudio.SpeechSinkAV now, Kokoro later
  func enqueue(_ chunk: String, turn: UInt32)
  func stopNow()  // must return in < 5 ms
  var isSpeaking: Bool { get }
  var onStarted: ((UInt32) -> Void)? { get set }  // first audio buffer actually played
  var onFinished: ((UInt32) -> Void)? { get set }
}
public protocol VoiceCatalog { func voices() -> [VoiceInfo] }  // id, name, quality

public protocol LanguageBrain: Sendable {  // FoundationModelBrain, FakeBrain in tests
  var isAvailable: Bool { get async }
  func decide(_ transcript: String, context: BrainContext)
    -> AsyncThrowingStream<RouterDecisionSnapshot, Error>
  func summarizeTool(question: String, output: String) async throws -> String
  func resetSession()
}
// RouterDecisionSnapshot: plain struct copied from RouterDecision.PartiallyGenerated
// (all fields optional), so fakes never import FoundationModels.

public protocol LocalModelServer: Sendable {  // OllamaClient
  func loadedModels() async throws -> [LoadedModel]  // GET /api/ps
  func modelSize(_ name: String) async throws -> UInt64  // POST /api/show or /api/tags
  func chat(_ req: OllamaChatRequest) -> AsyncThrowingStream<String, Error>  // POST /api/chat, NDJSON
  func unload(_ name: String) async throws  // POST /api/generate {"model":…,"keep_alive":0}
}
public struct OllamaChatRequest: Encodable, Sendable {
  public static let warmKeepAlive = "2m", sessionKeepAlive = "30s"
  public init(_ messages: [Msg], session: Bool = false, model: String = OllamaModels.defaultTag) {
    self.messages = messages
    self.model = model
    keep_alive = session ? Self.sessionKeepAlive : Self.warmKeepAlive
  }
  public var model: String
  public var messages: [Msg]  // Msg.images: [String] base64 JPEG, vision only
  public var format: String?
  public var stream = true
  public var think = false
  public var keep_alive: String  // "2m" one-shot (BrainRouter unloads early), "30s" inside a computer-use session
  public var options = ["num_ctx": 4096, "temperature": 0.2]
}

public protocol ProcessLauncher: Sendable {  // real: Foundation.Process; tests: FakeLauncher
  func run(
    executable: URL, args: [String], stdin: Data?, env: [String: String],
    timeout: Duration, cwd: URL?
  ) async throws -> ProcessResult  // exit code, stdout, stderr (RAM)
}

extension ProcessLauncher {
  public func run(executable: URL, args: [String], stdin: Data?, env: [String: String],
    timeout: Duration) async throws -> ProcessResult {
    try await run(executable: executable, args: args, stdin: stdin, env: env, timeout: timeout, cwd: nil)
  }
}

public protocol InputPoster: AnyObject {  // CGEventActuator; FakeInputPoster in tests
  func post(_ e: SyntheticEvent)
  var held: Set<HeldInput> { get }  // keys and buttons currently down
  func releaseAll()  // keyUp/mouseUp for everything in `held`, reverse order
}
