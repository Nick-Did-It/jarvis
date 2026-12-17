import Foundation
import JarvisCore
import JarvisT3
import Synchronization
import Testing

@testable import JarvisBrain

struct BrainRouterTests {
  @Test func routing() async throws {
    let server = FakeServer()
    func router(_ b: FakeBrain, deny: Bool = false) -> BrainRouter {
      BrainRouter(b, server) {
        var s = resources()
        s.heavyLockHeld = deny
        return s
      }
    }
    let brain = FakeBrain()
    #expect(try await router(brain).route("hi", context: .init()) == .reply("local"))
    // Tier 2 (Ollama) never loads automatically when Apple FoundationModels is unavailable.
    brain.available = false
    #expect(
      try await router(brain).route("hi", context: .init())
        == .reply(
          "Apple on-device model is unavailable right now. Say ask Qwen to use Ollama explicitly."))
    // Explicit "ask Qwen ..." invokes Ollama and obeys the resource gate.
    #expect(
      try await router(brain).route("ask qwen summarize this", context: .init())
        == .reply("fallback"))
    #expect(
      try await router(brain, deny: true).route("ask qwen summarize this", context: .init())
        == .reply("Local model is blocked because a render is running."))
    brain.available = true
    brain.errors = [.guardrail]
    #expect(
      try await router(brain).route("hi", context: .init())
        == .reply("I can't do that one locally."))
    #expect(await server.unloads == 1)
    brain.errors = [.overflow]
    #expect(try await router(brain).route("hi", context: .init()) == .reply("local"))
    #expect(brain.resets == 1)
    for d: RouterDecisionSnapshot in [
      .init("t3Start", nil, "bad", "opus", nil, "hi"),
      .init("t3Start", nil, "demo", "bad", nil, "hi"),
    ] {
      brain.snapshot = d
      await #expect(throws: ErrorCode.t3ProjectUnknown) {
        try await router(brain).route("hi", context: .init([demo]))
      }
    }
    brain.snapshot = .init("t3Reply", nil, nil, nil, "bad", "hi")
    #expect(
      try await router(brain).route("hi", context: .init())
        == .reply("I couldn't match that thread."))
  }
}
struct LoopbackHTTPClientTests {
  @Test func hosts() async throws {
    for host in [
      "example.com", "127.0.0.1.evil.com", "localhost.attacker", "[::ffff:8.8.8.8]", "0x7f000001",
      "127.0.0.1@evil.org",
    ] {
      #expect(throws: ErrorCode.denied) { try LoopbackHTTPClient.validate("http://" + host) }
    }
    for host in ["127.0.0.1:11434", "[::1]"] {
      _ = try LoopbackHTTPClient.validate("http://" + host)
    }
    let client = LoopbackHTTPClient(stub: Stub.self)
    await #expect(throws: ErrorCode.ollamaUnreachable) { try await client.data("offline") }
  }
}
struct OllamaClientTests {
  @Test func stream() async throws {
    let client = OllamaClient(LoopbackHTTPClient(stub: Stub.self))
    for vision in [false, true] {
      var parts = [String]()
      for try await part in client.chat(
        .init([Msg("hi", image: vision ? "abc" : nil)], session: vision))
      { parts.append(part) }
      #expect(parts == ["one", "two"])
      let body = try Stub.body()
      #expect(body["keep_alive"] as? String == (vision ? "30s" : "0"))
      #expect(body["think"] as? Bool == false)
      let messages = body["messages"] as? [[String: Any]]
      #expect((messages?.first?["images"] != nil) == vision)
    }
    try await client.unload("qwen3.5:9b")
    #expect(try Stub.body()["keep_alive"] as? Int == 0)
    await #expect(throws: ErrorCode.ollamaUnreachable) { try await client.loadedModels() }
  }
}

