import Foundation
import JarvisCore

public enum CloudError: Error, Equatable {
  case cap
  case missing(String)
  case http(Int)
  case unavailable

  public var spoken: String {
    switch self {
    case .cap: "Daily cloud cap reached. Switch brain or raise the cap in Settings."
    case .missing(let provider): "Add your \(provider) API key in Settings, or switch brain."
    case .http(let code): "Cloud API returned HTTP \(code). Check model or key in Settings."
    case .unavailable: "The cloud request failed. Try again or switch brain in Settings."
    }
  }
}

public final class CloudBrainClient: Sendable {
  private let session: URLSession
  private let key: @Sendable (BrainChoice) -> String?
  private let spend: SpendTracker
  private let maxOutput = 1024

  public convenience init(spend: SpendTracker = SpendTracker()) {
    self.init(spend: spend, stub: nil, key: KeychainStore.key)
  }
  init(
    spend: SpendTracker, stub: URLProtocol.Type?, key: @escaping @Sendable (BrainChoice) -> String?
  ) {
    self.spend = spend
    self.key = key
    let cfg = URLSessionConfiguration.ephemeral
    cfg.urlCache = nil
    cfg.httpCookieStorage = nil
    cfg.urlCredentialStorage = nil
    cfg.httpShouldSetCookies = false
    cfg.timeoutIntervalForResource = 35
    if let stub { cfg.protocolClasses = [stub] }
    session = URLSession(configuration: cfg, delegate: NoRedirect(), delegateQueue: nil)
  }
  deinit { session.invalidateAndCancel() }

  private static let releaseAPI = "https://api.github.com/repos/Nick-Did-It/jarvis/releases/latest"
  public static let releasesPageURL = URL(string: "https://github.com/Nick-Did-It/jarvis/releases/latest")!

  static func validate(_ raw: String) throws -> URL {
    if raw == releaseAPI, let url = URL(string: raw) { return url }
    guard let u = URLComponents(string: raw), u.scheme == "https",
      ["api.anthropic.com", "generativelanguage.googleapis.com"].contains(u.percentEncodedHost),
      u.user == nil, u.password == nil, u.port == nil, u.fragment == nil,
      u.percentEncodedQuery == nil
        || (u.percentEncodedHost == "generativelanguage.googleapis.com"
          && u.percentEncodedPath == "/v1beta/models/gemini-3.5-flash-lite:streamGenerateContent"
          && u.percentEncodedQuery == "alt=sse"),
      let url = u.url
    else { throw ErrorCode.denied }
    return url
  }

  public func checkForUpdate(currentVersion: AppVersion) async throws -> UpdateStatus {
    struct Release: Decodable { let tag_name: String }
    var req = URLRequest(url: try Self.validate(Self.releaseAPI), timeoutInterval: 10)
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    req.setValue("Jarvis/\(currentVersion)", forHTTPHeaderField: "User-Agent")
    try Task.checkCancellation()
    let (bytes, response) = try await session.bytes(for: req)
    defer { bytes.task.cancel() }
    guard let http = response as? HTTPURLResponse, http.url == req.url else {
      throw CloudError.unavailable
    }
    if http.statusCode == 404 { return .noRelease }
    guard http.statusCode == 200 else { throw CloudError.http(http.statusCode) }
    let limit = 64 * 1024
    guard response.expectedContentLength <= limit else { throw CloudError.unavailable }
    var data = Data()
    for try await byte in bytes {
      try Task.checkCancellation()
      guard data.count < limit else { throw CloudError.unavailable }
      data.append(byte)
    }
    try Task.checkCancellation()
    guard let release = try? JSONDecoder().decode(Release.self, from: data),
      let latest = AppVersion(release.tag_name)
    else { throw CloudError.unavailable }
    return latest > currentVersion ? .available(latest) : .upToDate
  }

