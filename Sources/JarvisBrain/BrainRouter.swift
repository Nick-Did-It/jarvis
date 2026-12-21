import Foundation
import JarvisCore

public enum Route: Sendable, Equatable {
  case reply(String)
  case unavailable(String)  // no brain could answer, and why
  case pending(PendingAction.Kind)
  case chooseProject(Preset, String)
  case tool(name: String, query: String)
  case read(String)
  case openThread(String)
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
  private var model: String
  /// Bumped on every real model switch. A resource check that began under an older revision never
  /// authorizes the new model, because actor calls can interleave at each `await`.
  private var modelRevision: UInt64 = 0
  /// How long a finished turn may leave the model warm before the router unloads it.
  private let warmWindow: Duration, pollInterval: Duration
  private static let noThread = "I couldn't match that thread."
  /// The router is still asking which thread, so the next words can be the answer.
  public static func asksWhichThread(_ reply: String) -> Bool {
    reply == noThread || reply.hasPrefix("Which one, ")
  }
  private var active: Task<String, Error>?, pressure: DispatchSourceMemoryPressure?,
    watch: Task<Void, Never>?, ownedModel: String?, idleSince: ContinuousClock.Instant?
  public init(
    _ brain: any LanguageBrain, _ server: any LocalModelServer,
    cloud: CloudBrainClient = CloudBrainClient(), model: String = OllamaModels.defaultTag,
    warmWindow: Duration = .seconds(125), pollInterval: Duration = .seconds(1),
    probe: @escaping @Sendable () async -> ResourceSnapshot = {
      await SystemResourceProbe.snapshot()
    }
  ) {
    self.model = OllamaModels.sanitize(model) ?? OllamaModels.defaultTag
    self.warmWindow = warmWindow
    self.pollInterval = pollInterval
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
  /// Switches the local model, then unloads the previous one if it was warm or running.
  /// Invalid or `-cloud` tags are ignored and the current model stays. The new choice and its
  /// revision are set before any `await`, so overlapping calls cannot restore an older selection.
  public func setModel(_ name: String) async {
    guard let tag = OllamaModels.sanitize(name), tag != model else { return }
    model = tag
    modelRevision &+= 1
    await stop()
  }
  /// Cancels a running reply, which unloads itself. An idle warm model stays loaded.
  public func cancelTurn() { active?.cancel() }
  public func stop() async {
    active?.cancel()
    watch?.cancel()
    watch = nil
    idleSince = nil
    guard let name = ownedModel else { return }
    ownedModel = nil
    await Task.detached { [server] in try? await server.unload(name) }.value
  }
  private func check() async {
    let s = await probe()
    if s.pressureLevel != 1 || s.heavyLockHeld || s.heavyAppsRunning.contains(where: isHeavyCreativeApp) {
      await stop()
    } else if active == nil, let idleSince, ContinuousClock.now - idleSince >= warmWindow {
      await stop()  // Ollama has dropped the warm model by now. This ends the watcher.
    }
  }
  public func local(
    _ text: String, image: String? = nil, session: Bool = false,
    delta: @escaping @Sendable (String) -> Void = { _ in }
  ) async throws -> String {
    let chosen = try await authorizeModel()
    try Task.checkCancellation()
    let messages = RoutingPrompt.stepMessages(text, image: image)
    return try await generate(
      .init(messages, session: session, model: chosen.tag), revision: chosen.revision, delta: delta)
  }
  public func checkResources() async throws { _ = try await authorizeModel() }
  /// Checks the selected model against the resource gate and returns the tag and revision it
  /// checked. Everything is judged for that one tag. A switch during the check refuses the turn.
  private func authorizeModel() async throws -> (tag: String, revision: UInt64) {
    let tag = model, revision = modelRevision
    let size = try await server.modelSize(tag)
    let models = try await server.loadedModels()
    var s = await probe()
    guard modelRevision == revision else { throw ErrorCode.unavailable }
    s.modelBytes = size
    s.loadedModels = models.map(\.name)
    if case .deny(let reason) = evaluateResourceGate(s, model: tag) {
      await stop()
      throw ResourceDenied(reason: reason)
    }
    return (tag, revision)
  }
  private func generate(
    _ request: OllamaChatRequest, revision: UInt64, delta: @escaping @Sendable (String) -> Void
  ) async throws -> String {
    try Task.checkCancellation()
    guard active == nil, modelRevision == revision else { throw ErrorCode.unavailable }
    ownedModel = request.model
    idleSince = nil
    if watch == nil {
      watch = Task { [weak self, pollInterval] in
        while !Task.isCancelled {
          try? await Task.sleep(for: pollInterval)
          guard !Task.isCancelled, let self else { return }
          await self.check()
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
    if request.keep_alive == "0" || task.isCancelled {
      await stop()
    } else {
      idleSince = .now  // stay warm. The watcher unloads on pressure, a DAW or idle expiry.
    }
    return try result.get()
  }
  private static let localPrefixes = [
    "ask qwen ", "use qwen ", "ask gemma ", "use gemma ", "ask ollama ", "use ollama ",
    "ask local model ", "use local model ",
  ]

  public static func explicitLocalPrompt(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalized = TextCleaner.normalize(trimmed)
    for prefix in localPrefixes {
      if normalized.hasPrefix(prefix) {
        let words = prefix.split(separator: " ").count
        let rest = trimmed.split(whereSeparator: \.isWhitespace).dropFirst(words)
          .joined(separator: " ")
        return rest.isEmpty ? nil : rest
      }
    }
    return nil
  }
  public enum ToolAnswer: Equatable, Sendable {
    case local(String)
    case cloud(String)
  }

  public func answerTool(
    _ tool: LocalTool, question: String, output: String, context: BrainContext,
    choice: BrainChoice, cap: Double, chunk: @escaping @MainActor @Sendable (String) -> Void
  ) async throws -> ToolAnswer {
    try Task.checkCancellation()
    guard context.tools.contains(tool) else { throw ErrorCode.invalid }
    if tool.allowCloud, choice.provider != nil {
      let live = await LiveReply()
      let answer = try await cloud.summarizeTool(
        choice, tool: tool.name, question: question, output: output, context: context, cap: cap
      ) { part in
        guard !Task.isCancelled else { return }
        for sentence in live.chunks.delta(part) { chunk(sentence) }
      }
      try Task.checkCancellation()
      await MainActor.run { for sentence in live.chunks.finish() { chunk(sentence) } }
      return .cloud(answer)
    }
    if output.count <= 320 { return .local(output) }
    if await brain.isAvailable,
      let summary = try? await brain.summarizeTool(question: question, output: output)
    {
      try Task.checkCancellation()
      let clean = TextCleaner.clean(summary)
      if !clean.isEmpty { return .local(clean) }
    }
    try Task.checkCancellation()
    var sentences = [String]()
    output.enumerateSubstrings(in: output.startIndex..., options: .bySentences) {
      part, _, _, stop in
      if let part { sentences.append(part.trimmingCharacters(in: .whitespacesAndNewlines)) }
      stop = sentences.count == 3
    }
    return .local(sentences.isEmpty ? String(output.prefix(320)) : sentences.joined(separator: " "))
  }

  private static let excludedWords = Set("""
    zero oh one two three four five six seven eight nine ten eleven twelve thirteen fourteen
    fifteen sixteen seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty
    ninety hundred thousand million billion trillion dozen half quarter first second third fourth
    fifth sixth seventh eighth ninth tenth eleventh twelfth thirteenth fourteenth fifteenth
    sixteenth seventeenth eighteenth nineteenth twentieth thirtieth fortieth fiftieth sixtieth
    seventieth eightieth ninetieth hundredth thousandth millionth billionth trillionth quadrillion
    math arithmetic calculate compute add addition plus subtract subtraction minus multiply
    multiplied multiplication divide divided division quotient average median total
    over sum product difference remainder percent percentage square squared root cubed power
    factorial equals equation pi double triple
    time times date dates day days weekday weekdays weekend weekends week weeks month months
    year years seconds minute minutes hour hours today tomorrow yesterday tonight morning
    afternoon evening dawn dusk sunrise sunset midnight midday noon am pm oclock clock calendar
    timezone when until ago
    monday tuesday wednesday thursday friday saturday sunday january february march april may
    june july august september october november december christmas thanksgiving easter halloween
    """.split(whereSeparator: \.isWhitespace))

  static func quickSubject(_ text: String) -> Bool {
    guard !text.contains(where: { $0.isNumber || "+−-*/×÷=^%√".contains($0) }) else { return false }
    let normalized = TextCleaner.normalize(text)
    return excludedWords.isDisjoint(with: normalized.split(separator: " "))
      && !normalized.hasPrefix("how old ") && !normalized.contains("mean of ")
      && !localPrefixes.contains { (normalized + " ").hasPrefix($0) }
  }

  public static func simpleTurn(_ text: String, lastToolName: String? = nil) -> Bool {
    let normalized = TextCleaner.normalize(text)
    let words = normalized.split(separator: " ")
    guard (1...14).contains(words.count) else { return false }
    let padded = " " + normalized + " "
    let complex = [
      "compare", "debug", "architecture", "write", "draft", "explain in detail",
      "step by step", "analyze", "and then", "screen", "click", "drive", "type", "navigate",
      "thread", "threads", "reply", "tell it", "tell that", "tell them", "send", "dictate",
      "spin up", "catch up", "start a task", "ask claude code", "ask codex", "ask antigravity",
      "tell hermes", "t3", "t 3", "t three",
    ]
    if complex.contains(where: { padded.contains(" " + $0 + " ") }) { return false }
    if lastToolName != nil {
      let followUps = [
        "that", "those", "it", "them", "these", "why", "more", "summarize", "which",
        "prioritize", "synthesize", "next", "first", "second", "third",
      ]
      if followUps.contains(where: { words.contains(Substring($0)) }) { return false }
    }
    return true
  }

  private func tryApple(
    _ text: String, context: BrainContext, quick: (any QuickLanguageBrain)?
  ) async throws -> Route? {
    guard await brain.isAvailable else { return nil }
    // Keep speculative speech off the HUD and audio queue until the final answer is usable.
    var final: RouterDecisionSnapshot?
    if let quick {
      let decision = try await quick.quickDecision(text, personal: context.personal)
      try Task.checkCancellation()
      switch decision.kind {
      case "reply":
        let answer = TextCleaner.normalize(decision.spokenReply ?? "")
        guard !answer.isEmpty, !answer.hasPrefix("i wont "), !answer.hasPrefix("i will not ")
        else { return nil }
      case "openApp":
        // Only the full prompt lists the installed apps, so it gets any name that is not one of them.
        let target = TextCleaner.normalize(decision.target ?? "")
        guard !target.isEmpty, context.apps.contains(where: { TextCleaner.normalize($0) == target })
        else { return nil }
      default: return nil
      }
      final = decision
    } else {
      for try await item in brain.decide(text, context: context) {
        try Task.checkCancellation()
        final = item
      }
    }
    guard let final else { return nil }
    let route = try validate(final, text, context, recover: false)
    switch route {
    case .pending, .chooseProject, .computer: return nil
    case .reply(let reply):
      let answer = " " + TextCleaner.normalize(reply) + " "
      let refusals = [
        "i cant", "i cannot", "i dont know", "not sure", "unsure", "uncertain", "unable to",
        "i dont have", "i do not know", "i do not have", "no access", "i couldnt",
        "im sorry", "i am sorry", "not available", "not certain", "not confident",
        "i lack", "i have no", "i could not", "i need more information",
      ]
      if refusals.contains(where: { answer.contains(" " + $0 + " ") }) { return nil }
    default: break
    }
    return route
  }

  public func route(
    _ text: String, context: BrainContext, choice: BrainChoice = .appleOnDevice, cap: Double = 1,
    localFirst: Bool = false, strictLocalOnly: Bool = false,
    badge: @escaping @MainActor @Sendable (RouteBadge) -> Void = { _ in },
    preview: @escaping @MainActor @Sendable (String) -> Void = { _ in },
    chunk: @escaping @MainActor @Sendable (String) -> Void = { _ in }
  ) async throws -> Route {
    try Task.checkCancellation()
    let choice: BrainChoice = strictLocalOnly ? .appleOnDevice : choice
    let explicit = strictLocalOnly ? nil : Self.explicitLocalPrompt(text)
    if choice == .ollamaQwen || explicit != nil {
      let input = explicit ?? text
      do {
        let chosen = try await authorizeModel()
        await badge(.qwen)
        var request = OllamaChatRequest(
          [
            Msg(RoutingPrompt.instructions(context, cloud: false), role: "system"),
            Msg(RoutingPrompt.localInput(input, context: context)),
          ], model: chosen.tag)
        request.format = "json"
        let raw = try await generate(request, revision: chosen.revision, delta: { _ in })
        let decision = try JSONDecoder().decode(RouterDecisionSnapshot.self, from: Data(raw.utf8))
        return try validate(decision, input, context)
      } catch let e as ResourceDenied {
        return .unavailable("Local model is blocked because " + e.reason.message + ".")
      }
    }
    let simple = context.heldMessage == nil && context.exchanges.isEmpty
      && Self.simpleTurn(text, lastToolName: context.references.lastToolName)
    let localFirstAttempt = choice.provider != nil && localFirst && simple
    let quick = simple && (choice == .appleOnDevice || localFirstAttempt) && Self.quickSubject(text)
      ? brain as? any QuickLanguageBrain : nil
    // Preserve the existing full Apple attempt for local-first turns excluded from the short prompt.
    if quick != nil || localFirstAttempt {
      do {
        if let result = try await tryApple(text, context: context, quick: quick) {
          try Task.checkCancellation()
          await badge(.local)
          if choice == .appleOnDevice, case .reply(let reply) = result {
            await preview(reply)
            var chunks = SentenceChunker()
            for part in chunks.delta(reply) + chunks.finish() {
              try Task.checkCancellation()
              await chunk(part)
            }
          }
          return result
        }
      } catch is CancellationError { throw CancellationError() } catch {
        // Keep speculative failures silent and continue on the selected route.
      }
    }
    try Task.checkCancellation()
    if choice.provider != nil {
      await badge(.cloud)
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
        if await live.text.isEmpty {
          switch error {
          case .missing, .cap: await badge(.local)
          default: break
          }
          return .unavailable(error.spoken)
        }
        throw error
      }
    }
    await badge(.local)
    if !(await brain.isAvailable) {
      if strictLocalOnly { return .unavailable("Apple on-device model is unavailable right now.") }
      return .unavailable(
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
      { return .unavailable("I can't do that one locally.") }
    }
    throw ErrorCode.overflow
  }
  private static func matchesDictation(_ message: String, _ text: String) -> Bool {
    let words = TextCleaner.normalize(message).split(separator: " ")
    let spoken = TextCleaner.normalize(text).split(separator: " ")
    guard !words.isEmpty, words.count <= spoken.count + 4 else { return false }
    var counts = spoken.reduce(into: [Substring: Int]()) { $0[$1, default: 0] += 1 }
    var matched = 0
    for word in words where counts[word, default: 0] > 0 {
      counts[word, default: 0] -= 1
      matched += 1
    }
    return matched * 5 >= words.count * 3
  }

  private static func canonicalKind(_ raw: String?) -> String {
    let compact = (raw ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
    switch compact {
    case "reply": return "reply"
    case "runtool": return "runTool"
    case "t3read": return "t3Read"
    case "t3open": return "t3Open"
    case "t3status": return "t3Status"
    case "t3start": return "t3Start"
    case "t3reply": return "t3Reply"
    case "openapp": return "openApp"
    case "computertask", "needsvision": return "computerTask"
    default: return (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }

  private func validate(
    _ d: RouterDecisionSnapshot, _ text: String, _ context: BrainContext, recover: Bool = true
  ) throws -> Route {
    var kind = recover
      ? Self.canonicalKind(d.kind)
      : (d.kind ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let threadRef = [d.threadRef, d.project, d.target]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !TextCleaner.normalize($0).isEmpty }
    // A thread picked for a held message is a place to send it, not one to open or read.
    let placing = context.placesHeldMessage
    if placing, ["t3Open", "t3Read"].contains(kind) { kind = "t3Reply" }
    switch kind {
    case "reply":
      guard let reply = d.spokenReply, !TextCleaner.clean(reply).isEmpty else {
        throw ErrorCode.emptyReply
      }
      return .reply(reply)
    case "runTool":
      let candidate: String
      if recover {
        let rawTool = (d.tool ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        candidate = rawTool.isEmpty
          ? (d.target ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
          : rawTool
      } else {
        candidate = d.tool ?? ""
      }
      guard let tool = context.tools.first(where: { $0.name == candidate }) else {
        throw ErrorCode.unknownTool
      }
      return .tool(name: tool.name, query: d.message ?? "")
    case "t3Read", "t3Open":
      guard let ref = threadRef, recover || ref == d.threadRef?.trimmingCharacters(in: .whitespacesAndNewlines)
      else { throw ErrorCode.missingThreadRef }
      return kind == "t3Open" ? .openThread(ref) : .read(ref)
    case "t3Status": return .status
    case "t3Start", "t3Reply":
      guard !matches(text, ["api reviews"]) else { throw ErrorCode.dictationMismatch }
      let msg = (context.heldMessage ?? d.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if msg.isEmpty {
        guard recover else { throw ErrorCode.dictationMismatch }
        return .reply("What should I send?")
      }
      try AgentMessage.check(msg)
      guard context.heldMessage != nil || Self.matchesDictation(msg, text)
      else { throw ErrorCode.dictationMismatch }
      if kind == "t3Start" {
        let name = (d.preset ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let preset: Preset
        if name.isEmpty {
          preset = .neon
        } else if let parsed = Preset(spoken: name) {
          preset = parsed
        } else if context.harnessKind != .t3 {
          // Non-T3 harnesses ignore T3 model presets; don't fail if the router echoed a harness name like "Cursor" or "Hermes".
          preset = .neon
        } else {
          throw ErrorCode.t3ProjectUnknown
        }
        let project = (d.project ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let p: Project
        if BrainContext.defaultProjectPhrases.contains(TextCleaner.normalize(project)) {
          guard let usual = context.defaultProject else { return .chooseProject(preset, msg) }
          p = usual
        } else if let named = context.project(project) {
          p = named
        } else {
          throw ErrorCode.t3ProjectUnknown
        }
        return .pending(.t3Start(.init(p, preset, msg)))
      }
      let spoken = TextCleaner.normalize(text)
      let implicit = [
        "tell it ", "tell that one ", "reply to that session ", "reply to that thread ", "reply to it ",
        "reply to that one ", "run catch up on that thread",
      ].contains(where: spoken.hasPrefix)
      let named = (placing ? threadRef : d.threadRef) ?? ""
      let ref = implicit ? "that thread" : named
      guard let t = context.sendTarget(ref) else {
        let names = ThreadMatcher.ranked(named, context.threads).prefix(2).map {
          $0.0.title
        }
        return .reply(
          names.count == 2
            ? "Which one, " + names.joined(separator: " or ") + "?"
            : Self.noThread)
      }
      return .pending(.t3Send(.init(t, msg)))
    case "openApp":
      let app = (d.target ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !app.isEmpty else {
        guard recover else { throw ErrorCode.appNotFound }
        return .reply("Which app?")
      }
      return .open(app)
    case "computerTask", "needsVision": return .computer(text)
    default:
      if let spoken = d.spokenReply?.trimmingCharacters(in: .whitespacesAndNewlines),
        !TextCleaner.clean(spoken).isEmpty
      {
        return .reply(spoken)
      }
      throw ErrorCode.unknownKind
    }
  }
}
