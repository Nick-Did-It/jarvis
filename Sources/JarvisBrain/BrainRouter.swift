import Foundation
import JarvisCore

public enum Route: Sendable, Equatable {
  case reply(String)
  case pending(PendingAction.Kind)
  case read(String)
  case status
  case open(String)
  case computer(String)
}
public struct ResourceDenied: Error { public let reason: GateReason }
@MainActor private final class LiveReply {
  var chunks = SentenceChunker()
  var text = ""
}
public actor BrainRouter {
  private let brain: any LanguageBrain, server: any LocalModelServer
  private let cloud: CloudBrainClient
  private let probe: @Sendable () async -> ResourceSnapshot
  private let model = "qwen3.5:9b"
  private var active: Task<String, Error>?, pressure: DispatchSourceMemoryPressure?,
    watch: Task<Void, Never>?, owned = false
  public init(
    _ brain: any LanguageBrain, _ server: any LocalModelServer,
    cloud: CloudBrainClient = CloudBrainClient(),
    probe: @escaping @Sendable () async -> ResourceSnapshot = {
      await SystemResourceProbe.snapshot()
    }
  ) {
    self.brain = brain
    self.server = server
    self.cloud = cloud
    self.probe = probe
  }
  public func monitor() {
    let source = DispatchSource.makeMemoryPressureSource(
      eventMask: [.warning, .critical], queue: .global(qos: .userInitiated))
    source.setEventHandler { [weak self] in Task { await self?.stop() } }
    source.resume()
    pressure = source
  }
  public func stop() async {
    active?.cancel()
    watch?.cancel()
    watch = nil
    guard owned else { return }
    owned = false
    await Task.detached { [server, model] in try? await server.unload(model) }.value
  }
  private func check() async {
    let s = await probe()
    if s.pressureLevel != 1 || s.heavyLockHeld || !heavyApps.isDisjoint(with: s.heavyAppsRunning) {
      await stop()
    }
  }
  public func local(
    _ text: String, image: String? = nil, session: Bool = false,
    delta: @escaping @Sendable (String) -> Void = { _ in }
  ) async throws -> String {
    try await checkResources()
    try Task.checkCancellation()
    return try await generate(.init([Msg(text, image: image)], session: session), delta: delta)
  }
  public func checkResources() async throws {
    let size = try await server.modelSize(model)
    let models = try await server.loadedModels()
    var s = await probe()
    s.modelBytes = size
    s.loadedModels = models.map(\.name)
    if case .deny(let reason) = evaluateResourceGate(s, model: model) {
      await stop()
      throw ResourceDenied(reason: reason)
    }
  }
  private func generate(
    _ request: OllamaChatRequest, delta: @escaping @Sendable (String) -> Void
  ) async throws -> String {
    try Task.checkCancellation()
    guard active == nil else { throw ErrorCode.unavailable }
    owned = true
    if watch == nil {
      watch = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(1))
          if !Task.isCancelled { await self?.check() }
        }
      }
    }
    let task = Task { [server] in
      var result = ""
      for try await piece in server.chat(request) {
        try Task.checkCancellation()
        result += piece
        delta(piece)
      }
      try Task.checkCancellation()
      return result
    }
    active = task
    let result = await withTaskCancellationHandler {
      await task.result
    } onCancel: {
      task.cancel()
    }
    active = nil
    if request.keep_alive == "0" || task.isCancelled { await stop() }
    return try result.get()
  }
  public static func explicitLocalPrompt(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalized = TextCleaner.normalize(trimmed)
    for prefix in [
      "ask qwen ", "use qwen ", "ask ollama ", "use ollama ", "ask local model ",
      "use local model ",
    ] {
      if normalized.hasPrefix(prefix) {
        let words = prefix.split(separator: " ").count
        let rest = trimmed.split(whereSeparator: \.isWhitespace).dropFirst(words)
          .joined(separator: " ")
        return rest.isEmpty ? nil : rest
      }
    }
    return nil
  }
  public func route(
    _ text: String, context: BrainContext, choice: BrainChoice = .appleOnDevice, cap: Double = 1,
    preview: @escaping @MainActor @Sendable (String) -> Void = { _ in },
    chunk: @escaping @MainActor @Sendable (String) -> Void = { _ in }
  ) async throws -> Route {
    let explicit = Self.explicitLocalPrompt(text)
    if choice == .ollamaQwen || explicit != nil {
      let input = explicit ?? text
      do {
        try await checkResources()
        var request = OllamaChatRequest([
          Msg(RoutingPrompt.instructions(context, cloud: false), role: "system"),
          Msg(RoutingPrompt.localInput(input, context: context)),
        ])
        request.format = "json"
        let raw = try await generate(request, delta: { _ in })
        let decision = try JSONDecoder().decode(RouterDecisionSnapshot.self, from: Data(raw.utf8))
        return try validate(decision, input, context)
      } catch let e as ResourceDenied {
        return .reply("Local model is blocked because " + e.reason.message + ".")
      }
    }
    if choice.provider != nil {
      let live = await LiveReply()
      do {
        let decision = try await cloud.decide(choice, text: text, context: context, cap: cap) {
          part in
          guard !Task.isCancelled else { return }
          live.text += part
          preview(live.text)
          for sentence in live.chunks.delta(part) { chunk(sentence) }
        }
        try Task.checkCancellation()
        let route = try validate(decision, text, context)
        let spoken = await live.text
        if !spoken.isEmpty {
          guard route == .reply(spoken) else { throw ErrorCode.invalid }
          await MainActor.run { for sentence in live.chunks.finish() { chunk(sentence) } }
        }
        return route
      } catch let error as CloudError {
        if await live.text.isEmpty { return .reply(error.spoken) }
        throw error
      }
    }
    if !(await brain.isAvailable) {
      return .reply(
        "Apple on-device model is unavailable right now. Say ask Qwen to use Ollama explicitly.")
    }
    for attempt in 0...1 {
      var final: RouterDecisionSnapshot?
      var chunks = SentenceChunker()
      do {
        var current = context
        if attempt > 0 { current.exchanges = [] }
        for try await snapshot in brain.decide(text, context: current) {
          try Task.checkCancellation()
          final = snapshot
          if snapshot.kind == "reply", let spoken = snapshot.spokenReply {
            await preview(spoken)
            for part in chunks.snapshot(spoken) { await chunk(part) }
          }
        }
        guard let d = final else { throw ErrorCode.invalid }
        let result = try validate(d, text, context)
        if case .reply = result { for part in chunks.finish() { await chunk(part) } }
        return result
      } catch ErrorCode.overflow where attempt == 0 { brain.resetSession() } catch ErrorCode
        .guardrail
      { return .reply("I can't do that one locally.") }
    }
    throw ErrorCode.overflow
  }
  private func validate(_ d: RouterDecisionSnapshot, _ text: String, _ context: BrainContext) throws
    -> Route
  {
    let kind = (d.kind ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    switch kind {
    case "reply":
      guard let reply = d.spokenReply, !TextCleaner.clean(reply).isEmpty else {
        throw ErrorCode.invalid
      }
      return .reply(reply)
    case "t3Read":
      guard let ref = d.threadRef, !TextCleaner.normalize(ref).isEmpty else {
        throw ErrorCode.invalid
      }
      return .read(ref)
    case "t3Status": return .status
    case "t3Start", "t3Reply":
      guard let msg = d.message, !msg.isEmpty, msg.count <= 2000,
        text.range(of: msg, options: [.caseInsensitive, .diacriticInsensitive]) != nil,
        !matches(text, ["api reviews"])
      else { throw ErrorCode.invalid }
      if kind == "t3Start" {
        guard let project = d.project, !project.isEmpty, let p = context.project(project),
          let preset = Preset(rawValue: d.preset ?? "")
        else { throw ErrorCode.t3ProjectUnknown }
        return .pending(.t3Start(.init(p, preset, msg)))
      }
      guard let t = ThreadMatcher.match(d.threadRef ?? "", context.threads),
        allowedProviders.contains(t.providerInstanceId)
      else {
        let names = ThreadMatcher.ranked(d.threadRef ?? "", context.threads).prefix(2).map {
          $0.0.title
        }
        return .reply(
          names.count == 2
            ? "Which one, " + names.joined(separator: " or ") + "?"
            : "I couldn't match that thread.")
      }
      return .pending(.t3Send(.init(t, msg)))
    case "openApp":
      guard let app = d.target, !app.isEmpty else { throw ErrorCode.invalid }
      return .open(app)
    case "computerTask", "needsVision": return .computer(text)
    default:
      if let spoken = d.spokenReply?.trimmingCharacters(in: .whitespacesAndNewlines),
        !spoken.isEmpty
      {
        return .reply(spoken)
      }
      throw ErrorCode.invalid
    }
  }
}
