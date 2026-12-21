import AppKit
import JarvisAudio
import JarvisBrain
import JarvisControl
import JarvisCore
import JarvisT3

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  let model = AppModel()
  var coordinator: Orchestrator!
  func applicationDidFinishLaunching(_ notification: Notification) {
    model.configureLoginItem(arguments: CommandLine.arguments)
    coordinator = Orchestrator(model)
    coordinator.start()
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    if coordinator?.windows.settings.isVisible == true {
      model.refreshLoginItem()
      model.refreshInstructions()
    }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    sender.activate(ignoringOtherApps: true)
    if model.state.shouldReopenHUD(hasPendingAction: model.pending != nil) {
      coordinator.windows.refresh()
    } else if model.config.needsSetup {
      model.openSetup?()
    } else {
      model.settings?()
    }
    return false
  }
  func applicationWillTerminate(_ notification: Notification) { coordinator.shutdown() }
  func applicationShouldSaveApplicationState(_ sender: NSApplication) -> Bool { false }
}
@MainActor final class Orchestrator {
  let m: AppModel, windows: Windows
  let audio = AudioPipeline(), asr = SpeechRecognizerLoop(), studio = StudioMonitor(),
    keys = HotkeyCenter(), broker = PermissionsBroker()
  lazy var localSpeech = SpeechSinkAV(audio.player)
  lazy var sink = HybridSpeechSink(localSpeech) { [weak m] text, voice in
    guard let m, !m.config.strictLocalOnly else { throw CancellationError() }
    defer { m.updateSpend() }
    do {
      let audio = try await m.cloud.synthesize(text, voice: voice, cap: m.config.dailyBudgetUSD)
      try Task.checkCancellation()
      m.voiceWarning = ""
      return audio
    } catch {
      try Task.checkCancellation()
      let reason: String
      switch error {
      case CloudError.http(let code): reason = "Gemini voice returned HTTP \(code)."
      case CloudError.missing: reason = "Add a Gemini key to use natural speech."
      case CloudError.cap: reason = "Daily cloud cap reached."
      default: reason = "Gemini voice is unavailable."
      }
      m.voiceWarning = reason + " Using the Mac voice."
      throw error
    }
  }
  let kill = KillSwitch(), apple = FoundationModelBrain(), ollama = OllamaClient()
  lazy var brain = BrainRouter(apple, ollama, cloud: m.cloud, model: m.config.ollamaModel) {
    [locks = m.config.lockFiles] in
    await SystemResourceProbe.snapshot(lockFiles: locks)
  }
  var conversation = Conversation()
  var runner: MultiHarnessRunner, cache: T3StatusCache
  private var harnessConfig: Config, lastSavedConfig: Config
  private var pendingSpeechLocale: String?
  private var updateTask: Task<Void, Never>?
  private var lastUpdateAttempt: Date?
  var cfg = AudioConfig(), clock = TurnClock(1), esc = DoubleEscDetector(), budget = WakeBudget(),
    engineRecovery = EngineRecovery()
  private var workspaceObservers = [NSObjectProtocol]()
  var job: Task<Void, Never>?, revealTask: Task<Void, Never>?, timer: Timer?, started: Instant?,
    soundStart: Instant?, quietUntil: Instant?, voiceTail: Instant?, finalDeadline: Instant?,
    partialQuietDeadline: Instant?, lastLevelAt: Instant?
  private(set) var vadActive = false
  var timers = VoiceTimers()
  private var captureNeedsWake = false
  var agents = AgentWatch(), announced: ThreadSummary?, notices = NoticeQueue(),
    idleSince = Instant.now
  /// The request came from the keyboard, so the answer is shown and not spoken.
  var typedTurn = false
  // Set with every routed transcript, from how that capture began.
  var turnOrigin = TurnOrigin.roomAudio
  var pendingInput: ConfirmInput?, tail = [String](), lastReply: String?, partial = "",
    streamed = false, generating = false, firstTokenRecorded = false
  private var unrevealed = [String]()
  var lastReplyLocal = false
  /// The brain answered the thought, so a request about something else may let it go.
  var thoughtAnswered = false
  /// Words from before recognition last started, and how long a bare name still answers the
  /// question about them.
  var thoughtPrefix = "", thoughtOrigin = TurnOrigin.roomAudio, thoughtAskedUntil: Instant?,
    thoughtRestartedAt: Instant?, thoughtDone = false, wordsAt = Instant.now, callHeardAt = Instant.now
  var lastRefresh = Instant.now, lastPoll = Instant.now, sessionStart: Instant?
  var routeUsed = RouteBadge.local {
    didSet { if oldValue != routeUsed { refreshRouteBadge() } }
  }
  /// The HUD shows the active local model family, not always "Qwen".
  func refreshRouteBadge() {
    m.routeBadge = routeUsed == .qwen ? OllamaModels.badgeName(for: m.config.ollamaModel) : routeUsed.rawValue
  }
  var cancelControl: (() -> Void)?,
    release: (() -> Void)?, onConfirmed: ((Bool) -> Void)?, configureControl: (() -> Void)?
  var tapActive = false {
    didSet { if m.inputMonitorActive != tapActive { m.inputMonitorActive = tapActive } }
  }
  let tap = EventTapMonitor()
  lazy var executor = ComputerUseExecutor(broker, kill, tap)
  var index = Task.detached(priority: .utility) { AppIndex() }
  init(_ model: AppModel) {
    m = model
    windows = Windows(model)
    harnessConfig = model.config
    lastSavedConfig = model.config
    runner = MultiHarnessRunner(config: model.config)
    cache = T3StatusCache(runner)
  }
  func start() {
    wireControl()
    if !m.config.driveEnabled && m.config.mode == .drive { m.config.mode = .dryRun }
    _ = try? ConfigStore.prepareInstructions()
    m.refreshApps = { [weak self] in
      self?.index = Task.detached(priority: .utility) { AppIndex() }
    }
    m.save = { [weak self] in self?.settingsChanged() }
    m.onLocalesRefreshed = { [weak self] in self?.applySpeechLocale() }
    m.checkUpdates = { [weak self] in self?.checkUpdates(manual: true) }
    checkUpdates()
    m.dismissTimers = { [weak self] in
      guard let self else { return }
      notices.dismissTimers()
      m.timerNotice = ""
      windows.refresh()
    }
    m.stop = { [weak self] in self?.endTurn(clearSession: false) }
    m.closeBubble = { [weak self] in
      guard let self else { return }
      // A thought waits out of sight while muted, so closing a typed answer must not discard it.
      if !m.state.isMuted {
        // "Which project?" may still hold a copy of the discarded words.
        if !m.thought.isEmpty { _ = conversation.takeDraft("cancel", projects: []) }
        m.thought = ""
      }
      m.bubble = Bubble()
      m.typing = false
      if m.state.hasActiveTurn {
        abortTurn()
        event(.escape)
      }
      windows.refresh()
    }
    m.thinkAloud = { [weak self] in
      guard let self, !m.state.isMuted, m.pending == nil else { return }
      windows.popover.performClose(nil)
      guard !m.state.isThinkingAloud else { return }
      abortTurn()
      // That stopped the recognizer, so a capture must not be taken over as if it were running.
      if case .capturing = m.state { event(.escape) }
      kill.reset()
      prefetch()
      beginThought(.pushToTalk, keeping: m.thought)
    }
    m.stayOnCall = { [weak self] in
      guard let self, !m.state.isMuted, m.pending == nil, !cfg.onCall else { return }
      windows.popover.performClose(nil)
      parkThought()
      abortTurn()
      turn()
      kill.reset()
      prefetch()
      startCall()
    }
    m.startTyping = { [weak self] in self?.startTyping() }
    m.stopTyping = { [weak self] in
      guard let self else { return }
      if m.typedBusy { endTurn(clearSession: false) }
      stopTyping()
    }
    m.escape = { [weak self] in
      guard let self, !tapActive else { return false }
      escape()
      return true
    }
    m.submitTyped = { [weak self] in self?.submitTyped() }
    m.doneThinking = { [weak self] in self?.doneThinking() }
    m.endCall = { [weak self] in self?.endTurn(clearSession: true) }
    m.newChat = { [weak self] in self?.event(.doubleEscape) }
    m.restart = { [weak self] in self?.restartKeepingThought() }
    m.mute = { [weak self] in self?.event(.muteToggled) }
    m.toggleStudio = { [weak self] in self?.event(.studioManualToggled) }
    m.talk = { [weak self] in
      guard let self else { return }
      self.windows.popover.performClose(nil)
      self.key(0, true)
      self.key(0, false)
    }
    m.testVoice = { [weak self] in
      guard let self else { return }
      self.windows.popover.performClose(nil)
      guard self.m.pending == nil else { return }
      self.abortTurn()
      self.turn()
      self.m.bubble = Bubble()
      self.say("Jarvis is online and listening.")
    }
    m.grant = { [weak self] p in
      guard let self else { return }
      broker.grant(p, mode: m.config.mode)
      configureControl?()
    }
    m.confirm = { [weak self] id, input in self?.answer(id, input) }
    audio.onBargeIn = { [weak self] in self?.interrupt() }
    let nc = NSWorkspace.shared.notificationCenter
    workspaceObservers = [
      nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) {
        [weak self] _ in MainActor.assumeIsolated {
          self?.goToSleep()
        }
      },
      nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
        [weak self] _ in MainActor.assumeIsolated { self?.engineRecovery.noteDidWake(at: .now) }
      },
    ]
    audio.onFrames = { [weak self] frames, _ in self?.asr.append(frames) }
    audio.onEvent = { [weak self] event, time in self?.vad(event, time) }
    audio.onLevel = { [weak self] peak in
      guard let self, self.windows.popover.isShown || self.m.setupStep == .voice else { return }
      let now = Instant.now
      if let last = self.lastLevelAt, last.duration(to: now) < .milliseconds(80) { return }
      self.lastLevelAt = now
      // Logarithmic meter mapping (-60 dBFS..0 dBFS -> 0..1) so studio preamps are visible.
      let db = 20 * log10(max(peak, 0.00001))
      self.m.micMeter.level = Float(max(0, min(1, (db + 60) / 60)))
    }
    asr.onPartial = { [weak self] text in self?.heard(text) }
    asr.onFinal = { [weak self] text in self?.final(text) }
    asr.onFailure = { [weak self] in self?.failedRecognition() }
    sink.onStarted = { [weak self] t in
      guard let self, self.cfg.turn == t else { return }
      self.audio.speechBegan()
      self.clock.record(.ttsFirstAudio)
    }
    sink.onChunkStarted = { [weak self] text, duration in
      self?.revealSpokenChunk(text, duration: duration)
    }
    localSpeech.onFailure = { [weak self] t in
      guard let self, self.cfg.turn == t else { return }
      DiagnosticsLog.error(t, .audio)
      self.abortTurn()
      self.event(.escape)
      self.showProblem("Voice playback failed. Check the output device or choose another voice.")
    }
    sink.onFinished = { [weak self] t in self?.finished(t) }
    studio.onChange = { [weak self] cause in self?.event(.studioChanged(cause)) }
    keys.onKey = { [weak self] key, down in self?.key(key, down) }
    configure()
    Task {
      await brain.monitor()
      // Setup explains each permission before macOS asks for it.
      if !m.config.needsSetup { await broker.launch() }
      m.grants = broker.status(m.config.mode)
      applySpeechLocale()
      configureControl?()
      studio.start()
      enable()
      m.refreshSpeechLocales()
      prefetch()
      // Show something once on launch so the user sees Jarvis is running and its state.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self = self] in
        guard let self else { return }
        if m.config.needsSetup { m.openSetup?() } else { windows.show() }
      }
      timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self = self] _ in
        MainActor.assumeIsolated { self?.tick() }
      }
    }
  }
  func enable() {
    guard m.state == .muted(.permissionMissing) else { return }
    guard requiredPermissions(nil).isSubset(of: m.grants), asr.available else {
      m.caption = "On-device speech unavailable. Check permissions."
      return
    }
    m.state = .listening
    if let cause = studio.cause { event(.studioChanged(cause)) } else { startEngine() }
    rejoinTypedTurn()
    windows.refresh()
  }
  func startEngine() {
    if let cause = studio.cause {
      event(.studioChanged(cause))
      return
    }
    do {
      try audio.start()
      cfg.voiceProcessing = audio.usingVoiceProcessing
      m.activeMic = audio.activeMicName
      m.activeChannels = audio.activeChannels
      if m.state == .listening { m.caption = readyCaption }
    } catch {
      m.state = .muted(.permissionMissing)
      m.bubble = Bubble()
      hangUp()
      m.caption =
        audio.selectedMicMissing
        ? "Selected microphone disconnected. Reconnect it or choose another in Settings."
        : "Microphone unavailable."
      DiagnosticsLog.error(cfg.turn, .audio)
      windows.refresh()
    }
  }
  func configure() {
    cfg.timeout = m.config.timeout
    audio.voiceProcessing = m.config.voiceProcessing
    // Both voices share the player. Apply the multiplier just once, including fallback.
    let usePitch = m.config.effectiveVoice == .gemini
    audio.speechRate = usePitch ? m.config.speechRate : 1
    localSpeech.speechRate = usePitch ? 1 : m.config.speechRate
    audio.micUID = m.config.micUID
    audio.micChannel = m.config.micChannel
    studio.other = m.config.muteWhenOtherAppUsesMic
    localSpeech.voiceID = m.config.voiceID
    if m.config.effectiveVoice == .system { m.voiceWarning = "" }
    sink.voiceEngine = m.config.effectiveVoice
    sink.geminiVoice = m.config.geminiVoice
    let ok = keys.configure(m.config.hotkeys)
    let typing = keys.configureTyping(HotkeyPolicy.typing(m.config.hotkeys))
    let selected = m.config.hotkeys[0]
    let (label, withShift) = switch selected {
    case Hotkey(49, 4096): ("⌃Space", "⌃⇧Space")
    case Hotkey(38, 4096): ("⌃J", "⌃⇧J")
    case Hotkey(38, 2048): ("⌥J", "⌥⇧J")
    default: ("custom shortcut", "Shift with your shortcut")
    }
    m.typingKey = typing ? withShift : ""
    m.activePTT =
      keys.pushToTalkRegistered
      ? "Push to talk is active on " + label + ". Tap once or hold to talk."
      : "Push to talk is unavailable. Use Talk now."
    if selected == Hotkey(49, 4096) && HotkeyCenter.conflict() {
      m.warning =
        "⌃Space also switches input sources in macOS. Choose ⌃J or ⌥J, or change Keyboard Shortcuts."
    } else if !keys.pushToTalkRegistered {
      m.warning = "Couldn’t register " + label + ". Choose another shortcut."
    } else {
      m.warning = ok ? "" : "Couldn’t register the mute or Studio shortcut."
    }
  }
  private func checkUpdates(manual: Bool = false) {
    guard !m.config.strictLocalOnly, updateTask == nil else { return }
    guard manual || UpdateSchedule.isDue(m.config, lastAttempt: lastUpdateAttempt) else { return }
    m.checkingUpdates = true
    updateTask = Task(priority: .utility) {
      defer {
        if !Task.isCancelled {
          updateTask = nil
          m.checkingUpdates = false
        }
      }
      guard !Task.isCancelled, !m.config.strictLocalOnly, manual || m.config.checkUpdatesWeekly
      else { return }
      lastUpdateAttempt = Date()
      let result = try? await m.cloud.checkForUpdate(currentVersion: m.installedVersion)
      guard !Task.isCancelled, !m.config.strictLocalOnly else { return }
      guard let result else {
        m.updateStatus = .failed
        return
      }
      m.updateStatus = result
      m.config.lastUpdateCheck = Date()
      do { try ConfigStore.save(m.config) } catch { m.warning = "Could not save settings." }
    }
  }

  func applySpeechLocale() {
    let resolved = SpeechLocale.resolve(
      saved: m.config.speechLocale, available: m.speechLocales,
      isAvailable: SpeechRecognizerLoop.isOnDeviceAvailable)
    m.speechLocaleFallback = resolved.fellBack
    guard asr.localeID != resolved.active else {
      pendingSpeechLocale = nil
      m.speechAvailable = asr.available
      return
    }
    guard SpeechLocale.canRebuild(in: m.state), m.pending == nil else {
      pendingSpeechLocale = resolved.active
      return
    }
    pendingSpeechLocale = nil
    cancelRecognition()
    asr.setLocale(resolved.active)
    m.speechAvailable = asr.available
  }

  func settingsChanged() {
    var localeOnly = lastSavedConfig
    localeOnly.speechLocale = m.config.speechLocale
    if localeOnly == m.config, (!SpeechLocale.canRebuild(in: m.state) || m.pending != nil) {
      lastSavedConfig = m.config
      hangUp()
      applySpeechLocale()
      do { try ConfigStore.save(m.config) } catch { m.warning = "Could not save settings." }
      return
    }
    if m.config.strictLocalOnly {
      updateTask?.cancel()
      updateTask = nil
      m.checkingUpdates = false
      m.updateStatus = nil
      m.resetKeys()
    }
    if !m.config.driveEnabled && m.config.mode == .drive { m.config.mode = .dryRun }
    let restart =
      (audio.voiceProcessing != m.config.voiceProcessing || audio.micUID != m.config.micUID
        || audio.micChannel != m.config.micChannel)
      && audio.engine.isRunning
    let keepCache = HarnessKind.canReuseT3Cache(from: harnessConfig, to: m.config)
    restartKeepingThought()
    if restart { audio.stop() }
    Task { [brain, model = m.config.ollamaModel] in await brain.setModel(model) }
    refreshRouteBadge()
    configure()
    studio.update()
    configureControl?()
    applySpeechLocale()
    if restart, case .listening = m.state { startEngine() }
    lastSavedConfig = m.config
    do { try ConfigStore.save(m.config) } catch { m.warning = "Could not save settings." }
    if !keepCache { prefetch() }
  }
  func tick() {
    let now = Instant.now
    if windows.settings.isVisible || m.state == .muted(.permissionMissing),
      lastPoll.duration(to: now) >= .seconds(2)
    {
      lastPoll = now
      let previous = m.grants
      m.grants = broker.status(m.config.mode)
      if m.speechAvailable != asr.available { m.speechAvailable = asr.available }
      // The stop test is a dead end without the monitor, so bring it back if it dropped.
      let stalled = m.setupStep == .control && m.canEnableDrive && !tapActive
      if m.config.mode != nil, m.grants != previous || stalled { configureControl?() }
      enable()
    }
    if lastRefresh.duration(to: now) >= .seconds(60) {
      lastRefresh = now
      checkUpdates()
      m.updateSpend()
      prefetch()
    }
    if pendingSpeechLocale != nil, SpeechLocale.canRebuild(in: m.state), m.pending == nil {
      applySpeechLocale()
    }
    if engineRecovery.shouldRestart(
      state: m.state, engineRunning: audio.engine.isRunning, studioBlocked: studio.cause != nil,
      lastFrame: audio.lastFrameAt, startedAt: audio.startedAt, now: now)
    {
      cancelRecognition()
      if case .speaking = m.state { stopSpeech(); event(.escape) }
      else if case .capturing = m.state { event(.escape) }
      else if case .followUp = m.state { event(.escape) }
      audio.stop()
      startEngine()
    }
    deliverNotices(now)
    if cfg.onCall, m.state == .listening,
      callHeardAt.duration(to: now) >= RecognitionPolicy.callIdleLimit
    {
      audio.play(.done)
      m.bubble = Bubble()
      hangUp()
    }
    if m.state.isThinkingAloud || cfg.onCall {
      sessionStart = now
      conversation.touch(at: now)
    }
    let typedSession = m.state.isMuted && sessionStart != nil && !m.typedBusy && m.pending == nil
    if m.state == .listening || typedSession, idleSince.duration(to: now) >= .seconds(300),
      sessionStart.map({ $0.duration(to: now) >= .seconds(300) }) ?? (!m.bubble.isEmpty || thoughtAnswered)
    {
      if thoughtAnswered { m.thought = "" }
      thoughtAnswered = false
      resetSession()
      windows.refresh()
    }
    windows.fit()
    if let end = finalDeadline, end <= now { failedRecognition() }
    if let quiet = partialQuietDeadline, quiet <= now {
      partialQuietDeadline = nil
      if case .capturing(let trigger, _) = m.state, trigger.staysOpen {
        // Hold-to-talk ends on key release and a thought when the person says so, not on silence.
      } else if case .capturing = m.state, !partial.isEmpty {
        endRecognition()
      } else if case .confirming = m.state, !partial.isEmpty {
        endRecognition()
      }
    }
    if m.state == .listening, vadActive, started == nil, finalDeadline == nil, asr.available,
      audio.engine.isRunning, quietUntil.map({ now >= $0 }) ?? true
    {
      // Resume wake listening after cooldown, ASR failure, or budget pause while sound continues.
      startWakeWindow(now)
    }
    if let start = started {
      if case .listening = m.state {
        switch budget.window(start: start, now: now, vadActive: vadActive, partial: partial) {
        case .keep: break
        case .restart(let preRollMs): begin(preRollMs, now)
        case .cancel: cancelRecognition()
        }
      } else if case .followUp = m.state {
        // The follow-up window owns the deadline until speech starts.
      } else if case .capturing(let trigger, _) = m.state {
        if RecognitionPolicy.expired(trigger, start: start, lastWords: wordsAt, now: now) {
          if m.state.isThinkingAloud { finishThought(quiet: true) } else { endRecognition() }
        }
      } else if case .confirming = m.state {
        if RecognitionPolicy.renewConfirmation(
          start: start, sound: soundStart ?? start, now: now, partial: partial, vadActive: vadActive)
        {
          begin(400, now)
        }
      } else if start.duration(to: now) >= .seconds(12) {
        endRecognition()
      }
    }
    if case .confirming = m.state {} else if let p = m.pending, now >= p.expiresAt {
      // Typed while the mic is paused, where the state machine keeps no clock.
      answer(p.id, .timeout)
    }
    switch m.state {
    case .confirming where cfg.readbackEnd == nil && !typedTurn: m.countdown = 0
    case .followUp(let d), .confirming(_, let d):
      m.countdown = max(0, Int(now.duration(to: d).components.seconds) + 1)
    default: break
    }
    event(.tick(now))
    updateEscape()
  }
  func prefetch(whileMuted: Bool = false) {
    if m.state.isMuted, !whileMuted { return }
    let projects = m.config.projects
    // A job lock pauses the general refresh. A thread someone asked about is still checked.
    let asked = agents.projects
    Task { [cache, locks = m.config.lockFiles] in
      if !asked.isEmpty, HeavyLockReader.held(paths: locks) {
        await cache.refresh(asked, background: false, partial: true)
      } else {
        await cache.refresh(projects, lockFiles: locks)
      }
      await noteAgents(from: cache)
    }
  }
  func showProblem(_ text: String) {
    m.caption = text
    m.problem = text
    windows.refresh()
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
      guard let self, self.m.problem == text else { return }
      self.m.problem = ""
      self.windows.refresh()
    }
  }
  func turn() {
    cfg.turn &+= 1
    clock = TurnClock(cfg.turn)
    streamed = false
    firstTokenRecorded = false
    typedTurn = false
    m.typedBusy = false
    revealTask?.cancel()
    revealTask = nil
    unrevealed = []
    generating = false
    // A noise burst alone must never re-arm control.
  }
  func key(_ id: UInt32, _ down: Bool) {
    if id == 0 {
      if case .muted = m.state { return }
      if case .confirming = m.state { return }
      if m.state.isThinkingAloud {
        if down { doneThinking() }
        return
      }
      if down {
        if !m.setup.usedPushToTalk { m.setup.usedPushToTalk = true }
        abortTurn()
        turn()
        m.bubble = Bubble()
        kill.reset()
        cfg.pttStart = .now
        clock.record(.pttDown)
        prefetch()
        event(.pttDown)
      } else {
        clock.record(.pttUp)
        event(.pttUp)
      }
    } else if down {
      switch id {
      case 1: event(.muteToggled)
      case 2: event(.studioManualToggled)
      case 3: escape()
      case 4:
        if m.typing, m.pending == nil, windows.hasKeyboard { stopTyping() } else { startTyping() }
      default: break
      }
    }
  }
  func escape() {
    defer { updateEscape() }
    if esc.press(at: .now) {
      // Only the event tap can stop Drive, so a press seen any other way proves nothing.
      if tapActive { m.setup.sawDoubleEsc = true }
      event(.doubleEscape)
    } else {
      if tapActive, !m.setup.sawEsc { m.setup.sawEsc = true }
      if m.state.isThinkingAloud { return parkThought() }
      stopTyping()
      // Typed while the mic is paused, where the state machine holds no question to cancel.
      if m.state.isMuted, let p = m.pending { return answer(p.id, .escape) }
      // With the monitor running, Esc arrives from every app. Only a live turn takes it.
      if m.state.hasActiveTurn || m.typedBusy { m.bubble = Bubble() }
      abortTurn()
      event(.escape)
      if m.state.isMuted { windows.refresh() }
    }
  }
  func updateEscape() {
    keys.arm(
      m.state.needsEscapeHotkey(
        tapActive: tapActive, overlayVisible: executor.visible,
        typedWork: m.typedBusy || m.pending != nil, secondPress: esc.awaitsSecond(at: .now)))
  }
  func event(_ e: AudioEvent) {
    let old = m.state
    if case .followUp = old, e == .vadStart { kill.reset() }
    switch e {
    case .doubleEscape, .muteToggled, .studioManualToggled:
      m.thought = ""
      m.draft = ""
    default: break  // Studio mode can also start by itself, which must not lose a thought.
    }
    if e == .doubleEscape { hangUp() }
    let (new, effects) = reduce(old, e, now: .now, config: cfg)
    if old != new {
      if case .followUp = new { m.countdown = 20 }
      m.problem = ""
      m.state = new
      if new.isMuted { hangUp() }
      // The end of his own voice must not count as the next request.
      if cfg.onCall {
        switch old {
        case .speaking, .confirming:
          voiceTail = .now.advanced(by: .milliseconds(250))
          quietUntil = voiceTail
        default: break
        }
      }
    }
    // The wake word turns a running recognition into a request, which a pause must not cut.
    asr.joinsSegments = new != .listening
    if case .capturing = new {
      audio.capturing = true
      if old != new { audio.hang = RecognitionPolicy.captureHangMs(partial, state: new) }
    } else {
      audio.capturing = false
      audio.hang = new == .listening ? 750 : 1100
    }
    audio.bargeInEnabled = new.takesVoiceInterruption && m.config.bargeInEnabled
    for effect in effects {
      switch effect {
      case .startEngine: startEngine()
      case .stopEngine:
        audio.stop()
        purge()
      case .startRecognition(let ms): begin(ms, .now)
      case .stopRecognition:
        if case .capturing = new { endRecognition() } else { cancelRecognition() }
      case .stopSpeechNow: stopSpeech()
      case .armEscape, .disarmEscape: updateEscape()
      case .speak(let text):
        cfg.reprompted = true
        cfg.readbackEnd = nil
        cancelRecognition()
        m.pending?.questionRepeats(at: .now)
        if let p = m.pending { event(.answerBy(p.expiresAt)) }
        enqueueSpeech(text, localOnly: true)
      case .earcon(let sound): audio.play(sound)
      case .route(let text, _, let origin):
        turnOrigin = origin
        route(text)
      case .resolvePending(let confirmed):
        // An answer belongs to the action it was asked about.
        if case .confirming(let id, _) = old, id != m.pending?.id { break }
        resolved(confirmed)
      case .engageKillSwitch:
        clock.record(.killEvent)
        kill.engage()
        release?()
        stopSpeech()
        purge()
        clock.record(.killDone)
      case .mark(let mark, _): clock.record(mark)
      }
    }
    if old != new {
      if new == .listening {
        idleSince = .now
        // On a call the answer comes from here, so only the time limit closes the question.
        if !cfg.onCall { thoughtAskedUntil = nil }
        // Keep short-term conversation memory across turns until the 5-minute idle timeout or mute.
        m.caption = readyCaption
      } else if case .muted(.studioAuto(let cause)) = new {
        m.caption = "Auto-muted: \(cause.label)."
      } else if case .muted(.studioManual) = new {
        m.caption = "Studio mode on (press ⌥S to resume)."
      } else if case .muted(.manual) = new {
        m.caption = "Listening paused (press ⌥M to resume). Icon stays in the menu bar."
      }
      windows.refresh()
    } else if e == .doubleEscape {
      windows.refresh()
    }
    if old.isMuted { rejoinTypedTurn() }
  }
  func resetSession(clearCache: Bool = false) {
    sessionStart = nil
    apple.resetSession()
    conversation.clear()
    // Drop session bodies and handles together. An old refresh can only update its old cache.
    if clearCache || !HarnessKind.canReuseT3Cache(from: harnessConfig, to: m.config) {
      let old = cache
      if harnessConfig.harnessKind != m.config.harnessKind {
        agents = AgentWatch()
        announced = nil
      }
      harnessConfig = m.config
      runner = MultiHarnessRunner(config: m.config)
      cache = T3StatusCache(runner)
      Task { await old.clear() }
    }
    m.bubble = Bubble()
    lastReply = nil
    tail = []
  }
  func revealSpokenChunk(_ chunk: String, duration: Double) {
    revealTask?.cancel()
    // An alert is not an answer, so it must not replace the last request.
    guard m.state.takesVoiceInterruption else { return }
    revealRest()
    let words = chunk.split(whereSeparator: \.isWhitespace).map(String.init)
    unrevealed = words
    guard !words.isEmpty else { return }
    let speed = m.config.effectiveVoice == .gemini ? max(0.85, m.config.speechRate) : 1.0
    let total = max(0.25, (duration / speed) * 0.92)
    let stepMs = max(35, Int((total * 1000) / Double(words.count)))
    revealTask = Task { @MainActor [weak self, turn = cfg.turn] in
      for (idx, word) in words.enumerated() {
        guard let self, !Task.isCancelled, self.cfg.turn == turn, !self.unrevealed.isEmpty else { return }
        self.unrevealed.removeFirst()
        self.m.bubble.say(word, turn: turn)
        if idx + 1 < words.count {
          try? await Task.sleep(for: .milliseconds(stepMs))
        }
      }
    }
  }
  /// The voice can finish before the words do.
  private func revealRest() {
    m.bubble.say(unrevealed.joined(separator: " "), turn: cfg.turn)
    unrevealed = []
  }
  func stopSpeech() {
    revealTask?.cancel()
    revealTask = nil
    unrevealed = []
    audio.speechEnded()
    if sink.isSpeaking {
      clock.record(.bargeInEvent)
      sink.stopNow()
      clock.record(.speechStopped)
    }
  }
  func endTurn(clearSession: Bool) {
    guard m.canEnd else { return }
    abortTurn()
    // While muted the state machine holds no question to cancel.
    if m.state.isMuted, let p = m.pending { answer(p.id, .escape) }
    if clearSession {
      // Hanging up leaves an unsent thought on screen, as saying goodbye does.
      if !cfg.onCall { m.thought = "" }
      hangUp()
      resetSession()
      Task { await brain.stop() }
    }
    m.countdown = 0
    event(.escape)
    windows.refresh()
  }
  func interrupt() {
    guard m.state.takesVoiceInterruption, m.config.bargeInEnabled else { return }
    abortTurn()
    turn()
    clock.record(.vadStart)
    event(.bargeIn(.voice))
  }
  func abortTurn() {
    stopSpeech()
    job?.cancel()
    job = nil
    cancelControl?()
    m.typedBusy = false
    generating = false
    cancelRecognition()
    // A cancelled reply unloads itself. An idle warm model stays loaded for the next turn.
    Task { await brain.cancelTurn() }
  }
  func purge(clearCache: Bool = false) {
    abortTurn()
    Task { await brain.stop() }
    onConfirmed?(false)
    onConfirmed = nil
    m.pending = nil
    pendingInput = nil
    let previous = cache
    resetSession(clearCache: clearCache)
    if previous === cache { Task { await previous.cancelRefresh() } }
    audio.clear()
    vadActive = false
    quietUntil = nil
    soundStart = nil
    partial = ""
  }
  func shutdown() {
    for obs in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(obs) }
    workspaceObservers = []
    updateTask?.cancel()
    kill.engage()
    release?()
    purge(clearCache: true)
    audio.stop()
  }
  func begin(_ ms: Int, _ t: Instant) {
    cancelRecognition()
    if case .capturing(let trigger, _) = m.state, trigger.origin == .pushToTalk { audio.openEchoGate() }
    captureNeedsWake = m.state == .listening && !cfg.onCall
    started = t
    // Rolling a wake window must preserve the start of the ambient sound.
    if m.state != .listening { soundStart = t }
    partial = ""
    if !m.state.isThinkingAloud { wordsAt = t }
    asr.joinsSegments = m.state != .listening
    do {
      try asr.begin(
        preRoll: audio.preRoll(ms),
        contextualStrings: RecognitionPolicy.contextualStrings(m.config.projects))
    } catch { failedRecognition() }
  }
  func cancelRecognition() {
    captureNeedsWake = false
    started = nil
    finalDeadline = nil
    partialQuietDeadline = nil
    asr.cancel()
    partial = ""
  }
  func endRecognition() {
    guard started != nil else { return }
    started = nil
    partialQuietDeadline = nil
    finalDeadline = .now.advanced(by: .seconds(2))
    asr.end()
  }
  func failedRecognition() {
    if m.state.isThinkingAloud { return recognitionEndedWhileThinking(partial, words: []) }
    if let usable = m.state.transcript(final: nil, partial: partial) {
      final(usable)
      return
    }
    cancelRecognition()
    if case .capturing = m.state {
      event(.error(.audio))
      showProblem("I didn’t catch that. Try Talk now or check the mic level.")
    } else if case .followUp = m.state {
      event(.escape)
    }
  }
  private func startWakeWindow(_ time: Instant) {
    quietUntil = nil
    guard budget.admit(time) else { return }
    turn()
    clock.record(.vadStart)
    begin(WakeBudget.preRollMs(at: time, voiceTail: voiceTail), time)
  }
  func vad(_ e: AudioEvent, _ t: Instant) {
    if e == .vadStart {
      vadActive = true
      soundStart = t
      switch m.state {
      case .listening:
        if let quietUntil, t < quietUntil { return }
        startWakeWindow(t)
      case .speaking where audio.usingVoiceProcessing:
        interrupt()
      case .followUp:
        started = t
        turn()
        clock.record(.vadStart)
        event(.vadStart)
      case .confirming:
        if started == nil, let end = cfg.readbackEnd, t >= end.advanced(by: .milliseconds(150)) {
          let elapsed = end.duration(to: t).components
          let elapsedMs =
            Int(elapsed.seconds) * 1000
            + Int(elapsed.attoseconds / 1_000_000_000_000_000)
          begin(min(400, (elapsedMs - 150).clamped), t)
        }
      default: break
      }
    } else if e == .vadEnd {
      vadActive = false
      clock.record(.vadEnd)
      switch m.state {
      case .listening:
        quietUntil = [soundStart.flatMap { WakeBudget.quietUntil(after: $0, end: t) }, voiceTail]
          .compactMap { $0 }.max()
        // A short wake may arrive only as the final result after endAudio.
        endRecognition()
      case .confirming: endRecognition()
      default: event(.vadEnd)
      }
    }
  }
  func heard(_ text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let changed = trimmed != partial
    partial = trimmed
    if changed {
      wordsAt = .now
      callHeardAt = .now
    }
    if m.state.isThinkingAloud { return hearThought(trimmed, words: asr.closedWords) }
    if case .followUp = m.state {
      // Transition even if EnergyVAD didn't cross threshold on a quiet studio mic.
      started = .now
      turn()
      clock.record(.vadStart)
      event(.vadStart)
      if opensThought(trimmed, .roomAudio) { return }
      m.bubble.hear(trimmed, turn: cfg.turn)
      partialQuietDeadline = Instant.now.advanced(by: RecognitionPolicy.partialTimeout())
      return
    }
    if case .capturing(let trigger, _) = m.state {
      if opensThought(trimmed, trigger.origin) { return }
      m.bubble.hear(trimmed, turn: cfg.turn)
      if changed {
        audio.hang = RecognitionPolicy.captureHangMs(trimmed, state: m.state)
        partialQuietDeadline = Instant.now.advanced(by: RecognitionPolicy.partialTimeout())
      }
      return
    }
    if case .confirming = m.state {
      if changed { partialQuietDeadline = Instant.now.advanced(by: RecognitionPolicy.confirmationQuiet) }
      return
    }
    if case .listening = m.state, cfg.onCall {
      kill.reset()
      started = .now
      event(.callSpeech)
      if opensThought(trimmed, .openCall) { return }
      m.bubble.hear(trimmed, turn: cfg.turn)
      partialQuietDeadline = Instant.now.advanced(by: RecognitionPolicy.partialTimeout())
      return
    }
    if case .listening = m.state, let wake = WakeMatcher().match(trimmed) {
      kill.reset()
      started = .now
      clock.record(.wakeMatched)
      if !m.setup.heardWake { m.setup.heardWake = true }
      prefetch()
      m.bubble = Bubble()
      m.bubble.hear(trimmed, turn: cfg.turn)
      event(.wakeMatched(remainder: wake.remainder))
      if opensThought(trimmed, .roomAudio) { return }
      partialQuietDeadline = Instant.now.advanced(
        by: RecognitionPolicy.partialTimeout(bareWake: wake.remainder == nil))
    }
  }
  func final(_ result: String) {
    let closedWords = asr.closedWords
    if m.state.isThinkingAloud {
      return recognitionEndedWhileThinking(result.isEmpty ? partial : result, words: closedWords)
    }
    guard let text = m.state.transcript(final: result, partial: partial) else {
      failedRecognition()
      return
    }
    // Some on-device tasks deliver a final with no preceding partial or VAD start.
    switch m.state {
    case .listening, .followUp: heard(text)
    default: break
    }
    if m.state.isThinkingAloud { return recognitionEndedWhileThinking(text, words: closedWords) }
    let time = started ?? soundStart ?? .now
    let needsWake = captureNeedsWake
    let lastPartial = partial
    cancelRecognition()
    clock.record(.asrFinal)
    if case .confirming = m.state {
      // Keep the HUD open for review. Voice can still cancel it.
      if let p = m.pending, p.requiresClick,
        case let said = confirmation(.transcript(text), reprompted: false), said != .cancelled {
        if said == .confirmed, m.approvalHint.isEmpty {
          m.approvalHint = p.physicalOnly || cfg.onCall || m.config.voiceConfirmOnWake
            ? "I heard you, but this one needs the button."
            : "I heard you, but spoken approval is off. Click Confirm, or turn it on in Settings → Speech."
          windows.refresh()
        }
        // Continuous sound may never start another VAD window, so keep listening for "cancel".
        if vadActive { begin(0, .now) }
        return
      }
      pendingInput = .transcript(text)
      event(.transcriptFinal(text, audioStart: time))
      return
    }
    guard case .capturing(let trigger, _) = m.state else { return }
    switch WakeBudget.finalAction(for: text, partial: lastPartial, requiresWake: needsWake) {
    case .bareWake:
      event(.bareWake)
    case .route(let routed) where ThoughtPhrase.rest(routed) != nil:
      beginThought(trigger.origin, keeping: unansweredThought)
      recognitionEndedWhileThinking(routed, words: closedWords)
    case .route(let routed):
      m.bubble.hear(routed, turn: cfg.turn, exact: true)
      event(.transcriptFinal(routed, audioStart: time))
    case .ignore:
      m.bubble = Bubble()
      event(.escape)
    }
  }
  func finished(_ t: UInt32) {
    guard t == cfg.turn else { return }
    audio.speechEnded()
    if generating { return }
    if m.state.takesVoiceInterruption {
      revealTask?.cancel()
      revealRest()
    }
    clock.record(.ttsDone)
    if case .confirming = m.state {
      let end = Instant.now
      cfg.readbackEnd = end
      m.pending?.questionEnded(at: end)
      if let p = m.pending { event(.answerBy(p.expiresAt)) }
      // Continuous sound may never produce another VAD start. Don't restart an
      // earlier voice-triggered window or listen through a later reprompt.
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(RecognitionPolicy.confirmationDelayMs)) {
        [weak self] in
        guard let self, self.finalDeadline == nil,
          RecognitionPolicy.canStartConfirmation(turn: t, readback: end, config: self.cfg,
            state: self.m.state, started: self.started) else { return }
        self.begin(0, .now)
      }
      return
    }
    guard case .speaking = m.state else { return }
    if audio.usingVoiceProcessing {
      event(.ttsFinished)
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
        guard let self, self.cfg.turn == t, case .speaking = self.m.state else { return }
        self.event(.ttsFinished)
      }
    }
  }
  func enqueueSpeech(_ text: String, localOnly: Bool = false) {
    sink.enqueue(text, turn: cfg.turn, localOnly: localOnly || m.config.strictLocalOnly)
  }
  func say(_ raw: String, localOnly: Bool = false) {
    let text = TextCleaner.clean(raw)
    guard !text.isEmpty else {
      m.typedBusy = false
      event(.escape)
      return
    }
    lastReply = text
    lastReplyLocal = localOnly
    m.bubble.restartReply()
    if typedTurn {
      m.bubble.say(text, turn: cfg.turn)
      return endTypedTurn(text)
    }
    event(.replyReady)
    clock.record(.ttsFirstChunkQueued)
    if m.config.effectiveVoice == .gemini && !localOnly {
      var chunker = SentenceChunker()
      let parts = chunker.delta(text) + chunker.finish()
      for part in parts.isEmpty ? [text] : parts { enqueueSpeech(part) }
    } else {
      enqueueSpeech(text, localOnly: localOnly)
    }
  }
  func ask(_ kind: PendingAction.Kind, goal: String = "") {
    if m.config.strictLocalOnly {
      switch kind {
      case .t3Start, .t3Send:
        say("Local-only mode is on. I can't send to an agent.", localOnly: true)
        return
      case .ui, .control, .agenda: break
      }
    }
    let p = PendingAction(
      kind, timeout: cfg.timeout, harnessKind: m.config.harnessKind,
      origin: carriesThought(kind) ? max(thoughtOrigin, turnOrigin) : turnOrigin,
      // On a call anyone in the room can be heard, so the setting adds nothing there.
      voiceOnWake: m.config.voiceConfirmOnWake && !cfg.onCall, typed: typedTurn, goal: goal)
    stopSpeech()
    cancelRecognition()
    cfg.readbackEnd = nil
    cfg.reprompted = false
    pendingInput = nil
    m.pending = p
    m.approvalHint = ""
    m.countdown = 0
    event(.pendingCreated(p.id, deadline: p.expiresAt))
    if typedTurn {
      // The panel still has the keyboard, unless the person has moved on to another app. Taking it
      // back there could turn a ⌘Return meant for that app into an approval.
      windows.refresh()
    } else {
      enqueueSpeech(p.readback, localOnly: true)
    }
  }
  private func carriesThought(_ kind: PendingAction.Kind) -> Bool {
    switch kind {
    case .t3Start(let plan): !m.thought.isEmpty && plan.message == m.thought
    case .t3Send(let plan): !m.thought.isEmpty && plan.message == m.thought
    case .ui, .control, .agenda: false
    }
  }
  /// Stay in this turn after an approval, so new sound cannot start another one.
  func resumeTurn() {
    if typedTurn {
      m.typedBusy = true
      windows.refresh()
    }
    // A typed request never turns a paused mic back on.
    if !m.state.isMuted { m.state = .thinking(turn: cfg.turn) }
    updateEscape()
  }
  func answer(_ id: PendingAction.ID, _ input: ConfirmInput) {
    guard let p = m.pending, p.id == id else { return }
    pendingInput = input
    if case .click = input { tap.settleAfterClick() }
    stopSpeech()
    event(.pendingResolved)
    resolved(resolve(p, input, reprompted: true) == .confirmed)
  }
  func resolved(_ ok: Bool) {
    guard let p = m.pending else { return }
    let input = pendingInput ?? .timeout
    m.pending = nil
    pendingInput = nil
    windows.refresh()
    let allowed = ok && !kill.isEngaged && resolve(p, input, reprompted: true) == .confirmed
    if let cb = onConfirmed {
      onConfirmed = nil
      cb(allowed)
      return
    }
    guard allowed, !m.config.strictLocalOnly, p.harnessKind == m.config.harnessKind else {
      playCancel()
      return
    }
    resumeTurn()
    job = Task {
      do {
        clock.record(.t3CliStart)
        var context = await cache.context()
        try Task.checkCancellation()
        context.projects = checkedProjects
        let receipt = try await runner.dispatch(p, input: input, context: context, kill: kill)
        clock.record(.t3CliEnd)
        if carriesThought(p.kind) { m.thought = "" }
        try Task.checkCancellation()
        let acknowledgement = conversation.recordDelivery(p, startedThreadID: receipt.threadId)
        switch p.kind {
        case .t3Send(let plan):
          if m.config.harnessKind != .t3, let project = await cache.project(for: plan.thread),
            let updated = await cache.startedThread(plan.thread.threadId, in: project) {
            try await remember(updated)
          } else {
            try await remember(plan.thread)
          }
        case .t3Start(let plan) where p.harnessKind == .t3:
          // The receipt verifies delivery. The slower list is only for follow-up references.
          say(acknowledgement, localOnly: true)
          if let id = receipt.threadId, let thread = await cache.startedThread(id, in: plan.project) {
            try Task.checkCancellation()
            conversation.attachStartedThread(thread)
          }
          if !Task.isCancelled { prefetch() }
          return
        case .t3Start(let plan):
          if let threadID = receipt.threadId {
            let thread = await cache.startedThread(threadID, in: plan.project)
            try Task.checkCancellation()
            conversation.activeThread = thread
          }
        case .ui, .control, .agenda: break
        }
        try Task.checkCancellation()
        prefetch()
        let reply = receipt.reply.map(TextCleaner.clean) ?? ""
        say(reply.isEmpty ? acknowledgement : reply.count <= 180 ? reply : "Done. Ask me to read the reply.",
          localOnly: true)
      } catch { if !Task.isCancelled { say("I couldn't verify delivery. Check \(m.config.harnessKind.label).") } }
    }
  }
}
extension Int { fileprivate var clamped: Int { Swift.max(0, self) } }
