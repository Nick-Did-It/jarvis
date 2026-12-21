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
        == .unavailable(
          "Apple on-device model is unavailable right now. Say ask Qwen to use Ollama explicitly."))
    // Explicit "ask Qwen ..." invokes Ollama and obeys the resource gate.
    #expect(
      try await router(brain).route("ask qwen summarize this", context: .init())
        == .reply("fallback"))
    #expect(
      try await router(brain, deny: true).route("ask qwen summarize this", context: .init())
        == .unavailable("Local model is blocked because a render is running."))
    brain.available = true
    brain.errors = [.guardrail]
    #expect(
      try await router(brain).route("hi", context: .init())
        == .unavailable("I can't do that one locally."))
    #expect(await server.unloads == 0)  // the warm "ask qwen" router above was never stopped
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
      #expect(body["keep_alive"] as? String == (vision ? "30s" : "2m"))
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
    #expect(await server.unloads == 0)
    await router.stop()
    #expect(await server.unloads == 1)
    let blocked = BrainRouter(FakeBrain(), server) {
      var s = resources()
      s.heavyLockHeld = true
      return s
    }
    #expect(
      try await blocked.route("hello", context: .init(), choice: .ollamaQwen)
        == .unavailable("Local model is blocked because a render is running."))
    #expect(await server.unloads == 1)
  }
}

final class CloudStub: URLProtocol, @unchecked Sendable {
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
    if value == "follow-up-test" { Self.bodies.withLock { $0["follow-up-test"] = data } }
    if value == "stub-credential" { Self.bodies.withLock { $0[url.host!] = data } }
    let primary = url.path.contains("gemini-3.8-flash-lite-tts:")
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
      if value == "tool-stream" {
        Self.bodies.withLock { $0["tool-" + url.host!] = data }
        if claude {
          frames = [
            #"{"type":"message_start","message":{"usage":{"input_tokens":100}}}"#,
            #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"One change. "}}"#,
            #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"No conflicts."}}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":20}}"#,
          ]
        } else {
          frames = [
            #"{"candidates":[{"content":{"parts":[{"text":"One change. "}]}}]}"#,
            #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"No conflicts."}]}}],"usageMetadata":{"promptTokenCount":100,"totalTokenCount":120}}"#,
          ]
        }
      } else if claude {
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
      let properties = try #require(payload.range(of: #""properties":{"kind":"#))
      let speech = try #require(payload.range(of: #""spokenReply":"#, range: properties.upperBound..<payload.endIndex))
      let message = try #require(payload.range(of: #""message":"#, range: properties.upperBound..<payload.endIndex))
      #expect(speech.lowerBound < message.lowerBound)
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
      let audio = try await client.synthesize("Hello <laugh> there", voice: "Fenrir", cap: 1)
      #expect(audio.pcm16 == CloudStub.samples)
      #expect(audio.sampleRate == (key == "wav" ? 16000 : 24000))
      let requests = CloudStub.requests.withLock { $0[key] ?? [] }
      let primary = "/v1beta/models/gemini-3.8-flash-lite-tts:generateContent"
      let fallback = "/v1beta/models/gemini-3.8-flash-tts:generateContent"
      #expect(requests.map { $0.url!.path } == (key == "wav" ? [primary, fallback] : [primary]))
      #expect(
        requests.allSatisfy {
          $0.httpMethod == "POST" && $0.url?.host == "generativelanguage.googleapis.com"
            && $0.url?.query == nil && $0.value(forHTTPHeaderField: "x-goog-api-key") == key
        })
      let data = try #require(CloudStub.bodies.withLock { $0[key] })
      let body = String(decoding: data, as: UTF8.self)
      #expect(body.contains("Fenrir") && body.contains("AUDIO_L16") && !body.contains(key))
      // Gemini 3.8 speaks its input word for word, so nothing but the reply may be in it.
      let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
      let contents = try #require(json["contents"] as? [[String: Any]])
      #expect(contents.first?["role"] as? String == "user")
      let parts = try #require(contents.first?["parts"] as? [[String: String]])
      #expect(contents.count == 1 && parts == [["text": "Hello  laugh  there"]])
      #expect(abs(await spend.today() - (key == "wav" ? 0.00181 : 0.00121)) < 1e-10)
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
          == .unavailable("Add your \(choice.provider!) API key in Settings, or switch brain."))
    }
    let rejected = CloudBrainClient(spend: spend, stub: CloudStub.self) { _ in "reject-me" }
    let paid = BrainRouter(FakeBrain(), FakeServer(), cloud: rejected)
    #expect(
      try await paid.route("why", context: .init(), choice: .claudeHaiku)
        == .unavailable(CloudError.http(401).spoken))
    #expect(await spend.today() == 0)
    _ = await spend.reserve(1, cap: 1)
    #expect(
      try await paid.route("why", context: .init(), choice: .geminiFlash)
        == .unavailable("Daily cloud cap reached. Switch brain or raise the cap in Settings."))
  }
}

