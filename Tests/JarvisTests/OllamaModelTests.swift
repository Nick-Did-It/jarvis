import Foundation
import JarvisCore
import Synchronization
import Testing

@testable import JarvisBrain

struct OllamaModelConfigTests {
  @Test func defaultAndOldConfig() throws {
    #expect(Config().ollamaModel == "qwen3.5:4b")
    let old = try JSONDecoder().decode(Config.self, from: Data(#"{"voiceID":"custom"}"#.utf8))
    #expect(old.ollamaModel == "qwen3.5:4b" && old.voiceID == "custom")
    let saved = try JSONDecoder().decode(
      Config.self, from: Data(#"{"ollamaModel":"gemma4:e4b"}"#.utf8))
    #expect(saved.ollamaModel == "gemma4:e4b")
    var round = Config()
    round.ollamaModel = "qwen3.5:9b"
    let data = try JSONEncoder().encode(round)
    #expect(try JSONDecoder().decode(Config.self, from: data).ollamaModel == "qwen3.5:9b")
  }

  @Test func presetsAreLocalAndValid() {
    #expect(OllamaModels.presets.map(\.tag) == ["qwen3.5:4b", "qwen3.5:9b", "gemma4:e4b", "gemma4:12b"])
    #expect(OllamaModels.presets.first?.tag == OllamaModels.defaultTag)
    for preset in OllamaModels.presets { #expect(OllamaModels.sanitize(preset.tag) == preset.tag) }
  }

  @Test func rejectsCloudAndEmptyTags() throws {
    for bad in [
      "", "   ", "gpt-oss:120b-cloud", "qwen3-coder:480b-cloud", "kimi-k2:cloud", "Model:CLOUD",
      "qwen3.5:4b; rm", "qwen 3.5", "http://evil.test/m", "../m", "-qwen", "é:4b",
      String(repeating: "a", count: 81),
    ] {
      #expect(OllamaModels.sanitize(bad) == nil, "\(bad)")
    }
    #expect(OllamaModels.sanitize("  Qwen3.5:4B ") == "qwen3.5:4b")
    var config = Config()
    config.ollamaModel = "gpt-oss:120b-cloud"
    #expect(config.ollamaModel == "qwen3.5:4b")
    config.ollamaModel = "gemma4:12b"
    config.ollamaModel = ""
    #expect(config.ollamaModel == "qwen3.5:4b")
    for raw in ["gpt-oss:120b-cloud", "", "7"] {
      let json = Data(#"{"ollamaModel":"\#(raw)","voiceID":"kept"}"#.utf8)
      let c = try JSONDecoder().decode(Config.self, from: json)
      #expect(c.ollamaModel == (raw == "7" ? "7" : "qwen3.5:4b") && c.voiceID == "kept")
    }
    let wrongType = try JSONDecoder().decode(Config.self, from: Data(#"{"ollamaModel":5}"#.utf8))
    #expect(wrongType.ollamaModel == "qwen3.5:4b")
  }

  @Test func rejectsEmptyTagSegments() {
    for bad in ["foo:", ":bar", "foo::bar", "foo:bar:baz", ":", "a:b:", "qwen3.5:4b:"] {
      #expect(OllamaModels.sanitize(bad) == nil, "\(bad)")
    }
    for good in ["foo", "foo:bar", "qwen3.5:4b", "gemma4:e4b", "7"] {
      #expect(OllamaModels.sanitize(good) == good, "\(good)")
    }
  }

  @Test func requestUsesModelAndWarmKeepAlive() {
    #expect(OllamaChatRequest([]).model == "qwen3.5:4b")
    #expect(OllamaChatRequest([]).keep_alive == "2m")
    #expect(OllamaChatRequest([], session: true).keep_alive == "30s")
    #expect(OllamaChatRequest([], model: "gemma4:e4b").model == "gemma4:e4b")
  }

  @Test func gateSkipsHeadroomForAWarmModel() {
    var s = resources()
    s.loadedModels = ["qwen3.5:4b"]
    s.availableBytes = 1 << 30  // the model already holds its memory
    #expect(evaluateResourceGate(s, model: "qwen3.5:4b") == .allow)
    s.loadedModels = []
    #expect(evaluateResourceGate(s, model: "qwen3.5:4b") == .deny(.memory))
    s.loadedModels = ["qwen3.5:9b"]
    #expect(evaluateResourceGate(s, model: "qwen3.5:4b") == .deny(.memory))
    s = resources()
    s.loadedModels = ["qwen3.5:9b"]
    #expect(evaluateResourceGate(s, model: "qwen3.5:4b") == .deny(.model))
    s = resources()
    s.loadedModels = ["qwen3.5:4b"]
    s.heavyAppsRunning = ["com.ableton.live"]
    #expect(evaluateResourceGate(s, model: "qwen3.5:4b") == .deny(.app("com.ableton.live")))
  }
}

struct WarmModelRouterTests {
  /// A probe the test can change while the router's watcher polls it.
  final class Probe: @unchecked Sendable {
    private let state = Mutex(resources())
    func set(_ change: (inout ResourceSnapshot) -> Void) { state.withLock { change(&$0) } }
    func snapshot() -> ResourceSnapshot { state.withLock { $0 } }
  }
  func router(
    _ server: FakeServer, _ probe: Probe, model: String = "qwen3.5:4b",
    warmWindow: Duration = .seconds(60)
  ) -> BrainRouter {
    BrainRouter(
      FakeBrain(), server, model: model, warmWindow: warmWindow, pollInterval: .milliseconds(10)
    ) { probe.snapshot() }
  }
  func eventually(_ ok: @escaping () async -> Bool) async -> Bool {
    for _ in 0..<300 {
      if await ok() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  @Test func selectedModelReachesEveryCall() async throws {
    let server = FakeServer()
    let router = router(server, Probe(), model: "gemma4:e4b")
    #expect(try await router.route("ask qwen hi", context: .init()) == .reply("fallback"))
    #expect(await server.sized == ["gemma4:e4b"])
    #expect(server.chats.withLock { $0.map(\.model) } == ["gemma4:e4b"])
    await router.stop()
    #expect(await server.unloaded == ["gemma4:e4b"])
  }

  @Test func defaultsToFastModelAndIgnoresBadTags() async throws {
    let server = FakeServer()
    let router = router(server, Probe(), model: "gpt-oss:120b-cloud")
    _ = try await router.local("hi")
    await router.setModel("some-model:cloud")
    await router.setModel("")
    _ = try await router.local("again")
    #expect(server.chats.withLock { $0.map(\.model) } == ["qwen3.5:4b", "qwen3.5:4b"])
    #expect(await server.unloads == 0)
  }

  @Test func gemmaTriggersUseTheSelectedModel() {
    for prefix in ["ask gemma ", "use Gemma ", "ask qwen ", "use local model ", "ask ollama "] {
      #expect(BrainRouter.explicitLocalPrompt(prefix + "what is up") == "what is up")
    }
    #expect(BrainRouter.explicitLocalPrompt("ask gemma") == nil)
    #expect(BrainRouter.explicitLocalPrompt("gemma tell me") == nil)
  }

  @Test func normalTurnStaysWarmThenSessionKeepsShortWindow() async throws {
    let server = FakeServer()
    let router = router(server, Probe())
    _ = try await router.local("one")
    _ = try await router.local("two")
    _ = try await router.local("shot", image: "i", session: true)
    #expect(server.chats.withLock { $0.map(\.keepAlive) } == ["2m", "2m", "30s"])
    #expect(await server.unloads == 0)
    // Warm turns skip the cold-load headroom, so a loaded model passes even with little free RAM.
    await server.setLoaded(["qwen3.5:4b"])
    await router.stop()
    #expect(await server.unloaded == ["qwen3.5:4b"])
  }

  @Test func warmModelPassesGateWhenMemoryIsAlreadySpent() async throws {
    let server = FakeServer()
    let probe = Probe()
    let router = router(server, probe)
    _ = try await router.local("one")
    await server.setLoaded(["qwen3.5:4b"])
    probe.set { $0.availableBytes = 1 << 30 }
    #expect(try await router.local("two") == "fallback")
    #expect(await server.unloads == 0)
  }

  @Test func heavyAppWhileWarmUnloadsAndStopsWatcher() async throws {
    let server = FakeServer()
    let probe = Probe()
    let router = router(server, probe)
    _ = try await router.local("one")
    #expect(await server.unloads == 0)
    probe.set { $0.heavyAppsRunning = ["com.ableton.live"] }
    #expect(await eventually { await server.unloads == 1 })
    #expect(await server.unloaded == ["qwen3.5:4b"])
    try await Task.sleep(for: .milliseconds(100))
    #expect(await server.unloads == 1)  // watcher ended, no repeat unloads
  }

  @Test func renderLockAndMemoryPressureWhileWarmUnload() async throws {
    for change in [
      { (s: inout ResourceSnapshot) in s.heavyLockHeld = true },
      { (s: inout ResourceSnapshot) in s.pressureLevel = 2 },
    ] {
      let server = FakeServer()
      let probe = Probe()
      let router = router(server, probe)
      _ = try await router.local("one")
      probe.set(change)
      #expect(await eventually { await server.unloads == 1 })
    }
  }

  @Test func idleWindowUnloadsAndEndsWatcher() async throws {
    let server = FakeServer()
    let router = router(server, Probe(), warmWindow: .milliseconds(150))
    _ = try await router.local("one")
    #expect(await server.unloads == 0)
    #expect(await eventually { await server.unloads == 1 })
    try await Task.sleep(for: .milliseconds(100))
    #expect(await server.unloads == 1)
    _ = try await router.local("again")  // a fresh turn restarts the watcher
    #expect(await eventually { await server.unloads == 2 })
  }

  @Test func cancellingARunningTurnUnloadsImmediately() async throws {
    let server = HangingServer()
    let router = BrainRouter(
      FakeBrain(), server, warmWindow: .seconds(60), pollInterval: .milliseconds(10)
    ) { resources() }
    let turn = Task { try await router.local("slow") }
    #expect(await eventually { await server.started })
    await router.cancelTurn()
    _ = try? await turn.value
    #expect(await eventually { await server.unloaded == ["qwen3.5:4b"] })
  }

  @Test func cancellingTheCallerUnloadsImmediately() async throws {
    let server = HangingServer()
    let router = BrainRouter(
      FakeBrain(), server, warmWindow: .seconds(60), pollInterval: .milliseconds(10)
    ) { resources() }
    let turn = Task { try await router.local("slow") }
    #expect(await eventually { await server.started })
    turn.cancel()
    _ = try? await turn.value
    #expect(await eventually { await server.unloaded == ["qwen3.5:4b"] })
  }

  @Test func cancelTurnLeavesAnIdleWarmModelLoaded() async throws {
    let server = FakeServer()
    let router = router(server, Probe())
    _ = try await router.local("one")
    await router.cancelTurn()  // the next push-to-talk press calls this
    #expect(await server.unloads == 0)
    _ = try await router.local("two")
    #expect(await server.unloads == 0)
  }

  @Test func switchingModelUnloadsThePreviousOne() async throws {
    let server = FakeServer()
    let router = router(server, Probe())
    _ = try await router.local("one")
    await router.setModel("qwen3.5:9b")
    #expect(await server.unloaded == ["qwen3.5:4b"])
    await router.setModel("qwen3.5:9b")
    #expect(await server.unloads == 1)
    _ = try await router.local("two")
    #expect(await server.sized == ["qwen3.5:4b", "qwen3.5:9b"])
    #expect(server.chats.withLock { $0.map(\.model) } == ["qwen3.5:4b", "qwen3.5:9b"])
    await router.stop()
    #expect(await server.unloaded == ["qwen3.5:4b", "qwen3.5:9b"])
  }

  @Test func resourceDenialUnloadsWarmModel() async throws {
    let server = FakeServer()
    let probe = Probe()
    let router = router(server, probe)
    _ = try await router.local("one")
    probe.set { $0.heavyLockHeld = true }
    // The watcher may win the race. Either way the model unloads once.
    _ = try? await router.local("two")
    #expect(await eventually { await server.unloads >= 1 })
    #expect(await server.unloads == 1)
  }
}

/// Streams one piece, then waits until the turn is cancelled.
actor HangingServer: LocalModelServer {
  var started = false, unloaded = [String]()
  func markStarted() { started = true }
  func loadedModels() -> [LoadedModel] { [] }
  func modelSize(_ name: String) -> UInt64 { 8 << 30 }
  func unload(_ name: String) { unloaded.append(name) }
  nonisolated func chat(_ req: OllamaChatRequest) -> AsyncThrowingStream<String, Error> {
    AsyncThrowingStream { c in
      let task = Task {
        c.yield("part")
        await markStarted()
        try? await Task.sleep(for: .seconds(30))
        c.finish()
      }
      c.onTermination = { _ in task.cancel() }
    }
  }
}

/// Serves canned `/api/tags` and `/api/ps` replies and records every path the client asks for.
final class TagsStub: URLProtocol, @unchecked Sendable {
  static let paths = Mutex([String]())
  static let tags = Mutex(#"{"models":[]}"#)
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    guard let url = request.url else { return }
    let route = url.lastPathComponent
    Self.paths.withLock { $0.append(route) }
    let body =
      route == "tags"
      ? Self.tags.withLock { $0 }
      : route == "ps" ? #"{"models":[]}"# : #"{"message":{"content":"hi"},"done":true}"#
    client?.urlProtocol(
      self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
      cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data((body + "\n").utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

@Suite(.serialized) struct RemoteBackedModelTests {
  func entry(_ extra: String) -> String {
    #"{"models":[{"name":"innocent:7b","size":4000000000\#(extra)}]}"#
  }
  func router() -> BrainRouter {
    BrainRouter(
      FakeBrain(), OllamaClient(LoopbackHTTPClient(stub: TagsStub.self)), model: "innocent:7b"
    ) { resources() }
  }

  @Test func remoteHostOrModelIsRefusedBeforeAnyChat() async throws {
    for extra in [
      #","remote_host":"https://ollama.com:443""#, #","remote_model":"gpt-oss:120b""#,
      #","remote_host":"h","remote_model":"m""#,
    ] {
      TagsStub.paths.withLock { $0 = [] }
      TagsStub.tags.withLock { $0 = entry(extra) }
      let client = OllamaClient(LoopbackHTTPClient(stub: TagsStub.self))
      await #expect(throws: ErrorCode.denied) { try await client.modelSize("innocent:7b") }
      let router = router()
      await #expect(throws: ErrorCode.denied) { try await router.local("secret text", image: "i") }
      await #expect(throws: ErrorCode.denied) { try await router.checkResources() }
      let route = try? await router.route("ask ollama hi", context: .init())
      #expect(route == nil)
      let paths = TagsStub.paths.withLock { $0 }
      #expect(!paths.contains("chat") && paths.contains("tags"), "\(extra)")
    }
  }

  @Test func plainLocalModelStillWorks() async throws {
    for extra in ["", #","remote_host":"","remote_model":null"#, #","remote_host":"  ""#] {
      TagsStub.paths.withLock { $0 = [] }
      TagsStub.tags.withLock { $0 = entry(extra) }
      let client = OllamaClient(LoopbackHTTPClient(stub: TagsStub.self))
      #expect(try await client.modelSize("innocent:7b") == 4_000_000_000, "\(extra)")
    }
  }
}

/// A server whose size check and unload take a while, so tests can switch models mid-flight.
actor DelayedServer: LocalModelServer {
  var sized = [String](), unloaded = [String](), checking = 0
  let sizeDelay: Duration, unloadDelay: Duration
  nonisolated let chats = Mutex([String]())
  init(sizeDelay: Duration = .zero, unloadDelay: Duration = .zero) {
    self.sizeDelay = sizeDelay
    self.unloadDelay = unloadDelay
  }
  func loadedModels() -> [LoadedModel] { [] }
  func modelSize(_ name: String) async -> UInt64 {
    sized.append(name)
    checking += 1
    try? await Task.sleep(for: sizeDelay)
    return name.hasPrefix("qwen3.5:4b") ? 4 << 30 : 8 << 30
  }
  func unload(_ name: String) async {
    try? await Task.sleep(for: unloadDelay)
    unloaded.append(name)
  }
  nonisolated func chat(_ req: OllamaChatRequest) -> AsyncThrowingStream<String, Error> {
    chats.withLock { $0.append(req.model) }
    return AsyncThrowingStream {
      $0.yield("ok")
      $0.finish()
    }
  }
}

struct ModelSwitchRaceTests {
  func router(_ server: DelayedServer) -> BrainRouter {
    BrainRouter(FakeBrain(), server, warmWindow: .seconds(60), pollInterval: .milliseconds(10)) {
      resources()
    }
  }

  @Test func lastSelectionWinsWhenSwitchesOverlap() async throws {
    let server = DelayedServer(unloadDelay: .milliseconds(150))
    let router = router(server)
    _ = try await router.local("warm the 4b")
    let first = Task { await router.setModel("qwen3.5:9b") }
    try await Task.sleep(for: .milliseconds(30))  // the first switch is waiting on the unload
    await router.setModel("qwen3.5:4b")  // the user went back
    await first.value
    _ = try await router.local("next")
    #expect(server.chats.withLock { $0 } == ["qwen3.5:4b", "qwen3.5:4b"])
    let second = Task { await router.setModel("gemma4:e4b") }
    try await Task.sleep(for: .milliseconds(30))
    await router.setModel("gemma4:12b")
    await second.value
    _ = try await router.local("last")
    #expect(server.chats.withLock { $0 }.last == "gemma4:12b")
  }

  @Test func switchDuringResourceCheckNeverUsesTheOldSize() async throws {
    let server = DelayedServer(sizeDelay: .milliseconds(200))
    let router = router(server)
    let turn = Task { try await router.local("hi") }
    while await server.checking == 0 { try await Task.sleep(for: .milliseconds(5)) }
    await router.setModel("qwen3.5:9b")  // lands while the 4b size check is still running
    await #expect(throws: ErrorCode.unavailable) { try await turn.value }
    #expect(server.chats.withLock { $0 }.isEmpty)  // 9b was never authorized on the 4b check
    _ = try await router.local("again")
    #expect(await server.sized == ["qwen3.5:4b", "qwen3.5:9b"])
    #expect(server.chats.withLock { $0 } == ["qwen3.5:9b"])
  }

  @Test func switchDuringRoutedTurnRefusesTheStaleCheck() async throws {
    let server = DelayedServer(sizeDelay: .milliseconds(200))
    let router = router(server)
    let turn = Task { try await router.route("ask qwen hi", context: .init()) }
    while await server.checking == 0 { try await Task.sleep(for: .milliseconds(5)) }
    await router.setModel("gemma4:e4b")
    await #expect(throws: ErrorCode.unavailable) { try await turn.value }
    #expect(server.chats.withLock { $0 }.isEmpty)
  }
}

struct OllamaBadgeTests {
  @Test func badgeNamesFollowModelFamily() {
    #expect(OllamaModels.badgeName(for: "qwen3.5:4b") == "Qwen")
    #expect(OllamaModels.badgeName(for: "Qwen3.5:9B") == "Qwen")
    #expect(OllamaModels.badgeName(for: "gemma4:e4b") == "Gemma")
    #expect(OllamaModels.badgeName(for: "gemma4:12b") == "Gemma")
    #expect(OllamaModels.badgeName(for: "llama3.2:3b") == "Ollama")
    for preset in OllamaModels.presets {
      #expect(!OllamaModels.badgeName(for: preset.tag).isEmpty)
    }
  }
}