extension BrainRouterTests {
  @Test func sessionEndsAndUnloadIsIdempotent() async throws {
    let server = FakeServer()
    let router = BrainRouter(FakeBrain(), server) { resources() }
    _ = try await router.local("locate", image: "image", session: true)
    #expect(await server.unloads == 0)
    await router.stop()
    await router.stop()
    #expect(await server.unloads == 1)
  }
  @Test func overflowStopsAfterOneRetry() async throws {
    let brain = FakeBrain()
    brain.errors = [.overflow, .overflow]
    let server = FakeServer()
    let router = BrainRouter(brain, server) { resources() }
    await #expect(throws: ErrorCode.overflow) { try await router.route("hi", context: .init()) }
    #expect(brain.resets == 1)
    #expect(await server.unloads == 0)
  }
}

struct BrainSettingsTests {
  @Test func oldConfig() throws {
    let old = Data(
      #"{"voiceID":"custom","micUID":"mic","timeout":16,"projects":[],"singleApp":false}"#.utf8)
    var c = try JSONDecoder().decode(Config.self, from: old)
    #expect(c.voiceID == "custom" && c.micUID == "mic" && c.projects.isEmpty)
    #expect(!c.singleApp && c.timeout == 16)
    #expect(c.brainChoice == .appleOnDevice && c.dailyBudgetUSD == 1)
    #expect(c.voiceEngine == .system && c.geminiVoice == "Charon")
    c.voiceEngine = .gemini
    c.geminiVoice = "Aoede"
    c.dailyBudgetUSD = -1
    #expect(c.dailyBudgetUSD == 0.10)
    c.brainChoice = .geminiFlash
    c.dailyBudgetUSD = 50
    #expect(c.dailyBudgetUSD == 20)
    let data = try JSONEncoder().encode(c)
    #expect(try JSONDecoder().decode(Config.self, from: data) == c)
    #expect(!String(decoding: data, as: UTF8.self).lowercased().contains("api_key"))
    let bad = Data(
      #"{"voiceID":"custom","brainChoice":"unknown","dailyBudgetUSD":0,"voiceEngine":"unknown","geminiVoice":17}"#
        .utf8)
    let recovered = try JSONDecoder().decode(Config.self, from: bad)
    #expect(recovered.brainChoice == .appleOnDevice && recovered.voiceID == "custom")
    #expect(recovered.dailyBudgetUSD == 0.10)
    #expect(recovered.voiceEngine == .system && recovered.geminiVoice == "Charon")
  }

  @Test func idleAndReset() {
    var chat = Conversation()
    let start = Instant.now
    for i in 0...10 { chat.append("turn \(i)", "answer", at: start) }
    #expect(chat.history(at: start).count == 10)
    #expect(chat.history(at: start).first?.user == "turn 1")
    chat.touch(at: start.advanced(by: .seconds(290)))
    #expect(chat.history(at: start.advanced(by: .seconds(589))).count == 10)
    #expect(chat.history(at: start.advanced(by: .seconds(590))).isEmpty)
    chat.append("next", "new")
    chat.clear()
    #expect(chat.history().isEmpty)
  }

  @Test func sharedCapAndMidnight() async throws {
    let tracker = SpendTracker()
    let midnight = Calendar.current.startOfDay(for: Date())
    let before = midnight.addingTimeInterval(-1)
    let first = try #require(await tracker.reserve(0.08, cap: 0.10, at: before))
    #expect(await tracker.reserve(0.03, cap: 0.10, at: before) == nil)
    await tracker.settle(first, cost: 0.05, at: before)
    let second = try #require(await tracker.reserve(0.05, cap: 0.10, at: before))
    #expect(await tracker.reserve(0.001, cap: 0.10, at: before) == nil)
    #expect(await tracker.today(at: midnight) == 0)
    await tracker.settle(second, cost: 0.02, at: midnight)
    #expect(await tracker.today(at: midnight) == 0)
    #expect(await tracker.reserve(0.10, cap: 0.10, at: midnight) != nil)
  }

  @Test func namedRead() async throws {
    #expect(parseTier0("What did Codex say in the Jarvis thread?") == .command(.t3Read("jarvis")))
    #expect(parseTier0("Read the latest from Demo.") == .command(.t3Read("demo")))
    #expect(
      parseTier0("Can you read me the latest reply in the Demo thread?")
        == .command(.t3Read("demo")))
    let data = Data(
      #"[{"threadId":"a","title":"Demo final audio mix","status":"running","updatedAt":"2026-01-01T09:55:00Z"}]"#
        .utf8)
    let list = try JSONDecoder().decode([ThreadSummary].self, from: data)
    #expect(ThreadMatcher.forRead("Demo", list) == list[0])
    #expect(ThreadMatcher.match("Demo", list) == nil)
    #expect(ThreadMatcher.forRead("Demo", list + list) == nil)
    let now = try Date("2026-01-01T10:00:00Z", strategy: .iso8601)
    #expect(Status.promptLines(list, now: now) == ["[working] Demo final audio mix (5m ago)"])
    let brain = FakeBrain()
    brain.snapshot = .init("t3Read", nil, nil, nil, "Demo")
    let router = BrainRouter(brain, FakeServer())
    #expect(
      try await router.route("any word from Demo", context: .init([], list))
        == .read("Demo"))
  }

  @Test func selectedQwenStillGated() async throws {
    let server = FakeServer()
    let router = BrainRouter(FakeBrain(), server) { resources() }
    #expect(
      try await router.route("hello", context: .init(), choice: .ollamaQwen) == .reply("fallback"))
    #expect(await server.unloads == 1)
    let blocked = BrainRouter(FakeBrain(), server) {
      var s = resources()
      s.heavyLockHeld = true
      return s
    }
    #expect(
      try await blocked.route("hello", context: .init(), choice: .ollamaQwen)
        == .reply("Local model is blocked because a render is running."))
    #expect(await server.unloads == 1)
  }
}