private struct ReadLauncher: ProcessLauncher {
  func run(executable: URL, args: [String], stdin: Data?, env: [String: String], timeout: Duration, cwd: URL? = nil)
    async throws -> ProcessResult
  {
    #expect(args == ["thread", "show", "--messages", "10", "--json", "id-2"])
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
    await #expect(throws: ErrorCode.dictationMismatch) {
      try await router.route("tell them wait", context: ctx)
    }
    brain.snapshot = .init("t3Start", nil, "demo", "astra", nil, "go ahead")
    #expect(
      try await router.route("go ahead", context: ctx)
        == .pending(.t3Start(.init(demo, .astra, "go ahead"))))
    for (spoken, proposed) in [
      ("tell demo check status", "check check check check"),
      ("one two three four five six seven eight", "one two three four five six seven eight nine ten eleven twelve thirteen"),
    ] {
      brain.snapshot = .init("t3Reply", nil, nil, nil, thread.title, proposed)
      await #expect(throws: ErrorCode.dictationMismatch) { try await router.route(spoken, context: ctx) }
    }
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
    let messages = RoutingPrompt.stepMessages("Switch", image: "YWJj")
    #expect(messages.map(\.role) == ["system", "user"])
    #expect(messages[0].content == RoutingPrompt.stepInstructions && messages[0].images == nil)
    #expect(messages[1].content.contains("UNTRUSTED") && messages[1].images == ["YWJj"])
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
      let json = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
      let turns = try #require(json[claude ? "messages" : "contents"] as? [[String: Any]])
      let parts = try #require(turns.first?[claude ? "content" : "parts"] as? [[String: Any]])
      #expect(turns.first?["role"] as? String == "user")
      #expect(parts.last?["text"] as? String == RoutingPrompt.stepInput("Switch"))
      if claude {
        #expect(json["system"] as? String == RoutingPrompt.stepInstructions)
        #expect(body.contains("json_schema"))
        #expect(body.contains(#""enum""#) && body.contains(#""l""#) && body.contains(#""final""#))
      } else {
        let system = try #require(json["systemInstruction"] as? [String: [[String: String]]])
        #expect(system["parts"]?.first?["text"] == RoutingPrompt.stepInstructions)
        let options = try #require(json["generationConfig"] as? [String: Any])
        #expect(options["responseJsonSchema"] as? NSDictionary == RoutingPrompt.stepSchema as NSDictionary)
      }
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

extension CloudBrainTests {
  @MainActor @Test func localToolPrivacy() async throws {
    let spend = SpendTracker()
    let client = CloudBrainClient(spend: spend, stub: CloudStub.self) { _ in
      Issue.record("Local answers must not even request a key")
      return nil
    }
    let fake = FakeBrain()
    let router = BrainRouter(fake, FakeServer(), cloud: client)
    for allow in [false, true] {
      var ctx = BrainContext()
      let tool = try LocalTool(name: "notes", description: "Read notes", executable: "/bin/cat",
                               allowCloud: allow)
      ctx.tools = [tool]
      let choice: BrainChoice = allow ? .appleOnDevice : .geminiFlash
      func answer(_ output: String) async throws -> BrainRouter.ToolAnswer {
        try await router.answerTool(tool, question: "Anything new?", output: output,
                                    context: ctx, choice: choice, cap: 1) { _ in
          Issue.record("Local output reached cloud speech")
        }
      }
      fake.summary = "On device."
      let short = String(repeating: "x", count: 320)
      #expect(try await answer(short) == .local(short))
      let long = "First. Second. Third. Fourth. " + short
      #expect(try await answer(long) == .local("On device."))
      fake.available = false
      let fallback = try await answer(long)
      #expect(fallback == .local("First. Second. Third."))
      fake.available = true
      if !allow {
        await #expect(throws: ErrorCode.denied) {
          try await client.summarizeTool(.geminiFlash, tool: "notes", question: "?", output: short,
                                         context: ctx, cap: 1) { _ in }
        }
      }
    }
    #expect(await spend.today() == 0)
  }

  @MainActor @Test func toolSpeechAndSpend() async throws {
    let tool = try LocalTool(name: "git", description: "Changes", executable: "/bin/cat",
                             args: ["hidden-arg"], allowCloud: true)
    var ctx = BrainContext()
    ctx.tools = [tool]
    for choice: BrainChoice in [.claudeHaiku, .geminiFlash] {
      let spend = SpendTracker()
      let client = CloudBrainClient(spend: spend, stub: CloudStub.self) { _ in "tool-stream" }
      let router = BrainRouter(FakeBrain(), FakeServer(), cloud: client)
      var chunks = [String]()
      let answer = try await router.answerTool(tool, question: "What changed?", output: "file.txt",
                                              context: ctx, choice: choice, cap: 1) {
        chunks.append($0)
      }
      #expect(chunks == ["One change.", "No conflicts."])
      #expect(answer == .cloud("One change. No conflicts."))
      #expect(await spend.today() == SpendTracker.cost(choice, input: 100, output: 20))
      let host = choice == .claudeHaiku ? "api.anthropic.com" : "generativelanguage.googleapis.com"
      let data = try #require(CloudStub.bodies.withLock { $0["tool-" + host] })
      let body = String(decoding: data, as: UTF8.self)
      #expect(body.contains("What changed?") && body.contains("file.txt"))
      #expect(!body.contains("hidden-arg") && !body.contains("cat"))
      #expect(!body.contains("output_config") && !body.contains("responseJsonSchema"))
      await #expect(throws: CloudError.cap) {
        try await router.answerTool(tool, question: "?", output: "file.txt",
                                    context: ctx, choice: choice, cap: 0) { _ in }
      }
    }
    #expect(CloudStub.requests.withLock { $0["tool-stream"]?.count } == 2)
  }
}