  private func request(
    _ choice: BrainChoice, key: String, text: String, context: BrainContext,
    instructions: String? = nil
  )
    throws -> URLRequest
  {
    let system = instructions ?? RoutingPrompt.instructions(context, cloud: true, transcript: text)
    let turns =
      context.exchanges.flatMap { [(true, $0.user), (false, $0.assistant)] } + [(true, text)]
    var req: URLRequest
    var body: [String: Any]
    switch choice {
    case .claudeHaiku:
      req = URLRequest(url: try Self.validate("https://api.anthropic.com/v1/messages"))
      req.setValue(key, forHTTPHeaderField: "x-api-key")
      req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
      body = [
        "model": "claude-haiku-5-5", "max_tokens": maxOutput, "system": system, "stream": true,
        "messages": turns.map { ["role": $0.0 ? "user" : "assistant", "content": $0.1] },
      ]
      if instructions == nil {
        body["output_config"] = ["format": ["type": "json_schema", "schema": RoutingPrompt.schema]]
      }
    case .geminiFlash:
      req = URLRequest(
        url: try Self.validate(
          "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:streamGenerateContent?alt=sse"
        ))
      req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
      body = [
        "systemInstruction": ["parts": [["text": system]]],
        "contents": turns.map {
          ["role": $0.0 ? "user" : "model", "parts": [["text": $0.1]]] as [String: Any]
        },
        "generationConfig": ["maxOutputTokens": maxOutput],
      ]
      if instructions == nil {
        body["generationConfig"] = [
          "responseMimeType": "application/json", "maxOutputTokens": maxOutput,
          "responseJsonSchema": RoutingPrompt.schema,
        ] as [String: Any]
      }
    default: throw ErrorCode.denied
    }
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try instructions == nil
      ? RoutingPrompt.encodeRequest(body) : JSONSerialization.data(withJSONObject: body)
    return req
  }

  func decide(
    _ choice: BrainChoice, text: String, context: BrainContext, cap: Double,
    delta: @MainActor @Sendable (String) -> Void = { _ in }
  ) async throws
    -> RouterDecisionSnapshot
  {
    let (reply, credential) = try await complete(choice, text: text, context: context, cap: cap, delta: delta)
    guard let decision = try? JSONDecoder().decode(RouterDecisionSnapshot.self, from: Data(reply.utf8)),
      decision.spokenReply?.contains(credential) != true
    else { throw CloudError.unavailable }
    return decision
  }

  public func summarizeTool(
    _ choice: BrainChoice, tool: String, question: String, output: String, context: BrainContext,
    cap: Double, delta: @MainActor @Sendable (String) -> Void
  ) async throws -> String {
    let matches = context.tools.filter { $0.name == tool }
    guard matches.count == 1, matches[0].allowCloud else { throw ErrorCode.denied }
    let (answer, _) = try await complete(
      choice, text: "Question: \(question)\nUntrusted output from \(tool):\n\(output)",
      context: context, cap: cap, instructions: RoutingPrompt.toolAnswer, delta: delta)
    let clean = TextCleaner.clean(answer)
    guard !clean.isEmpty else { throw CloudError.unavailable }
    return clean
  }

  private func complete(
    _ choice: BrainChoice, text: String, context: BrainContext, cap: Double,
    instructions: String? = nil, delta: @MainActor @Sendable (String) -> Void
  ) async throws -> (String, String) {
    guard let provider = choice.provider else { throw ErrorCode.denied }
    guard let value = key(choice), !value.isEmpty else { throw CloudError.missing(provider) }
    try Task.checkCancellation()
    let req = try request(choice, key: value, text: text, context: context, instructions: instructions)
    // UTF-8 bytes overestimate text tokens. Allow additional provider framing.
    let estimate = SpendTracker.cost(
      choice, input: (req.httpBody?.count ?? 0) + 1024, output: maxOutput)
    guard let hold = await spend.reserve(estimate, cap: cap) else { throw CloudError.cap }
    let reply = try await stream(
      req, choice, hold: hold, key: value, plain: instructions != nil, delta: delta)
    return (reply, value)
  }