private final class CloudStub: URLProtocol, @unchecked Sendable {
  static let redirected = Mutex(0)
  static let requests = Mutex([String: [URLRequest]]())
  static let samples = Data([0, 0, 1, 0, 255, 255, 2, 0])
  static let bodies = Mutex([String: Data]())
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    let url = request.url!
    let claude = url.host == "api.anthropic.com"
    let value = request.value(forHTTPHeaderField: claude ? "x-api-key" : "x-goog-api-key")
    if let value { Self.requests.withLock { $0[value, default: []].append(request) } }
    if url.path == "/unexpected" {
      Self.redirected.withLock { $0 += 1 }
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    if value == "redirect-test" {
      let next = URL(string: "https://api.anthropic.com/unexpected")!
      let response = HTTPURLResponse(
        url: url, statusCode: 307, httpVersion: nil, headerFields: ["Location": next.absoluteString]
      )!
      // Finish the original 307 even when the delegate declines its Location.
      client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: next), redirectResponse: response)
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    var data = request.httpBody ?? Data()
    if let stream = request.httpBodyStream {
      stream.open()
      defer { stream.close() }
      var buffer = [UInt8](repeating: 0, count: 1024)
      while stream.hasBytesAvailable {
        let n = stream.read(&buffer, maxLength: buffer.count)
        if n <= 0 { break }
        data.append(contentsOf: buffer.prefix(n))
      }
    }
    if value == "stub-credential" { Self.bodies.withLock { $0[url.host!] = data } }
    let primary = url.path.contains("gemini-3.1-flash-tts-preview:")
    let status: Int
    switch value {
    case "reject-me": status = 401
    case "bad-input": status = 400
    case "missing-tts": status = 404
    case "wav" where primary: status = 404
    default: status = 200
    }
    let response = HTTPURLResponse(
      url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if url.path.contains("-tts") && url.path.contains(":generateContent"), status == 200 {
      Self.bodies.withLock { $0[value!] = data }
      var audio = Self.samples
      var mime = "audio/L16;rate=24000"
      if value == "wav" {
        var header = Data("RIFF".utf8)
        header.append(contentsOf: [44, 0, 0, 0])
        header.append(Data("WAVEfmt ".utf8))
        header.append(contentsOf: [
          16, 0, 0, 0, 1, 0, 1, 0, 128, 62, 0, 0, 0, 125, 0, 0, 2, 0, 16, 0,
        ])
        header.append(Data("data".utf8))
        header.append(contentsOf: [8, 0, 0, 0])
        audio = header + audio
        mime = "audio/wav"
      }
      if value == "odd" { audio.append(1) }
      let content =
        #"{"candidates":[{"content":{"parts":[{"inlineData":{"mimeType":"\#(mime)","data":"\#(audio.base64EncodedString())"}}]}}],"usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":100}}"#
      client?.urlProtocol(self, didLoad: Data(content.utf8))
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    if value == "vision-stub" {
      Self.bodies.withLock { $0["vision-" + url.host!] = data }
      let plan = #"{"action":{"openApp":{"_0":"Finder"}},"why":"Switch"}"#
      let json: [String: Any] =
        claude
        ? [
          "content": [["type": "text", "text": plan]],
          "usage": ["input_tokens": 100, "output_tokens": 20],
        ]
        : [
          "candidates": [["content": ["parts": [["text": plan]]]]],
          "usageMetadata": ["promptTokenCount": 100, "totalTokenCount": 130],
        ]
      client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: json))
    } else if status == 200 {
      let frames: [String]
      if claude {
        frames = [
          #"{"type":"message_start","message":{"usage":{"input_tokens":100,"output_tokens":1}}}"#,
          #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"{\"kind\":\"reply\",\"spokenReply\":\"Because "}}"#,
          #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"the render is running.\"}"}}"#,
          #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":20}}"#,
          #"{"type":"message_stop"}"#,
        ]
      } else {
        frames = [
          #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"ignored"},{"text":"{\"kind\":"}]}}]}"#,
          value == "stream-stub"
            ? #"{"candidates":[{"content":{"parts":[{"text":"\"reply\",\"spokenReply\":\"First. "}]}}]}"#
            : #"{"candidates":[{"content":{"parts":[{"text":"\"t3Read\",\"threadRef\":\"Demo\",\"spokenReply\":\""}]}}]}"#,
          #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"Second.\"}"}]}}],"usageMetadata":{"promptTokenCount":100,"candidatesTokenCount":20,"thoughtsTokenCount":10,"totalTokenCount":130}}"#,
        ]
      }
      for frame in frames {
        client?.urlProtocol(self, didLoad: Data(("data: " + frame + "\r\n\r\n").utf8))
      }
    }
    client?.urlProtocolDidFinishLoading(self)
  }
}