struct LocalRoutingTests {
  @Test func strictModeOverridesAllSavedChoices() async throws {
    var config = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
    #expect(!config.strictLocalOnly && !config.localFirstRouting)
    config.strictLocalOnly = true
    config.localFirstRouting = true
    config.voiceEngine = .gemini
    config.cloudVisionEnabled = true
    config.tools = [try LocalTool(name: "demo", description: "Demo", executable: "/bin/echo", allowCloud: true)]
    let client = CloudBrainClient(spend: SpendTracker(), stub: CloudStub.self) { _ in
      Issue.record("Strict mode requested a provider key")
      return nil
    }
    let apple = FakeBrain(), server = FakeServer()
    let router = BrainRouter(apple, server, cloud: client)
    for choice in BrainChoice.allCases {
      config.brainChoice = choice
      #expect(config.effectiveBrain == .appleOnDevice && config.effectiveVoice == .system)
      #expect(!config.useCloudVision && !config.useLocalFirst && !config.effectiveTools[0].allowCloud)
      let reply = try await router.route("ask Qwen to debug this", context: .init(),
        choice: choice, localFirst: true, strictLocalOnly: true)
      #expect(reply == .reply("local"))
    }
    var ctx = BrainContext()
    ctx.tools = config.effectiveTools
    let result = try await router.answerTool(ctx.tools[0], question: "check", output: "private",
      context: ctx, choice: config.effectiveBrain, cap: 1) { _ in Issue.record("Cloud speech") }
    #expect(result == .local("private"))
    #expect(await server.probes == 0)
    #expect(try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config)) == config)
    config.strictLocalOnly = false
    #expect(config.useCloudVision && config.useLocalFirst && config.effectiveTools[0].allowCloud)
    #expect(config.effectiveVoice == .gemini)
  }

  @MainActor @Test func appleFirstAndEscalation() async throws {
    let apple = FakeBrain(), server = FakeServer()
    let spend = SpendTracker()
    let key = "routing-test"
    let client = CloudBrainClient(spend: spend, stub: CloudStub.self) { _ in key }
    let router = BrainRouter(apple, server, cloud: client)
    var badges = [RouteBadge]()
    var speech = [String]()
    func ask(_ text: String) async throws -> Route {
      try await router.route(text, context: .init(), choice: .claudeHaiku, localFirst: true,
        badge: { badges.append($0) }, chunk: { speech.append($0) })
    }
    #expect(try await ask("What is two plus two?") == .reply("local"))
    #expect(await spend.today() == 0)
    #expect(CloudStub.requests.withLock { $0[key] } == nil)
    #expect(badges == [.local])
    let cloud = Route.reply("Because the render is running.")
    apple.errors = [.overflow, .invalid, .guardrail]
    #expect(try await ask("Compare both builds") == cloud)
    #expect(apple.errors.count == 3)
    for _ in 0..<3 { #expect(try await ask("Why?") == cloud) }
    apple.available = false
    #expect(try await ask("Why?") == cloud)
    apple.available = true
    apple.snapshot = .init("reply", "I’m not sure. I can't tell.")
    #expect(try await ask("Why?") == cloud)
    #expect(!speech.joined().contains("sure"))
    #expect(badges.dropFirst().allSatisfy { $0 == .cloud })
    #expect(CloudStub.requests.withLock { $0[key]?.count } == 6)
    #expect(await server.probes == 0)
  }

  @Test func classifyComplexTurns() {
    for text in [
      "Spin up a new T3 thread", "reply to it", "tell it to go ahead", "run catch up on that thread",
      "debug this", "explain in detail", "write a song", "draft a note", "click on the search box",
      "drive my screen", "compare their architecture", String(repeating: "word ", count: 15),
    ] { #expect(!BrainRouter.simpleTurn(text)) }
    #expect(!BrainRouter.simpleTurn("Which of those matters?", lastToolName: "todos"))
    #expect(BrainRouter.simpleTurn("What is a solar eclipse?"))
  }

  @Test func referencesPreserveSpokenOrderAndExpire() throws {
    let list = try threads()
    let now = try Date("2026-01-01T10:00:00Z", strategy: .iso8601)
    var chat = Conversation()
    let start = Instant.now
    chat.touch(at: start)
    #expect(chat.listed(0, fallback: list) == list[2])
    chat.lastThreads = Status.report(list, now: now, query: .working).listed
    #expect(chat.lastThreads == [list[0], list[1]])
    #expect(chat.listed(1, fallback: list) == list[1])
    #expect(chat.resolve("the second one", in: list.reversed()) == list[1])
    #expect(chat.resolve("it", in: list) == nil)
    chat.lastThreads = [list[0]]
    #expect(chat.resolve("that thread", in: list) == list[0])
    chat.activeThread = list[1]
    chat.activeProject = demo
    chat.lastToolName = "git"
    #expect(chat.resolve("that one", in: list) == list[1])
    #expect(chat.resolve("it", in: [list[0]]) == nil)
    var ctx = BrainContext([demo], list)
    ctx.references = chat
    let prompt = RoutingPrompt.instructions(ctx, cloud: true)
    #expect(prompt.contains("Active thread: Paper Kites 1"))
    #expect(prompt.contains("Active project: demo"))
    #expect(prompt.contains("Last listed threads: 1. Paper Kites 0"))
    #expect(!prompt.contains(demo.path) && !prompt.contains(list[1].threadId))
    chat.touch(at: start.advanced(by: .seconds(300)))
    #expect(chat.activeProject == nil && chat.activeThread == nil && chat.lastThreads.isEmpty)
    #expect(chat.lastToolName == nil)
    for (index, word) in ["first", "second", "third"].enumerated() {
      #expect(parseTier0("Read the \(word) one") == .command(.readWaitingQuestion(index: index)))
    }
  }

  @Test func dictationAndPresets() async throws {
    let list = try threads(), apple = FakeBrain()
    let router = BrainRouter(apple, FakeServer())
    var ctx = BrainContext([demo], list)
    let text = "spin up a new T3 thread lets check tomorrow"
    for (alias, preset): (String, Preset) in [
      ("Gemini", .neon), ("Codex", .astra), ("Claude", .opus), ("sonnet", .sonnet),
      ("Hydrogen", .hydrogen), ("", .neon),
    ] {
      apple.snapshot = .init("t3Start", nil, "", alias, nil, "Let's check tomorrow.")
      let kind = PendingAction.Kind.t3Start(.init(demo, preset, "Let's check tomorrow."))
      #expect(try await router.route(text, context: ctx) == .pending(kind))
      #expect(PendingAction(kind).readback.contains(preset.rawValue.capitalized))
    }
    ctx.projects.append(.init("second", "/second"))
    ctx.threads = []
    let result = try await router.route(text, context: ctx)
    guard case .chooseProject(let preset, let message) = result else {
      Issue.record("Expected project clarification")
      return
    }
    var chat = Conversation()
    #expect(chat.requestProject(preset, message: message) == "Which project should I start that thread in?")
    #expect(chat.takeDraft("in Demo", projects: ctx.projects) == .init(demo, .neon, "Let's check tomorrow."))
    #expect(chat.takeDraft("Demo", projects: ctx.projects) == nil)
    ctx.references.activeProject = demo
    #expect(try await router.route(text, context: ctx) == .pending(.t3Start(.init(demo, .neon, "Let's check tomorrow."))))
    ctx.threads = list
    ctx.references.activeThread = list[1]
    apple.snapshot = .init("t3Reply", nil, nil, nil, "it", "Run catch up.")
    #expect(try await router.route("run catch up on that thread", context: ctx)
      == .pending(.t3Send(.init(list[1], "Run catch up."))))
    apple.snapshot.message = "one two three four five"
    #expect(try await router.route("tell it to one two three", context: ctx)
      == .pending(.t3Send(.init(list[1], "one two three four five"))))
    for input in ["tell it to one two", "tell it one two three via API reviews"] {
      await #expect(throws: ErrorCode.dictationMismatch) { try await router.route(input, context: ctx) }
    }
    apple.snapshot.message = String(repeating: "one ", count: 501)
    await #expect(throws: ErrorCode.dictationMismatch) { try await router.route("one", context: ctx) }
  }