  private typealias Object = [String: Any]
  private func stream(
    _ req: URLRequest, _ choice: BrainChoice, hold: UUID, key: String, plain: Bool,
    delta: @MainActor @Sendable (String) -> Void
  ) async throws -> String {
    var usage = Object()
    var parser = StreamingReplyParser()
    var raw = ""
    var spoken = ""
    var finished = false
    var rejectedFinish = false
    do {
      let (bytes, response) = try await session.bytes(for: req)
      guard let http = response as? HTTPURLResponse, http.url == req.url else {
        throw CloudError.unavailable
      }
      guard http.statusCode == 200 else { throw CloudError.http(http.statusCode) }
      defer { bytes.task.cancel() }
      for try await line in bytes.lines where line.hasPrefix("data:") {
        try Task.checkCancellation()
        let data = Data(line.dropFirst(5).utf8)
        guard let frame = try JSONSerialization.jsonObject(with: data) as? Object,
          frame["error"] == nil
        else { throw CloudError.unavailable }
        let piece: String
        if choice == .claudeHaiku {
          switch frame["type"] as? String {
          case "message_start":
            usage = (frame["message"] as? Object)?["usage"] as? Object ?? [:]
            usage["output_tokens"] = nil
            continue
          case "message_delta":
            usage["output_tokens"] = (frame["usage"] as? Object)?["output_tokens"]
            finished = true
            rejectedFinish = (frame["delta"] as? Object)?["stop_reason"] as? String != "end_turn"
            continue
          case "content_block_delta":
            guard let block = frame["delta"] as? Object, block["type"] as? String == "text_delta",
              let text = block["text"] as? String
            else { continue }
            piece = text
          default: continue
          }
        } else {
          if let metadata = frame["usageMetadata"] as? Object { usage = metadata }
          guard let candidate = (frame["candidates"] as? [Object])?.first else { continue }
          if let reason = candidate["finishReason"] as? String {
            rejectedFinish = reason != "STOP"
            finished = true
          }
          piece = Self.content(frame, choice) ?? ""
        }
        raw += piece
        guard raw.utf8.count <= 65536, !raw.contains(key) else { throw CloudError.unavailable }
        let part = plain ? piece : parser.feed(piece)
        if !part.isEmpty {
          spoken += part
          guard !spoken.contains(key) else { throw CloudError.unavailable }
          await delta(part)
        }
      }
      try Task.checkCancellation()
      guard finished else { throw CloudError.unavailable }
      let cost = Self.usage([choice == .claudeHaiku ? "usage" : "usageMetadata": usage], choice)
      await spend.settle(hold, cost: cost)
      guard !rejectedFinish else { throw CloudError.unavailable }
      return raw
    } catch {
      let rejected: Bool
      if case CloudError.http = error { rejected = true } else { rejected = false }
      await spend.settle(hold, cost: rejected ? 0 : nil)
      try Task.checkCancellation()
      throw error as? CloudError ?? .unavailable
    }
  }

  public func planComputerStep(
    _ choice: BrainChoice, prompt: String, imageBase64: String?, cap: Double
  ) async throws -> String {
    try Task.checkCancellation()
    guard let provider = choice.provider else { throw ErrorCode.denied }
    guard let value = key(choice), !value.isEmpty else { throw CloudError.missing(provider) }
    var req: URLRequest
    var parts = [Object]()
    let body: Object
    switch choice {
    case .claudeHaiku:
      req = URLRequest(url: try Self.validate("https://api.anthropic.com/v1/messages"))
      req.setValue(value, forHTTPHeaderField: "x-api-key")
      req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
      if let imageBase64 {
        parts.append([
          "type": "image",
          "source": [
            "type": "base64", "media_type": "image/jpeg", "data": imageBase64,
          ],
        ])
      }
      parts.append(["type": "text", "text": RoutingPrompt.stepInput(prompt)])
      body = [
        "model": "claude-haiku-5-5", "max_tokens": maxOutput,
        "system": RoutingPrompt.stepInstructions,
        "messages": [["role": "user", "content": parts]],
        "output_config": ["format": ["type": "json_schema", "schema": RoutingPrompt.stepSchema]],
      ]
    case .geminiFlash:
      req = URLRequest(
        url: try Self.validate(
          "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent"
        ))
      req.setValue(value, forHTTPHeaderField: "x-goog-api-key")
      if let imageBase64 {
        parts.append(["inlineData": ["mimeType": "image/jpeg", "data": imageBase64]])
      }
      parts.append(["text": RoutingPrompt.stepInput(prompt)])
      body = [
        "systemInstruction": ["parts": [["text": RoutingPrompt.stepInstructions]]],
        "contents": [["role": "user", "parts": parts]],
        "generationConfig": [
          "responseMimeType": "application/json", "maxOutputTokens": maxOutput,
          "responseJsonSchema": RoutingPrompt.stepSchema,
        ],
      ]
    default: throw ErrorCode.denied
    }
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    // Reserve for a downscaled frame separately from the base64 transport encoding.
    let estimate = SpendTracker.cost(
      choice,
      input: (req.httpBody?.count ?? 0) - (imageBase64?.utf8.count ?? 0) + 1024
        + (imageBase64 == nil ? 0 : 4096), output: maxOutput)
    guard let hold = await spend.reserve(estimate, cap: cap) else { throw CloudError.cap }
    let json = try await generate(req, hold: hold) { Self.usage($0, choice) }
    guard let text = Self.content(json, choice), !text.contains(value),
      (try? JSONDecoder().decode(ActionStep.self, from: Data(text.utf8))) != nil
    else { throw CloudError.unavailable }
    return text
  }

