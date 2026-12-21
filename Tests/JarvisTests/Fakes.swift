import Foundation
import JarvisCore
import Synchronization

final class FakeInputPoster: InputPoster, @unchecked Sendable {
  var stack: [HeldInput] = [.key(1), .key(2), .button(.left)], released = [HeldInput]()
  var held: Set<HeldInput> { Set(stack) }
  func post(_ e: SyntheticEvent) {}
  func releaseAll() {
    released += stack.reversed()
    stack = []
  }
}
final class FakeAudioInput: AudioInput {
  var onFrames: ((UnsafeBufferPointer<Float>, Instant) -> Void)?
  func start() throws {}
  func stop() {}
}
final class FakeSpeech: SpeechRecognizing, SpeechSink {
  var onPartial: ((String) -> Void)?, onFinal: ((String) -> Void)?, onStarted: ((UInt32) -> Void)?,
    onFinished: ((UInt32) -> Void)?
  var isSpeaking = false
  func begin(preRoll: [Float], contextualStrings: [String]) throws {}
  func append(_ frames: UnsafeBufferPointer<Float>) {}
  func end() {}
  func cancel() {}
  func enqueue(_ chunk: String, turn: UInt32) {
    isSpeaking = true
    onStarted?(turn)
  }
  func stopNow() { isSpeaking = false }
}
let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent()
func fixture(_ name: String) throws -> Data {
  try Data(contentsOf: Bundle.module.resourceURL!.appending(path: "Fixtures/" + name))
}
actor FakeLauncher: ProcessLauncher {
  struct Call: Sendable {
    let executable: URL, args: [String], stdin: Data?, cwd: URL?
  }
  private(set) var calls = [Call]()
  private var results: [ProcessResult]
  init(_ results: [ProcessResult] = []) { self.results = results }
  var count = 0, terminated = [Int](), env = [String: String]()
  func run(executable: URL, args: [String], stdin: Data?, env: [String: String], timeout: Duration, cwd: URL? = nil)
    async throws -> ProcessResult
  {
    count += 1
    self.env = env
    calls.append(.init(executable: executable, args: args, stdin: stdin, cwd: cwd))
    if !results.isEmpty { return results.removeFirst() }
    if args == ["unknown"] { return .init(1, Data(), Data("No T3 Code project matches".utf8)) }
    if args == ["timeout"] {
      terminated.append(count)
      throw ErrorCode.timeout
    }
    try await Task.sleep(for: .milliseconds(40))
    return try .init(0, fixture("t3-thread-list.json"))
  }
}
final class FakeBrain: LanguageBrain, @unchecked Sendable {
  var available = true, errors = [ErrorCode](), resets = 0,
    snapshot = RouterDecisionSnapshot("reply", "local")
  var isAvailable: Bool { available }
  var summary: String?
  func summarizeTool(question: String, output: String) async throws -> String {
    guard let summary else { throw ErrorCode.unavailable }
    return summary
  }
  func resetSession() { resets += 1 }
  func decide(_ transcript: String, context: BrainContext) -> AsyncThrowingStream<
    RouterDecisionSnapshot, Error
  > {
    AsyncThrowingStream { c in
      if errors.isEmpty {
        c.yield(snapshot)
        c.finish()
      } else {
        c.finish(throwing: errors.removeFirst())
      }
    }
  }
}
actor FakeServer: LocalModelServer {
  var unloads = 0, probes = 0, unloaded = [String](), sized = [String](), loaded = [String]()
  /// Model and keep_alive of every chat request, in order.
  nonisolated let chats = Mutex([(model: String, keepAlive: String)]())
  func setLoaded(_ names: [String]) { loaded = names }
  func loadedModels() -> [LoadedModel] { loaded.compactMap {
      try? JSONDecoder().decode(LoadedModel.self, from: Data(#"{"name":"\#($0)","size":4294967296}"#.utf8))
    } }
  func modelSize(_ name: String) -> UInt64 {
    probes += 1
    sized.append(name)
    return 8 << 30
  }
  func unload(_ name: String) {
    unloads += 1
    unloaded.append(name)
  }
  nonisolated func chat(_ req: OllamaChatRequest) -> AsyncThrowingStream<String, Error> {
    chats.withLock { $0.append((req.model, req.keep_alive)) }
    return AsyncThrowingStream {
      $0.yield(req.format == "json" ? #"{"kind":"reply","spokenReply":"fallback"}"# : "fallback")
      $0.finish()
    }
  }
}
final class Stub: URLProtocol, @unchecked Sendable {
  static let last = Mutex(Data())
  static func body() throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: last.withLock { $0 }) as? [String: Any] ?? [:]
  }
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    guard let url = request.url, ["chat", "generate"].contains(url.lastPathComponent) else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }
    var data = request.httpBody ?? Data()
    if let stream = request.httpBodyStream {
      stream.open()
      defer { stream.close() }
      var bytes = [UInt8](repeating: 0, count: 1024)
      while stream.hasBytesAvailable {
        let n = stream.read(&bytes, maxLength: 1024)
        if n <= 0 { break }
        data.append(contentsOf: bytes.prefix(n))
      }
    }
    Self.last.withLock { $0 = data }
    client?.urlProtocol(
      self,
      didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
      cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(
      self,
      didLoad: Data(
        "{\"message\":{\"content\":\"one\"}}\n{\"message\":{\"content\":\"two\"},\"done\":true}\n"
          .utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