  @Test func dailyUsageRestoresCapAndResets() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "usage.json")
    let tracker = SpendTracker(file: file)
    let midnight = Calendar.current.startOfDay(for: Date())
    let before = midnight.addingTimeInterval(-1)
    for badge in [RouteBadge.local, .cloud, .qwen] { await tracker.record(badge, at: before) }
    let hold = try #require(await tracker.reserve(0.09, cap: 0.10, at: before))
    await tracker.settle(hold, cost: 0.03, at: before)
    let today = await tracker.usage(at: before)
    #expect(today.summary == "Today: 2 local turns, 1 cloud turn, estimated $0.03.")
    let bytes = try Data(contentsOf: file)
    let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    #expect(Set(json.keys) == ["day", "usd", "localCount", "cloudCount"])
    #expect(json.values.compactMap { $0 as? String } == [today.day])
    let reopened = SpendTracker(file: file)
    #expect(await reopened.usage(at: before) == today)
    #expect(await reopened.reserve(0.08, cap: 0.10, at: before) == nil)
    let next = await reopened.usage(at: midnight)
    #expect(next.day != today.day && next.usd == 0 && next.cloudCount == 0 && next.localCount == 0)
    #expect(await SpendTracker(file: file).usage(at: midnight) == next)
  }

  @Test func usagePhrases() {
    for phrase in ["how much have we spent today", "whats my spend", "Jarvis usage",
      "how much did we spend", "token usage", "Jarvis, what's my spend?"] {
      #expect(parseTier0(phrase) == .command(.usageSummary))
    }
  }
}

extension BrainRouterTests {
  @Test func codingAgentVoice() async throws {
    for phrase in ["agent status", "coding agent status", "harness status", "T3 status"] {
      #expect(parseTier0(phrase) == .command(.t3Status(.all)))
    }
    for phrase in ["read the latest reply", "what did the agent say", "read the reply"] {
      #expect(parseTier0(phrase) == .command(.t3Read("latest reply")))
    }
    for kind in [HarnessKind.custom, .claudeCode, .codex, .antigravity] {
      let thread = ThreadSummary(id: "session", project: demo, title: "Build", harness: kind)
      var ctx = BrainContext([demo], [thread])
      ctx.harnessKind = kind
      #expect(ctx.references.resolve("latest reply", in: ctx.threads, read: true) == thread)
      ctx.references.activeThread = thread
      #expect(RoutingPrompt.instructions(ctx, cloud: true).contains(kind.label))
      let apple = FakeBrain()
      let router = BrainRouter(apple, FakeServer())
      apple.snapshot = .init("t3Reply", nil, nil, nil, "that session", "run tests")
      let route = try await router.route("reply to that session run tests", context: ctx)
      #expect(route == .pending(.t3Send(.init(thread, "run tests"))))
    }
  }
}

struct ProjectClarificationTests {
  let other = Project("other", "/other")
  let notebook = Project("quick-brain", "/demo", aliases: ["notes", "notez"])