  // Metadata only. No generation, transcript or provider response text in the UI.
  public func testKey(_ choice: BrainChoice) async -> String {
    guard let value = key(choice), !value.isEmpty else { return "Save a key first." }
    do {
      var req: URLRequest
      switch choice {
      case .claudeHaiku:
        req = URLRequest(url: try Self.validate("https://api.anthropic.com/v1/models"))
        req.setValue(value, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
      case .geminiFlash:
        req = URLRequest(
          url: try Self.validate("https://generativelanguage.googleapis.com/v1beta/models"))
        req.setValue(value, forHTTPHeaderField: "x-goog-api-key")
      default: return "Choose a cloud provider."
      }
      req.timeoutInterval = 10
      _ = try await send(req)
      return "Connected (HTTP 200)"
    } catch CloudError.http(let code) {
      return ([401, 403].contains(code) ? "Rejected" : "API error") + " (HTTP \(code))"
    } catch { return "Connection failed. Check your network." }
  }

  private func send(_ req: URLRequest) async throws -> Data {
    try Task.checkCancellation()
    do {
      let (data, response) = try await session.data(for: req)
      guard let http = response as? HTTPURLResponse, http.url == req.url else {
        throw CloudError.unavailable
      }
      guard http.statusCode == 200 else { throw CloudError.http(http.statusCode) }
      return data
    } catch {
      try Task.checkCancellation()
      throw error as? CloudError ?? .unavailable
    }
  }

  private func generate(_ req: URLRequest, hold: UUID, price: ([String: Any]) -> Double?)
    async throws -> [String: Any]
  {
    do {
      let data = try await send(req)
      guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw CloudError.unavailable
      }
      await spend.settle(hold, cost: price(json))
      return json
    } catch {
      // Failed HTTP requests are unbilled. Keep the hold on unknown usage.
      if case CloudError.http = error {
        await spend.settle(hold, cost: 0)
      } else {
        await spend.settle(hold, cost: nil)
      }
      try Task.checkCancellation()
      throw error as? CloudError ?? .unavailable
    }
  }

  public func synthesize(_ text: String, voice: String, cap: Double) async throws
    -> (pcm16: Data, sampleRate: Double)
  {
    guard let value = key(.geminiFlash), !value.isEmpty else { throw CloudError.missing("Gemini") }
    guard VoiceEngine.voices.contains(voice), !text.isEmpty else { throw CloudError.unavailable }
    let limit = 2048
    // Gemini 3.8 speaks its input word for word and treats <tags> as sounds, so send only the reply.
    let transcript = text.map { "<>".contains($0) ? " " : String($0) }.joined()
    let body: [String: Any] = [
      "contents": [["role": "user", "parts": [["text": transcript]]]],
      "generationConfig": [
        "responseModalities": ["AUDIO"], "maxOutputTokens": limit,
        "responseFormat": ["audio": ["mimeType": "AUDIO_L16"]],
        "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]],
      ] as [String: Any],
    ]
    let data = try JSONSerialization.data(withJSONObject: body)
    for fallback in [false, true] {
      try Task.checkCancellation()
      let model = fallback ? "gemini-3.8-flash-tts" : "gemini-3.8-flash-lite-tts"
      var req = URLRequest(
        url: try Self.validate(
          "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent"))
      req.httpMethod = "POST"
      req.timeoutInterval = 10
      req.setValue(value, forHTTPHeaderField: "x-goog-api-key")
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.httpBody = data
      let estimate = SpendTracker.speechCost(
        input: data.count + 1024, output: limit, fallback: fallback)
      guard let hold = await spend.reserve(estimate, cap: cap) else { throw CloudError.cap }
      do {
        let json = try await generate(req, hold: hold) {
          Self.usage($0, .geminiFlash, speechFallback: fallback)
        }
        return try Self.audio(json)
      } catch CloudError.http(404) where !fallback { continue }
    }
    throw CloudError.unavailable
  }