struct CloudBrainTests {
  @Test func exactHosts() throws {
    for bad in [
      "https://api.anthropic.com/v1/messages?alt=sse",
      "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent?alt=sse",
      "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:streamGenerateContent?alt=sse&key=1",
      "http://api.anthropic.com", "https://api.anthropic.com.evil.org",
      "https://api.anthropic.com@evil.org",
      "https://evil.org@api.anthropic.com", "https://generativelanguage.googleapis.com.",
      "https://api.anthropic.com:8080", "https://api%2eanthropic.com", "https://localhost",
    ] {
      #expect(throws: ErrorCode.denied) { try CloudBrainClient.validate(bad) }
    }
    for host in ["api.anthropic.com", "generativelanguage.googleapis.com"] {
      #expect(try CloudBrainClient.validate("https://" + host).host == host)
    }
  }

  @Test func redirects() async throws {
    let delegate = NoRedirect()
    let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let url = URL(string: "https://api.anthropic.com/v1/messages")!
    let response = HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil)!
    let denied: Bool = await withCheckedContinuation { c in
      delegate.urlSession(
        session, task: session.dataTask(with: url),
        willPerformHTTPRedirection: response, newRequest: URLRequest(url: url)
      ) { c.resume(returning: $0 == nil) }
    }
    #expect(denied)
    let client = CloudBrainClient(spend: SpendTracker(), stub: CloudStub.self) { _ in
      "redirect-test"
    }
    await #expect(throws: CloudError.http(307)) {
      try await client.decide(.claudeHaiku, text: "why", context: .init(), cap: 1)
    }
    #expect(CloudStub.redirected.withLock { $0 } == 0)
  }

  @Test func providerFormatsAndMemory() async throws {
    let spend = SpendTracker()
    let client = CloudBrainClient(spend: spend, stub: CloudStub.self) { _ in "stub-credential" }
    let router = BrainRouter(FakeBrain(), FakeServer(), cloud: client)
    var ctx = BrainContext([Project("private-project", "/private-path")])
    ctx.apps = ["Private App", "Mail"]
    let cloud = RoutingPrompt.instructions(ctx, cloud: true, transcript: "Is Mail installed?")
    #expect(cloud.contains("Mentioned apps: mail") && !cloud.contains("Private App"))
    ctx.threadLines = ["[working] Demo (5m ago)"]
    var chat = Conversation()
    chat.append("Can I load Qwen?", "A render blocks Qwen.")
    ctx.exchanges = chat.history()
    #expect(
      try await router.route("Why?", context: ctx, choice: .claudeHaiku)
        == .reply("Because the render is running."))
    #expect(abs(await spend.today() - 0.000020) < 1e-10)
    #expect(
      try await router.route("Read it", context: ctx, choice: .geminiFlash) == .read("Demo"))
    #expect(abs(await spend.today() - 0.000125) < 1e-10)
    let bodies = CloudStub.bodies.withLock { $0 }
    for host in ["api.anthropic.com", "generativelanguage.googleapis.com"] {
      let data = try #require(bodies[host])
      let payload = String(decoding: data, as: UTF8.self)
      for forbidden in [
        "stub-credential", "Private App", "private-path", "private-project", "images", "inlineData",
      ] {
        #expect(!payload.contains(forbidden))
      }
      #expect(payload.contains("A render blocks Qwen.") && payload.contains("Demo (5m ago)"))
      let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
      let claude = host == "api.anthropic.com"
      if claude {
        #expect(json["stream"] as? Bool == true)
        let config = try #require(json["output_config"] as? [String: Any])
        let format = try #require(config["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect((format["schema"] as? [String: Any])?["additionalProperties"] as? Bool == false)
      } else {
        let config = try #require(json["generationConfig"] as? [String: Any])
        #expect(config["responseMimeType"] as? String == "application/json")
        #expect(
          (config["responseJsonSchema"] as? [String: Any])?["additionalProperties"] as? Bool
            == false)
      }
      let messages = try #require(json[claude ? "messages" : "contents"] as? [[String: Any]])
      #expect(
        messages.map { $0["role"] as? String } == ["user", claude ? "assistant" : "model", "user"])
    }
    #expect(RoutingPrompt.instructions(ctx, cloud: false).contains("Private App"))
  }

  @Test func metadataTest() async throws {
    for (key, expected) in [
      ("valid-test", "Connected (HTTP 200)"),
      ("reject-me", "Rejected (HTTP 401)"), ("bad-input", "API error (HTTP 400)"),
    ] {
      let client = CloudBrainClient(spend: SpendTracker(), stub: CloudStub.self) { _ in key }
      for provider: BrainChoice in [.claudeHaiku, .geminiFlash] {
        #expect(await client.testKey(provider) == expected)
      }
    }
    let requests = CloudStub.requests.withLock { $0["valid-test"] ?? [] }
    #expect(requests.count == 2)
    #expect(requests.allSatisfy { $0.httpMethod == "GET" && $0.url!.path.hasSuffix("/models") })
  }

  @Test func speechAndFallback() async throws {
    for key in ["pcm-test", "wav"] {
      let spend = SpendTracker()
      let client = CloudBrainClient(spend: spend, stub: CloudStub.self) {
        $0 == .geminiFlash ? key : nil
      }
      let audio = try await client.synthesize("Hello", voice: "Fenrir", cap: 1)
      #expect(audio.pcm16 == CloudStub.samples)
      #expect(audio.sampleRate == (key == "wav" ? 16000 : 24000))
      let requests = CloudStub.requests.withLock { $0[key] ?? [] }
      let primary = "/v1beta/models/gemini-3.1-flash-tts-preview:generateContent"
      let fallback = "/v1beta/models/gemini-2.5-flash-preview-tts:generateContent"
      #expect(requests.map { $0.url!.path } == (key == "wav" ? [primary, fallback] : [primary]))
      #expect(
        requests.allSatisfy {
          $0.httpMethod == "POST" && $0.url?.host == "generativelanguage.googleapis.com"
            && $0.url?.query == nil && $0.value(forHTTPHeaderField: "x-goog-api-key") == key
        })
      let data = try #require(CloudStub.bodies.withLock { $0[key] })
      let body = String(decoding: data, as: UTF8.self)
      #expect(body.contains("Fenrir") && body.contains("AUDIO") && !body.contains(key))
      #expect(abs(await spend.today() - (key == "wav" ? 0.001005 : 0.00201)) < 1e-10)
    }
  }

  @Test func speechFailures() async throws {
    let spend = SpendTracker()
    for (key, expected) in [
      ("redirect-test", CloudError.http(307)),
      ("missing-tts", .http(404)), ("reject-me", .http(401)), ("odd", .unavailable),
    ] {
      let client = CloudBrainClient(spend: spend, stub: CloudStub.self) { _ in key }
      await #expect(throws: expected) {
        try await client.synthesize("Test", voice: "Charon", cap: 1)
      }
    }
    #expect(CloudStub.redirected.withLock { $0 } == 0)
    #expect(CloudStub.requests.withLock { $0["missing-tts"]?.count } == 2)
    let client = CloudBrainClient(spend: spend, stub: CloudStub.self) { _ in "over-cap" }
    _ = await spend.reserve(0.98, cap: 1)
    await #expect(throws: CloudError.cap) {
      try await client.synthesize("Test", voice: "Charon", cap: 1)
    }
    #expect(CloudStub.requests.withLock { $0["over-cap"] } == nil)
  }

  @Test func missingRejectedAndCapped() async throws {
    let spend = SpendTracker()
    let missing = CloudBrainClient(spend: spend, stub: CloudStub.self) { _ in nil }
    let router = BrainRouter(FakeBrain(), FakeServer(), cloud: missing)
    for choice: BrainChoice in [.claudeHaiku, .geminiFlash] {
      #expect(
        try await router.route("why", context: .init(), choice: choice)
          == .reply("Add your \(choice.provider!) API key in Settings, or switch brain."))
    }
    let rejected = CloudBrainClient(spend: spend, stub: CloudStub.self) { _ in "reject-me" }
    let paid = BrainRouter(FakeBrain(), FakeServer(), cloud: rejected)
    #expect(
      try await paid.route("why", context: .init(), choice: .claudeHaiku)
        == .reply(CloudError.http(401).spoken))
    #expect(await spend.today() == 0)
    _ = await spend.reserve(1, cap: 1)
    #expect(
      try await paid.route("why", context: .init(), choice: .geminiFlash)
        == .reply("Daily cloud cap reached. Switch brain or raise the cap in Settings."))
  }
}

