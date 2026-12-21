import AppKit
import JarvisBrain
import JarvisControl
import JarvisCore
import JarvisT3

struct AppIndex: Sendable {
  private var apps = [String: URL]()
  let names: [String]
  init() {
    apps["finder"] = URL(filePath: "/System/Library/CoreServices/Finder.app")
    var aliases = [String: Set<URL>]()
    var protonMail = Set<URL>(), appleMail = Set<URL>()
    func addAlias(_ alias: String, _ file: URL) { aliases[alias, default: []].insert(file) }
    for dir in [
      "/System/Applications", "/System/Applications/Utilities", "/Applications",
      NSHomeDirectory() + "/Applications",
    ] {
      let files =
        (try? FileManager.default.contentsOfDirectory(
          at: URL(filePath: dir), includingPropertiesForKeys: nil)) ?? []
      for file in files where file.pathExtension == "app" {
        let name = TextCleaner.normalize(file.deletingPathExtension().lastPathComponent)
        apps[name] = file
        if name.hasPrefix("ableton live") {
          addAlias("ableton", file)
          addAlias("ableton live", file)
        }
        if name.hasPrefix("logic pro") {
          addAlias("logic", file)
          addAlias("logic pro", file)
        }
        if name == "garageband" { addAlias("garage band", file) }
        if name.hasPrefix("pro tools") { addAlias("pro tools", file) }
        if name.hasPrefix("fl studio") {
          addAlias("fl studio", file)
          addAlias("fruity loops", file)
        }
        if name.hasPrefix("reaper") { addAlias("reaper", file) }
        if name.hasPrefix("cubase") { addAlias("cubase", file) }
        if name.hasPrefix("studio one") { addAlias("studio one", file) }
        if name.hasPrefix("bitwig studio") {
          addAlias("bitwig", file)
          addAlias("bitwig studio", file)
        }
        if name == "reason" || name.hasPrefix("reason ") { addAlias("reason", file) }
        if name == "google chrome" {
          addAlias("chrome", file)
          addAlias("browser", file)
        }
        if name == "visual studio code" {
          addAlias("vs code", file)
          addAlias("code", file)
        }
        if name == "t3 code" || name.hasPrefix("t3 code") {
          addAlias("t3", file)
          addAlias("t3 code", file)
        }
        if name == "proton mail" {
          protonMail.insert(file)
          addAlias("proton", file)
        }
        if name == "mail" { appleMail.insert(file) }
        if name == "claude" { addAlias("claude desktop", file) }
        if name == "spotify" { addAlias("music", file) }
        if name.contains("unreal") { addAlias("unreal", file) }
      }
    }
    for file in (protonMail.isEmpty ? appleMail : protonMail) {
      for alias in ["email", "my email", "inbox"] { addAlias(alias, file) }
    }
    for (alias, files) in aliases where apps[alias] == nil && files.count == 1 {
      apps[alias] = files.first
    }
    names = Array(Set(apps.values.map { $0.deletingPathExtension().lastPathComponent })).sorted()
  }
  func resolveURL(_ name: String) -> URL? {
    AppResolver.resolve(name, in: apps, controlled: false)
  }
  func resolveName(_ name: String) -> String? {
    resolveURL(name)?.deletingPathExtension().lastPathComponent
  }
  func isNamed(_ url: URL, in request: String) -> Bool {
    AppResolver.mentions(url, in: request, apps: apps)
  }
  @discardableResult func open(_ name: String, controlled: Bool = false) async throws -> pid_t {
    guard let url = AppResolver.resolve(name, in: apps, controlled: controlled) else {
      throw ErrorCode.appNotFound
    }
    if controlled {
      guard let id = Bundle(url: url)?.bundleIdentifier, !denied(id) else { throw ErrorCode.denied }
    }
    try Task.checkCancellation()
    return try await NSWorkspace.shared.openApplication(at: url, configuration: .init()).processIdentifier
  }
}
extension Orchestrator {
  var checkedProjects: [Project] {
    m.config.projects.compactMap { try? ProjectRegistry.checked($0) }
  }

  func remember(_ thread: ThreadSummary) async throws {
    let project = await cache.project(for: thread)
    try Task.checkCancellation()
    conversation.activeThread = thread
    if let project { conversation.activeProject = project }
  }