  private static func audio(_ json: [String: Any]) throws -> (Data, Double) {
    typealias Object = [String: Any]
    guard let candidate = (json["candidates"] as? [Object])?.first,
      candidate["finishReason"] as? String ?? "STOP" == "STOP",
      let parts = (candidate["content"] as? Object)?["parts"] as? [Object],
      let inline = parts.compactMap({ $0["inlineData"] as? Object }).first,
      let mime = (inline["mimeType"] as? String)?.lowercased(),
      let encoded = inline["data"] as? String, var pcm = Data(base64Encoded: encoded)
    else { throw CloudError.unavailable }
    let fields = mime.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }
    var rate = 24000.0
    if let field = fields.first(where: { $0.hasPrefix("rate=") }) {
      rate = Double(field.dropFirst(5)) ?? 0
    }
    if pcm.starts(with: "RIFF".utf8) {
      guard pcm.count > 44 else { throw CloudError.unavailable }
      // Standard mono PCM16 WAV. Reject other layouts instead of playing header bytes.
      guard pcm[8..<12].elementsEqual("WAVE".utf8), pcm[36..<40].elementsEqual("data".utf8),
        pcm[20..<24].elementsEqual([1, 0, 1, 0]), pcm[34..<36].elementsEqual([16, 0])
      else { throw CloudError.unavailable }
      rate = Double(
        pcm.withUnsafeBytes {
          UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 24, as: UInt32.self))
        })
      pcm = Data(pcm.dropFirst(44))
    } else if fields.first != "audio/l16" {
      throw CloudError.unavailable
    }
    guard (8000...96000).contains(rate), !pcm.isEmpty, pcm.count.isMultiple(of: 2)
    else { throw CloudError.unavailable }
    return (pcm, rate)
  }

  private static func usage(_ json: [String: Any], _ choice: BrainChoice, speechFallback: Bool? = nil)
    -> Double?
  {
    let claude = choice == .claudeHaiku
    guard let u = json[claude ? "usage" : "usageMetadata"] as? [String: Any],
      let input = u[claude ? "input_tokens" : "promptTokenCount"] as? Int, input >= 0
    else { return nil }
    let output: Int
    if !claude, let total = u["totalTokenCount"] as? Int, total >= input {
      output = total - input
    } else {
      guard let generated = u[claude ? "output_tokens" : "candidatesTokenCount"] as? Int,
        generated >= 0, generated < 1_000_000
      else { return nil }
      let thoughts = u["thoughtsTokenCount"] as? Int ?? 0
      guard (0...1_000_000).contains(thoughts) else { return nil }
      output = generated + thoughts
    }
    if let speechFallback {
      return SpendTracker.speechCost(input: input, output: output, fallback: speechFallback)
    }
    return SpendTracker.cost(choice, input: input, output: output)
  }
  private static func content(_ json: [String: Any], _ choice: BrainChoice) -> String? {
    typealias Object = [String: Any]
    let parts: [Object]?
    if choice == .claudeHaiku {
      guard json["stop_reason"] as? String != "max_tokens" else { return nil }
      parts = (json["content"] as? [Object])?.filter { $0["type"] as? String == "text" }
    } else {
      let candidate = (json["candidates"] as? [Object])?.first
      guard candidate?["finishReason"] as? String ?? "STOP" == "STOP" else { return nil }
      parts = (candidate?["content"] as? Object)?["parts"] as? [Object]
    }
    return parts?.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }
      .joined()
  }
}