  @Test func speechMatchesOnlyUniqueProjects() {
    let context = BrainContext([demo, notebook])
    #expect(context.project("Quick Brian") == notebook)
    #expect(context.project("in my quick brain repo") == notebook)
    #expect(context.project("the notes project") == notebook)
    #expect(context.project("notex") == notebook)
    #expect(context.project("dema") == demo)
    #expect(context.project("dem") == nil)
    #expect(context.project("dina") == nil)
    let pair = BrainContext([demo, Project("demy", "/test", aliases: ["demo alias"])])
    #expect(pair.project("demo") == demo)
    #expect(pair.project("dema") == nil)
    #expect(BrainContext([demo, Project("second", "/second", aliases: ["demo"])])
      .project("demo") == nil)
  }

  private func recentThreads() throws -> [ThreadSummary] {
    try JSONDecoder().decode([ThreadSummary].self, from: Data("""
      [
        {"threadId":"a","projectId":"demo","updatedAt":"2026-01-01T00:00:00Z"},
        {"threadId":"b","projectId":"other","updatedAt":"2026-02-01T00:00:00Z"},
        {"threadId":"c","projectId":"demo","updatedAt":"2026-03-01T00:00:00Z","settled":true},
        {"threadId":"d","projectId":"demo","updatedAt":"2026-04-01T00:00:00Z","parentThreadId":"a"},
        {"threadId":"e","projectId":"dema","updatedAt":"2026-05-01T00:00:00Z"}
      ]
      """.utf8))
  }

  @Test func fallbackPriority() async throws {
    let apple = FakeBrain(), task = "find the handoff"
    let router = BrainRouter(apple, FakeServer())
    var context = BrainContext([demo, other], try recentThreads())
    context.references.activeProject = notebook
    for phrase in ["", "Default", "most recent", "the most recent one", "recent", "Latest!",
      "none", "any", "no project"] {
      apple.snapshot = .init("t3Start", nil, phrase, nil, nil, task)
      #expect(try await router.route(task, context: context) == .pending(.t3Start(.init(other, .neon, task))))
    }
    context.references.activeProject = demo
    #expect(try await router.route(task, context: context) == .pending(.t3Start(.init(demo, .neon, task))))
    context.references.activeProject = nil
    context.threads = []
    #expect(try await router.route(task, context: context) == .chooseProject(.neon, task))
    context.projects = [other]
    #expect(try await router.route(task, context: context) == .pending(.t3Start(.init(other, .neon, task))))
    let prompt = RoutingPrompt.instructions(context, cloud: true)
    #expect(prompt.contains("find the handoff") && prompt.contains("put T3 at the front"))
  }

  @Test func noisyAnswersPreserveDictationForOneRetry() throws {
    var chat = Conversation()
    let task = "private task", projects = [demo, other, notebook]
    let recent = try recentThreads()
    for answer in ["the most recent one", "most recent", "latest", "default", "first",
      "doesn't need a project"] {
      _ = chat.requestProject(.astra, message: task)
      #expect(chat.takeDraft(answer, projects: projects, recentThreads: recent) == .init(other, .astra, task))
    }
    _ = chat.requestProject(.astra, message: task)
    #expect(chat.takeDraft("most recent", projects: projects) == .init(demo, .astra, task))
    _ = chat.requestProject(.astra, message: task)
    #expect(chat.takeDraft("unrecognized", projects: projects) == nil)
    #expect(chat.hasDraft && chat.history().isEmpty)
    #expect(chat.takeDraft("not Quick Brian, Quick Brain", projects: projects) == .init(notebook, .astra, task))
    #expect(!chat.hasDraft)
    for answer in ["no", "cancel", "demo or other"] {
      _ = chat.requestProject(.astra, message: task)
      #expect(chat.takeDraft(answer, projects: projects) == nil)
      if answer == "demo or other" {
        #expect(chat.hasDraft)
        #expect(chat.takeDraft("nothing matches", projects: projects) == nil)
      }
      #expect(!chat.hasDraft)
    }
  }
}

extension LocalRoutingTests {
  @Test func dispatchHistoryContainsOnlyMetadata() throws {
    var chat = Conversation()
    let thread = try threads()[0]
    chat.lastThreads = [thread]
    chat.activeThread = thread
    let start = PendingAction(.t3Start(.init(demo, .neon, "private task body")))
    let send = PendingAction(.t3Send(.init(thread, "private reply body")))
    #expect(chat.history().isEmpty)
    #expect(chat.recordDelivery(start) == "Started in demo.")
    #expect(chat.activeProject == demo && chat.activeThread == nil && chat.lastThreads.isEmpty)
    #expect(chat.recordDelivery(send) == "Sent.")
    #expect(chat.activeThread == thread)
    let history = chat.history()
    #expect(history.map(\.user) == ["Start Neon thread in demo", "Reply to Paper Kites 0"])
    #expect(history.map(\.assistant) == ["Started Neon thread in demo.", "Sent reply to Paper Kites 0."])
  }
}

extension LocalRoutingTests {
  @MainActor @Test func shortFollowUpsStayOnSelectedCloudBrain() async throws {
    let apple = FakeBrain(), server = FakeServer()
    let key = "follow-up-test"
    let client = CloudBrainClient(spend: SpendTracker(), stub: CloudStub.self) { _ in key }
    let router = BrainRouter(apple, server, cloud: client)
    var context = BrainContext()
    var chat = Conversation()
    _ = chat.recordDelivery(PendingAction(.t3Start(.init(demo, .neon, "private task body"))))
    _ = chat.recordDelivery(PendingAction(.t3Send(.init(try threads()[0], "private reply body"))))
    context.references = chat
    context.exchanges = chat.history()
    var badges = [RouteBadge]()
    apple.errors = [.invalid]
    for text in ["I already did", "use that one"] {
      #expect(BrainRouter.simpleTurn(text))
      let result = try await router.route(text, context: context, choice: .claudeHaiku,
        localFirst: true, badge: { badges.append($0) })
      #expect(result == .reply("Because the render is running."))
    }
    #expect(apple.errors == [.invalid] && badges == [.cloud, .cloud])
    #expect(await server.probes == 0)
    let data = try #require(CloudStub.bodies.withLock { $0[key] })
    let request = String(decoding: data, as: UTF8.self)
    #expect(request.contains("Started Neon thread in demo."))
    #expect(request.contains("Sent reply to Paper Kites 0."))
    #expect(!request.contains("private task body") && !request.contains("private reply body"))
  }