  func route(_ spoken: String) {
    let parsed = parseTier0(
      spoken, customFolders: m.config.customFolders, tools: m.config.effectiveTools)
    var about = m.thought.isEmpty ? nil : ThoughtAnswer.parse(spoken, asked: false)
    if about == nil, !m.thought.isEmpty, case .passThrough = parsed,
      thoughtAskedUntil.map({ Instant.now < $0 }) == true
    {
      about = ThoughtAnswer.parse(spoken, asked: true)
    }
    thoughtAskedUntil = nil
    if about == nil, thoughtAnswered { m.thought = "" }
    thoughtAnswered = false
    // "Answer it" hands the thought to the brain as the request.
    let text = about == .answer ? m.thought : spoken
    if about == .answer {
      m.bubble.hear(text, turn: cfg.turn, exact: true)
      // The request is what the room said, whoever asks for the answer.
      turnOrigin = max(thoughtOrigin, turnOrigin)
    }
    routeUsed = .local
    sessionStart = .now
    conversation.touch()
    let continuation = ["yes", "continue", "read the rest"].contains(TextCleaner.normalize(text))
    if !continuation { tail = [] }
    let result = about == .answer ? .passThrough(text) : parsed
    clock.record(.tier0Done)
    let id = cfg.turn
    job = Task {
      defer {
        // The job ends here while a question is open. Approving it starts the next one.
        if !Task.isCancelled, id == cfg.turn, m.typedBusy {
          m.typedBusy = false
          windows.refresh()
        }
        if Task.isCancelled {
          m.updateSpend()
        } else if id == cfg.turn {
          let route = routeUsed
          Task { [m] in
            await m.spend.record(route)
            m.updateSpend()
          }
        }
      }
      var effective = result
      var attemptedAppLaunch = false
      do {
        try Task.checkCancellation()
        if conversation.hasDraft, about == nil, case .passThrough = result {
          let cached = await cache.context()
          try Task.checkCancellation()
          let answer = WakeMatcher().match(text)?.remainder ?? TextCleaner.normalize(text)
          let spokenBy = conversation.draftOrigin ?? turnOrigin
          if let draft = conversation.takeDraft(
            answer, projects: checkedProjects, recentThreads: cached.threads,
            threadProjects: cached.threadProjects)
          {
            turnOrigin = max(spokenBy, turnOrigin)
            ask(.t3Start(draft))
          } else if conversation.hasDraft {
            say("I missed the project name. Say it again or say most recent.", localOnly: true)
          } else {
            say("Cancelled.", localOnly: true)
          }
          return
        }
        if let about, try await handleThought(about) { return }
        // If Tier 0's local app guess misses (e.g. ASR misheard the app name), fall back to the brain.
        if case .command(.openApp(let name)) = effective, await index.value.resolveName(name) == nil {
          effective = .passThrough(text)
        }
        switch effective {
        case .command(let cmd): try await command(cmd, request: text)
        case .passThrough:
          if !tail.isEmpty, continuation {
            let rest = tail
            tail = []
            say(rest.joined(separator: " "), localOnly: true)
            return
          }
          if RecognitionPolicy.isTimeQuestion(text) {
            thoughtAnswered = about == .answer
            say("It's " + Date().formatted(date: .omitted, time: .shortened) + ".")
            return
          }
          if TextCleaner.normalize(text) == "continue", m.config.mode != nil {
            await control("continue")
            return
          }
          var ctx = await cache.context()
          let choice = m.config.effectiveBrain
          let override = !m.config.strictLocalOnly && BrainRouter.explicitLocalPrompt(text) != nil
            && choice != .ollamaQwen
          ctx.projects = checkedProjects
          ctx.harnessKind = m.config.harnessKind
          ctx.personal = ConfigStore.instructions().text
          ctx.apps = await index.value.names
          ctx.tools = m.config.effectiveTools
          ctx.threadLines = Status.promptLines(ctx.threads)
          ctx.exchanges = override ? [] : conversation.history()
          ctx.references = conversation
          if about != nil, about != .answer {
            ctx.heldMessage = m.thought
            ctx.placesHeldMessage = true
            // Naming the place with push-to-talk does not vouch for the words.
            turnOrigin = max(thoughtOrigin, turnOrigin)
          } else if text.split(whereSeparator: \.isWhitespace).count > AgentMessage.copyLimit {
            ctx.heldMessage = text
          }
          try Task.checkCancellation()
          generating = true
          clock.record(.tier1Start)
          let result = try await brain.route(
            text, context: ctx, choice: choice, cap: m.config.dailyBudgetUSD,
            localFirst: m.config.useLocalFirst, strictLocalOnly: m.config.strictLocalOnly,
            badge: { [weak self = self] route in
              guard let self, id == self.cfg.turn, !Task.isCancelled else { return }
              self.routeUsed = route
            },
            preview: { [weak self = self] _ in
              guard let self, id == self.cfg.turn, self.generating else { return }
              if !self.firstTokenRecorded {
                self.firstTokenRecorded = true
                self.clock.record(.tier1FirstToken)
              }
            }
          ) { [weak self = self] part in
            self?.stream(part, turn: id)
          }
          try Task.checkCancellation()
          generating = false
          clock.record(.tier1Done)
          switch result {
          case .tool(let name, let query):
            try await command(.runTool(name: name, query: query), request: text)
          case .openThread(let ref): try await openThread(ref)
          case .read(let ref): try await command(.t3Read(ref))
          case .reply(let reply), .unavailable(let reply):
            // "Which thread?" is not an answer, so the words stay.
            if about == .answer, case .reply = result, !BrainRouter.asksWhichThread(reply) {
              thoughtAnswered = true
            }
            if ctx.placesHeldMessage, BrainRouter.asksWhichThread(reply) {
              thoughtAskedUntil = .now + .seconds(60)
            }
            if !override { conversation.append(text, reply) }
            finishReply(reply, turn: id)
          case .chooseProject(let preset, let message):
            if m.config.strictLocalOnly {
              say("Local-only mode is on. I can't send to an agent.", localOnly: true)
            } else {
              say(conversation.requestProject(preset, message: message, origin: turnOrigin), localOnly: true)
            }
          case .pending(let kind):
            ask(kind)
          case .open(let name):
            attemptedAppLaunch = true
            guard try await allowsModelLaunch(name, request: text) else { return }
            try await command(.openApp(name), request: override ? nil : text)
          case .status: try await command(.t3Status(.all), request: override ? nil : text)
          case .computer(let goal): await control(goal)
          }
        }
      } catch {
        guard !Task.isCancelled else { return }
        generating = false
        stopSpeech()
        DiagnosticsLog.error(id, error as? ErrorCode ?? .invalid)
        let explanation: String
        switch error {
        case let error as CloudError: explanation = error.spoken
        case ErrorCode.t3ServerDown: explanation = "T3 isn't running."
        case ErrorCode.t3ProjectUnknown: explanation = "I couldn't match that project or preset."
        case ErrorCode.ollamaUnreachable: explanation = "The local model isn't available."
        case ErrorCode.timeout: explanation = "That took too long. Try again in a few seconds."
        case ErrorCode.appNotFound:
          explanation = "I couldn't find that app in Applications."
        case ErrorCode.missingThreadRef:
          explanation = "Which thread?"
        case ErrorCode.invalid, ErrorCode.emptyReply, ErrorCode.unknownKind,
          ErrorCode.unknownTool, ErrorCode.dictationMismatch:
          if attemptedAppLaunch {
            explanation = "I couldn't find that app in Applications."
          } else {
            switch effective {
            case .command(.openApp): explanation = "I couldn't find that app in Applications."
            case .command(.openURL): explanation = "I couldn't open that website."
            case .command(.openFolder): explanation = "I couldn't open that folder."
            case .command(.t3Read), .command(.readWaitingQuestion):
              explanation = "I couldn't read the agent's latest reply."
            default: explanation = "I couldn't understand that request. Try saying it another way."
            }
          }
        case ErrorCode.messageTooLong:
          explanation = "That's over the \(AgentMessage.limit.formatted()) character limit for an agent message. Your words are still on screen."
        case ErrorCode.overflow:
          explanation = "That conversation is too long. Try a shorter request."
        default: explanation = "I couldn't finish that request. Please try again."
        }
        // A failed routing request can contain unvalidated agent dictation.
        say(explanation)
      }
    }
  }
  /// The model picked this app. Protected apps wait for the user's own words, and an app
  /// the user never mentioned needs a confirmation.
  private func allowsModelLaunch(_ name: String, request: String) async throws -> Bool {
    let index = await index.value
    try Task.checkCancellation()
    guard let url = index.resolveURL(name) else { throw ErrorCode.appNotFound }
    let label = url.deletingPathExtension().lastPathComponent
    guard let id = Bundle(url: url)?.bundleIdentifier, !denied(id) else {
      say("I only open \(label) when you ask for it by name. Say open \(label).", localOnly: true)
      return false
    }
    if index.isNamed(url, in: request) { return true }
    let allowed = await confirmed(
      .ui(.openApp(label), .launch, app: label, target: nil), goal: request)
    try Task.checkCancellation()
    guard allowed else {
      playCancel()
      return false
    }
    resumeTurn()
    return true
  }