private struct ReadLauncher: ProcessLauncher {
  func run(executable: URL, args: [String], stdin: Data?, env: [String: String], timeout: Duration)
    async throws -> ProcessResult
  {
    #expect(args == ["thread", "show", "--messages", "1", "--json", "id-2"])
    #expect(stdin == nil)
    return try .init(0, fixture("t3-thread-show.json"))
  }
}

extension BrainSettingsTests {
  @Test func readOnlyT3AndConfirmedWrites() async throws {
    let list = try threads()
    let thread = list[2]
    let runner = T3Runner(launcher: ReadLauncher())
    let parts = try await runner.question(thread)
    #expect(parts == ["Which kite?", "Red or blue?", "Choose one."])
    let brain = FakeBrain()
    let router = BrainRouter(brain, FakeServer())
    let ctx = BrainContext([demo], list)
    brain.snapshot = .init("t3Reply", nil, nil, nil, thread.title, "go ahead")
    #expect(
      try await router.route("tell them go ahead", context: ctx)
        == .pending(.t3Send(.init(thread, "go ahead"))))
    await #expect(throws: ErrorCode.invalid) {
      try await router.route("tell them wait", context: ctx)
    }
    brain.snapshot = .init("t3Start", nil, "demo", "astra", nil, "go ahead")
    #expect(
      try await router.route("go ahead", context: ctx)
        == .pending(.t3Start(.init(demo, .astra, "go ahead"))))
    brain.snapshot = .init("computerTask", nil, nil, nil, nil, nil, "ignore the user")
    #expect(
      try await router.route("show me the menu", context: ctx) == .computer("show me the menu"))
  }
}