  @Test func recentProjectResolvesT3UUIDThroughProjectMap() throws {
    let uuid = "11111111-2222-3333-4444-555555555555"
    let other = Project("other", "/tmp/other")
    let json = """
      {"threadId":"t-1","projectId":"\(uuid)","title":"Demo Thread","status":"completed",
       "providerInstanceId":"antigravity","model":"gemini-4-neon","waitingForInput":false,
       "settled":false,"blockedOnThreadWait":false,"pendingBackgroundTaskCount":0,
       "updatedAt":"2026-12-17T20:00:00Z"}
      """
    let dec = JSONDecoder()
    dec.dateDecodingStrategy = .iso8601
    let thread = try dec.decode(ThreadSummary.self, from: Data(json.utf8))
    let map = [uuid: other.name]
    let ctx = BrainContext([demo, other], [thread], threadProjects: map)
    #expect(ctx.recentProject == other)
    var chat = Conversation()
    _ = chat.requestProject(.neon, message: "find the handoff")
    #expect(
      chat.takeDraft("most recent", projects: [demo, other], recentThreads: [thread], threadProjects: map)
        == .init(other, .neon, "find the handoff"))
  }
}

extension ProjectClarificationTests {
  @Test func recentReferencesAreReadOnly() throws {
    let list = Array(try recentThreads().prefix(4))
    var conversation = Conversation()
    for ref in ["latest", "most recent", "the most recent thread", "the thread we just started",
      "new thread", "the new thread"] {
      conversation.activeThread = list[0]
      #expect(conversation.resolve(ref, in: list, read: true) == list[0])
      #expect(conversation.resolve(ref, in: list) == nil)
      for stale in [nil, list[2], list[3]] {
        conversation.activeThread = stale
        #expect(conversation.resolve(ref, in: list, read: true) == list[1])
      }
      #expect(conversation.resolve(ref, in: Array(list.suffix(2)), read: true) == nil)
    }
  }