  private func stream(_ part: String, turn: UInt32) {
    guard turn == cfg.turn, generating, !Task.isCancelled else { return }
    if typedTurn {
      streamed = true
      m.bubble.say(part, turn: turn)
      return
    }
    if !streamed {
      event(.replyReady)
      clock.record(.ttsFirstChunkQueued)
      streamed = true
    }
    enqueueSpeech(part)
  }

  private func finishReply(_ reply: String, turn: UInt32) {
    if streamed {
      lastReply = reply
      lastReplyLocal = false
      if typedTurn { return endTypedTurn(reply) }
      if !sink.isSpeaking { finished(turn) }
    } else {
      say(reply, localOnly: m.config.useLocalFirst && routeUsed == .local)
    }
  }

  private func runTool(_ name: String, query: String, request: String) async throws {
    guard let tool = m.config.effectiveTools.first(where: { $0.name == name }) else {
      throw ErrorCode.unknownTool
    }
    let turn = cfg.turn
    let choice = routeUsed == .qwen && !m.config.strictLocalOnly ? .ollamaQwen : m.config.effectiveBrain
    var context = BrainContext()
    context.tools = m.config.effectiveTools
    context.exchanges = conversation.history()
    let output: String
    do {
      output = try await ToolRunner().run(tool, query: query, kill: kill)
    } catch {
      try Task.checkCancellation()
      guard !kill.isEngaged else { return }
      DiagnosticsLog.error(turn, error as? ErrorCode ?? .unavailable)
      let explanation = switch error {
      case ErrorCode.timeout: "The local tool timed out."
      case ErrorCode.invalid: "The local tool returned no usable answer."
      default: "The local tool is unavailable."
      }
      say(explanation, localOnly: true)
      return
    }
    try Task.checkCancellation()
    generating = true
    conversation.lastToolName = name
    if tool.allowCloud && choice.provider != nil { routeUsed = .cloud }
    let answer = try await brain.answerTool(
      tool, question: request, output: output, context: context, choice: choice,
      cap: m.config.dailyBudgetUSD
    ) { [weak self] part in self?.stream(part, turn: turn) }
    try Task.checkCancellation()
    generating = false
    switch answer {
    case .local(let reply):
      say(reply, localOnly: true)
    case .cloud(let reply):
      conversation.append(request, reply)
      finishReply(reply, turn: turn)
    }
  }