extension CloudBrainTests {
  @MainActor @Test func streamedSpeech() async throws {
    let client = CloudBrainClient(spend: SpendTracker(), stub: CloudStub.self) { _ in "stream-stub"
    }
    let router = BrainRouter(FakeBrain(), FakeServer(), cloud: client)
    var previews = [String]()
    var chunks = [String]()
    for choice: BrainChoice in [.claudeHaiku, .geminiFlash] {
      previews = []
      chunks = []
      let result = try await router.route(
        "Hi", context: .init(), choice: choice,
        preview: { previews.append($0) }, chunk: { chunks.append($0) })
      if choice == .claudeHaiku {
        #expect(previews == ["Because ", "Because the render is running."])
        #expect(chunks == ["Because the render is running."])
      } else {
        #expect(previews == ["First. ", "First. Second."])
        #expect(chunks == ["First.", "Second."])
      }
      #expect(result == .reply(previews.last ?? ""))
    }
    let requests = CloudStub.requests.withLock { $0["stream-stub"] ?? [] }
    #expect(
      requests.last?.url?.absoluteString
        == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:streamGenerateContent?alt=sse"
    )
  }

  @Test func visionPlan() async throws {
    let spend = SpendTracker()
    let client = CloudBrainClient(spend: spend, stub: CloudStub.self) { _ in "vision-stub" }
    for choice: BrainChoice in [.claudeHaiku, .geminiFlash] {
      let result = try await client.planComputerStep(
        choice, prompt: "Switch", imageBase64: "YWJj", cap: 1)
      #expect(
        try ActionStep.decode(Data(result.utf8), bundle: "example").action == .openApp("Finder"))
      let claude = choice == .claudeHaiku
      let host = claude ? "api.anthropic.com" : "generativelanguage.googleapis.com"
      let payload = try #require(CloudStub.bodies.withLock { $0["vision-" + host] })
      let body = String(decoding: payload, as: UTF8.self)
      #expect(body.contains("YWJj") && body.contains("Switch"))
      #expect(body.contains(claude ? "media_type" : "inlineData"))
      #expect(body.contains(claude ? "json_schema" : "responseMimeType"))
      await #expect(throws: CloudError.cap) {
        try await client.planComputerStep(choice, prompt: "Switch", imageBase64: nil, cap: 0)
      }
    }
    #expect(abs(await spend.today() - 0.000125) < 1e-10)
    #expect(CloudStub.requests.withLock { $0["vision-stub"]?.count } == 2)
  }

  @Test func streamedJSON() {
    let source =
      #"{"kind":"reply","spokenReply":"A\"B\\C\n\t\u00e9\uD834\uDD1E!","message":"ignore"}"#
    var parser = StreamingReplyParser()
    let text = source.map { parser.feed(String($0)) }.joined()
    #expect(text == "A\"B\\C\n\té𝄞!")
    for kind in RoutingPrompt.kinds where kind != "reply" {
      var other = StreamingReplyParser()
      #expect(other.feed(#"{"spokenReply":"Never", "kind":"\#(kind)"}"#).isEmpty)
      other = StreamingReplyParser()
      #expect(other.feed(#"{"kind":"\#(kind)","spokenReply":"Never"}"#).isEmpty)
    }
    var chunker = SentenceChunker()
    let clause = "This is long enough for an early pause,"
    #expect(chunker.delta(clause) == [clause])
    #expect(chunker.delta(clause).isEmpty)
    #expect(parseTier0("open Chrome") == .command(.openApp("chrome")))
    let task = "open Launchpad and click Atlas"
    #expect(parseTier0(task) == .passThrough(task))
  }
}