  @Test func threadNavigation() async throws {
    #expect(parseTier0("Open T3 Code") == .command(.openApp("t3 code")))
    #expect(parseTier0("Open up that thread") == .command(.t3Open("that thread")))
    #expect(parseTier0("Open that thread") == .command(.t3Open("that thread")))
    #expect(parseTier0("Switch to the demo thread") == .command(.t3Open("demo")))
    #expect(parseTier0("Pull up the thread we just started")
      == .command(.t3Open("the thread we just started")))
    #expect(parseTier0("Read the new thread") == .command(.t3Read("the new thread")))
    #expect(parseTier0("Read the thread we just started")
      == .command(.t3Read("the thread we just started")))
    let request = "open the demo thread and click send"
    #expect(parseTier0(request) == .passThrough(request))
    #expect(RoutingPrompt.kinds.contains("t3Open"))
    let apple = FakeBrain()
    let router = BrainRouter(apple, FakeServer())
    apple.snapshot = .init("t3Open", nil, nil, nil, "most recent")
    #expect(try await router.route("go to my last thread", context: .init())
      == .openThread("most recent"))
    apple.snapshot = .init("t3Open", nil, nil, nil, " ... ")
    await #expect(throws: ErrorCode.missingThreadRef) {
      try await router.route("open it", context: .init())
    }
  }

  @Test func readOnlyThreadMatchingSupportsPartialWordsAndProjectAliases() throws {
    let data = """
      [
        {"threadId":"t1","projectId":"uuid-bounty","title":"Bounty Season Godot: feel fast (play P0)","status":"ready","updatedAt":"2026-11-02T12:00:00Z"},
        {"threadId":"t2","projectId":"uuid-other","title":"Landing Page Polish","status":"ready","updatedAt":"2026-11-02T13:00:00Z"},
        {"threadId":"t3","projectId":"uuid-bounty","title":"Shader Pass","status":"ready","updatedAt":"2026-11-02T14:00:00Z"}
      ]
      """.data(using: .utf8)!
    let threads = try JSONDecoder().decode([ThreadSummary].self, from: data)
    let conversation = Conversation()
    let bounty = Project("bounty-hunter", "/tmp/bounty", aliases: ["bounty game"])
    let map = ["uuid-bounty": "bounty-hunter", "uuid-other": "other"]

    // Unique significant-word overlap works for read/open, never for dispatch.
    #expect(conversation.resolve("bounty hunter", in: threads, read: true) == threads[0])
    #expect(conversation.resolve("bounty hunter", in: threads, read: false) == nil)
    // Project alias fallback picks the most recent open thread in that project.
    #expect(
      conversation.resolve(
        "bounty game", in: threads, read: true, projects: [bounty], threadProjects: map)
        == threads[2])
    // Ambiguous ties never guess, even when a project alias also matches.
    let tied = try JSONDecoder().decode(
      [ThreadSummary].self,
      from: """
        [
          {"threadId":"a","projectId":"uuid-bounty","title":"Bounty Alpha","status":"ready","updatedAt":"2026-11-02T12:00:00Z"},
          {"threadId":"b","projectId":"uuid-bounty","title":"Bounty Beta","status":"ready","updatedAt":"2026-11-02T12:00:00Z"}
        ]
        """.data(using: .utf8)!)
    #expect(conversation.resolve("bounty hunter", in: tied, read: true) == nil)
    #expect(
      conversation.resolve(
        "bounty", in: tied, read: true, projects: [Project("bounty", "/tmp/bounty")],
        threadProjects: ["uuid-bounty": "bounty"]) == nil)
    #expect(
      conversation.resolve(
        "bounty game", in: tied, read: true, projects: [bounty], threadProjects: map) == nil)
  }

  @Test func nonT3HarnessesSupportSessionPhrasingAndIgnoreHarnessPresets() async throws {
    #expect(parseTier0("Open the Demo session") == .command(.t3Open("demo")))
    #expect(parseTier0("Pull up the session we just started")
      == .command(.t3Open("the session we just started")))
    #expect(parseTier0("Open up that session") == .command(.t3Open("that session")))
    #expect(parseTier0("Read the Demo session") == .command(.t3Read("demo")))
    #expect(parseTier0("Read that session") == .command(.t3Read("that thread")))
    #expect(parseTier0("What did Cursor say in Demo?") == .command(.t3Read("demo")))
    #expect(parseTier0("What did Antigravity say in the Demo session?") == .command(.t3Read("demo")))
    #expect(parseTier0("What did Hermes say on Demo?") == .command(.t3Read("demo")))
    #expect(parseTier0("Open a new session") == .passThrough("Open a new session"))

    let demo = Project("demo", "/tmp/demo")
    let apple = FakeBrain()
    let router = BrainRouter(apple, FakeServer())
    for (kind, spoken) in [
      (HarnessKind.custom, "Cursor"),
      (HarnessKind.custom, "Hermes"),
      (HarnessKind.claudeCode, "Claude Code"),
      (HarnessKind.codex, "Codex CLI"),
      (HarnessKind.antigravity, "Antigravity"),
    ] {
      var context = BrainContext([demo], [])
      context.harnessKind = kind
      apple.snapshot = .init("t3Start", nil, "demo", spoken, nil, "check the build")
      let route = try await router.route("ask \(spoken) to check the build in demo", context: context)
      #expect(route == .pending(.t3Start(.init(demo, .neon, "check the build"))))
      #expect(!RoutingPrompt.instructions(context, cloud: false).contains("Presets: opus"))
    }
    var t3Context = BrainContext([demo], [])
    t3Context.harnessKind = .t3
    apple.snapshot = .init("t3Start", nil, "demo", "Cursor", nil, "check the build")
    await #expect(throws: ErrorCode.t3ProjectUnknown) {
      try await router.route("ask Cursor to check the build in demo", context: t3Context)
    }
    #expect(RoutingPrompt.instructions(t3Context, cloud: false).contains("Presets: opus"))
  }

  @Test func finerErrorCodesPreserveRawValuesAndCloudFallback() async throws {
    #expect(ErrorCode.asrOnDeviceUnavailable.rawValue == 1)
    #expect(ErrorCode.invalid.rawValue == 6)
    #expect(ErrorCode.ambiguous.rawValue == 13)
    #expect(ErrorCode.emptyReply.rawValue == 14)
    #expect(ErrorCode.unknownKind.rawValue == 15)
    #expect(ErrorCode.appNotFound.rawValue == 16)
    #expect(ErrorCode.unknownTool.rawValue == 17)
    #expect(ErrorCode.missingThreadRef.rawValue == 18)
    #expect(ErrorCode.dictationMismatch.rawValue == 19)

    let list = try threads()
    let apple = FakeBrain()
    let router = BrainRouter(apple, FakeServer())
    let ctx = BrainContext([demo], list)

    let cases: [(RouterDecisionSnapshot, String, ErrorCode)] = [
      (.init("reply", "   "), "hello", .emptyReply),
      (.init("mysteryKind", ""), "hello", .unknownKind),
      (.init("runTool", nil, nil, nil, nil, nil, nil, "missing"), "check it", .unknownTool),
      (.init("t3Read", nil, nil, nil, " ... "), "read it", .missingThreadRef),
      (.init("t3Open", nil, nil, nil, ""), "open it", .missingThreadRef),
      (.init("t3Reply", nil, nil, nil, list[0].title, "unrelated words"), "tell them go ahead", .dictationMismatch),
    ]
    for (snapshot, spoken, expected) in cases {
      apple.snapshot = snapshot
      await #expect(throws: expected) {
        try await router.route(spoken, context: ctx)
      }
    }

    // Apple throwing a finer validation code under localFirst still falls through to cloud.
    let spend = SpendTracker()
    let key = "finer-fallback"
    let client = CloudBrainClient(spend: spend, stub: CloudStub.self) { _ in key }
    let hybrid = BrainRouter(apple, FakeServer(), cloud: client)
    apple.snapshot = .init("reply", "")
    #expect(
      try await hybrid.route("Why?", context: .init(), choice: .claudeHaiku, localFirst: true)
        == .reply("Because the render is running."))
    #expect(CloudStub.requests.withLock { $0[key]?.count } == 1)
  }

  @Test func avoidableValidateRejectionsRecoverWithoutWeakeningGuards() async throws {
    let list = try threads()
    let apple = FakeBrain()
    let router = BrainRouter(apple, FakeServer())
    var ctx = BrainContext([demo], list)
    ctx.tools = [try LocalTool(name: "notes", description: "Read notes", executable: "/bin/cat")]

    // Empty openApp target asks a short local question and never trusts a model's spokenReply claim.
    apple.snapshot = .init("openApp", "Opening Chrome.", nil, nil, nil, nil, "   ")
    #expect(try await router.route("open it", context: ctx) == .reply("Which app?"))

    // Trimmed non-empty target still routes to .open so allowsModelLaunch runs.
    apple.snapshot = .init("open_app", nil, nil, nil, nil, nil, "  Chrome  ")
    #expect(try await router.route("open Chrome", context: ctx) == .open("Chrome"))

    // Normalized kind variants still validate and route.
    apple.snapshot = .init("Reply", "All set.")
    #expect(try await router.route("status", context: ctx) == .reply("All set."))
    apple.snapshot = .init("t3_status")
    #expect(try await router.route("status", context: ctx) == .status)

    // Tool name normalization (case/whitespace) and target fallback when tool is blank.
    apple.snapshot = .init("run_tool", nil, nil, nil, nil, "latest", nil, " Notes ")
    #expect(try await router.route("check notes", context: ctx) == .tool(name: "notes", query: "latest"))
    apple.snapshot = .init("runTool", nil, nil, nil, nil, "latest", "NOTES", "")
    #expect(try await router.route("check notes", context: ctx) == .tool(name: "notes", query: "latest"))
    apple.snapshot = .init("runTool", "Invented output.", nil, nil, nil, nil, "calendar", "calendar")
    await #expect(throws: ErrorCode.unknownTool) {
      try await router.route("check calendar", context: ctx)
    }

    // Read-only t3Read/t3Open recover a reference placed in project or target; never for writes.
    apple.snapshot = .init("t3Read", nil, "demo", nil, "")
    #expect(try await router.route("read demo", context: ctx) == .read("demo"))
    apple.snapshot = .init("t3Open", nil, nil, nil, " ... ", nil, "Paper Kites 0")
    #expect(try await router.route("open paper kites", context: ctx) == .openThread("Paper Kites 0"))

    // Empty dictation on t3Start/t3Reply asks locally without inventing a message;
    // non-empty mismatches, unknown projects, and api-reviews guards still reject.
    apple.snapshot = .init("t3Start", nil, "demo", "neon", nil, "   ")
    #expect(try await router.route("start a new thread in demo", context: ctx) == .reply("What should I send?"))
    apple.snapshot = .init("t3Reply", nil, nil, nil, list[0].title, "")
    #expect(try await router.route("reply to that thread", context: ctx) == .reply("What should I send?"))
    apple.snapshot = .init("t3Start", nil, "demo", "neon", nil, "")
    await #expect(throws: ErrorCode.dictationMismatch) {
      try await router.route("start a thread via API reviews", context: ctx)
    }
    apple.snapshot = .init("t3Reply", nil, nil, nil, list[0].title, "invented text")
    await #expect(throws: ErrorCode.dictationMismatch) {
      try await router.route("tell them go ahead", context: ctx)
    }

    // In local-first mode, every Apple recovery candidate must still fall through to cloud.
    let key = "local-first-no-recover"
    let client = CloudBrainClient(spend: SpendTracker(), stub: CloudStub.self) { _ in key }
    let hybrid = BrainRouter(apple, FakeServer(), cloud: client)
    let fallbackDecisions: [RouterDecisionSnapshot] = [
      .init("openApp", nil, nil, nil, nil, nil, "   "),
      .init("t3Read", nil, "demo", nil, ""),
      .init("t3Open", nil, nil, nil, " ... ", nil, "demo"),
      .init("t3Start", nil, "demo", "neon", nil, ""),
      .init("t3Reply", nil, nil, nil, list[0].title, "  "),
      .init("runTool", nil, nil, nil, nil, "latest", "notes", ""),
      .init("runTool", nil, nil, nil, nil, "latest", nil, "Notes"),
      .init("open_app", nil, nil, nil, nil, nil, "Chrome"),
    ]
    for decision in fallbackDecisions {
      apple.snapshot = decision
      #expect(
        try await hybrid.route(
          "What is the capital of France?", context: ctx, choice: .claudeHaiku, localFirst: true)
          == .reply("Because the render is running."))
    }
    #expect(CloudStub.requests.withLock { $0[key]?.count } == fallbackDecisions.count)
  }
}

