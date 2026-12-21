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