  func control(_ goal: String, _ action: UIAction? = nil) async {
    guard let mode = m.config.activeMode else {
      say(m.controlPaused
        ? "\(m.config.mode?.label ?? "Drive") is paused until you finish setup. Open the Jarvis menu to continue."
        : "Computer Use is off.")
      return
    }
    if let action, !action.runsDirectly(in: mode) {
      if case .scroll = action {
        say("Scrolling needs Background or Drive mode.")
      } else {
        say("Tabs and zoom need Drive mode.")
      }
      return
    }
    await runComputer(goal, action)
  }
  func command(_ cmd: Command, request: String? = nil) async throws {
    func acknowledge(_ reply: String) {
      if let request { conversation.append(request, reply) }
      say(reply)
    }
    switch cmd {
    case .runTool(let name, let query):
      try await runTool(name, query: query, request: request ?? query)
    case .usageSummary:
      let usage = await m.spend.usage()
      try Task.checkCancellation()
      say(usage.summary, localOnly: true)
    case .stop, .goQuiet:
      m.bubble = Bubble()
      event(.escape)
    case .stayOnCall, .mute, .studio(on: true):
      // Only a typed request gets here with the mic paused.
      if m.state.isMuted { return say("Listening is already paused. Resume it from the menu.", localOnly: true) }
      switch cmd {
      case .stayOnCall: startCall()
      case .mute: event(.muteToggled)
      default: event(.studioManualToggled)
      }
    case .hangUp:
      m.bubble = Bubble()
      if cfg.onCall { audio.play(.done) } else { Task { await brain.stop() } }  // hangUp() stops it on a call
      hangUp()
      event(.escape)
    case .studio(on: false):
      say(m.state == .muted(.studioManual) ? "Studio mode is on. Press ⌥S to turn it off."
        : "Studio mode is already off.")
    case .repeatLast: say(lastReply ?? "Nothing to repeat.", localOnly: lastReplyLocal)
    case .computerUse:
      m.config.mode = nil
      m.config.driveEnabled = false
      settingsChanged()
    case .openApp(let app):
      let label = await index.value.resolveName(app) ?? app
      try await index.value.open(app)
      try Task.checkCancellation()
      acknowledge("Opened " + label + ".")
    case .openURL(let raw, let browser):
      guard let url = URLResolver.validate(raw), let host = url.host else {
        throw ErrorCode.invalid
      }
      if let browser {
        guard let appURL = await index.value.resolveURL(browser),
          let id = Bundle(url: appURL)?.bundleIdentifier, isBrowser(id), !denied(id)
        else { throw ErrorCode.invalid }
        try Task.checkCancellation()
        _ = try await NSWorkspace.shared.open(
          [url], withApplicationAt: appURL, configuration: .init())
      } else {
        guard NSWorkspace.shared.open(url) else { throw ErrorCode.invalid }
      }
      try Task.checkCancellation()
      acknowledge("Opened " + host + ".")
    case .openFolder(let name):
      guard let path = resolveFolder(name, customFolders: m.config.customFolders),
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
      else { throw ErrorCode.invalid }
      acknowledge("Opened " + name + ".")
    case .scroll(let dir, let n): await control("scroll", .scroll(dx: 0, dy: dir == .up ? n : -n))
    case .tab(let op):
      let key: KeyName = op == .new ? .t : op == .close ? .w : .tab
      let mods: Set<Modifier> =
        op == .next ? [.control] : op == .previous ? [.control, .shift] : [.command]
      await control(
        op == .close ? "close window" : String(describing: op) + " tab",
        .keyCombo(key: key, modifiers: mods))
    case .zoom(let plus):
      await control(
        plus ? "zoom in" : "zoom out", .keyCombo(key: plus ? .plus : .minus, modifiers: [.command]))
    case .t3Status(let query):
      let result = try await cache.status(m.config.projects, lockFiles: m.config.lockFiles)
      try Task.checkCancellation()
      clock.record(.t3CacheRead)
      let report = Status.report(
        result.threads, query: query, stale: result.stale, partial: result.partial)
      conversation.lastThreads = report.listed
      acknowledge(report.summary)
    case .readWaitingQuestion(let index):
      let (ctx, _) = try await cache.read(m.config.projects)
      try Task.checkCancellation()
      let question = index.map { conversation.listed($0, fallback: ctx.threads) }
        ?? conversation.waitingQuestion(in: ctx.threads)
      guard let t = question else {
        say("No matching question in the projects I could read.")
        return
      }
      try await readThread(t)
    case .followAgent(let ref): try await followAgent(ref)
    case .unfollowAgents: unfollowAgents()
    case .agenda(let request): try await agenda(request)
    case .timer(let request): timerCommand(request)
    case .volume(let request):
      guard !m.state.isMuted || typedTurn else { return }
      say(request.perform(origin: turnOrigin, state: soundState, kill: kill), localOnly: true)
    case .music(let key):
      guard !m.state.isMuted || typedTurn else { return }
      say(key.send(allowed: broker.accessibilityGranted, state: soundState, kill: kill), localOnly: true)
    case .t3Open(let ref): try await openThread(ref)
    case .t3Read(let ref):
      let (ctx, _) = try await cache.read(m.config.projects)
      try Task.checkCancellation()
      guard let thread = conversation.resolve(
        ref, in: ctx.threads, read: true, projects: ctx.projects,
        threadProjects: ctx.threadProjects) else {
        let names = ThreadMatcher.ranked(ref, ctx.threads).prefix(2).filter { $0.1 > 0 }.map {
          $0.0.title
        }
        say(
          names.count == 2
            ? "Which thread, " + names.joined(separator: " or ") + "?"
            : "I couldn't match that thread.")
        return
      }
      try await readThread(thread)
    default: event(.escape)
    }
  }
  /// A paused mic blocks sound commands from the room, not from the keyboard.
  private var soundState: AudioState { typedTurn ? .thinking(turn: cfg.turn) : m.state }
  func readThread(_ t: ThreadSummary) async throws {
    do {
      try Task.checkCancellation()
      clock.record(.t3CliStart)
      let parts = try await runner.question(t)
      try Task.checkCancellation()
      clock.record(.t3CliEnd)
      try await remember(t)
      tail = Array(parts.dropFirst(2))
      say(
        parts.prefix(2).joined(separator: " ") + (tail.isEmpty ? "" : " Want the rest?"),
        localOnly: true)
    } catch ErrorCode.invalid {
      try Task.checkCancellation()
      say("I couldn't read the agent's latest reply.")
    }
  }
}