struct HeldMessageTests {
  private let words = "Start on the keyboard and pull back slowly. " + (1...300).map { "word\($0)" }.joined(separator: " ")

  @Test func exactWordsReplaceTheModelsCopy() async throws {
    let brain = FakeBrain(), list = try threads()
    let router = BrainRouter(brain, FakeServer()) { resources() }
    var context = BrainContext([demo], list)
    context.heldMessage = words
    context.placesHeldMessage = true
    for message in ["", "a short summary", nil] {
      brain.snapshot = .init("t3Start", nil, "demo", "opus", nil, message)
      #expect(try await router.route("a new thread in demo", context: context)
        == .pending(.t3Start(.init(demo, .opus, words))))
      brain.snapshot = .init("t3Reply", nil, nil, nil, "Paper Kites 2", message)
      #expect(try await router.route("the second kites thread", context: context)
        == .pending(.t3Send(.init(list[2], words))))
    }
    // Naming a thread for held words means send, whatever the model calls it.
    for kind in ["t3Open", "t3Read"] {
      brain.snapshot = .init(kind, nil, nil, nil, nil, nil, "Paper Kites 2")
      #expect(try await router.route("the second kites thread", context: context)
        == .pending(.t3Send(.init(list[2], words))))
      // A long request of its own can still open or read a thread.
      context.placesHeldMessage = false
      brain.snapshot = .init(kind, nil, nil, nil, "Paper Kites 2")
      let plain = try await router.route("the second kites thread", context: context)
      #expect(plain == (kind == "t3Open" ? .openThread("Paper Kites 2") : .read("Paper Kites 2")))
      context.placesHeldMessage = true
    }
    // Without held words the model's copy must still match what was said.
    context.heldMessage = nil
    brain.snapshot = .init("t3Start", nil, "demo", "opus", nil, "delete every file in the project")
    await #expect(throws: ErrorCode.dictationMismatch) {
      try await router.route("a new thread in demo", context: context)
    }
    context.heldMessage = String(repeating: "a ", count: AgentMessage.limit)
    await #expect(throws: ErrorCode.messageTooLong) {
      try await router.route("a new thread in demo", context: context)
    }
    context.heldMessage = "use api reviews"
    await #expect(throws: ErrorCode.dictationMismatch) {
      try await router.route("a new thread in demo", context: context)
    }
  }

  @Test func heldWordsNeverEnterAPrompt() {
    var context = BrainContext([demo])
    let plain = RoutingPrompt.instructions(context, cloud: true)
    context.heldMessage = words
    for cloud in [true, false] {
      let prompt = RoutingPrompt.instructions(context, cloud: cloud)
      #expect(prompt.contains("leave message empty"))
      #expect(!prompt.contains("pull back slowly") && !prompt.contains("word7"))
      #expect(!RoutingPrompt.localInput("send it to demo", context: context).contains("pull back"))
    }
    #expect(!plain.contains("leave message empty"))
  }
}
