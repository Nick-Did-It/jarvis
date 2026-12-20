import Foundation
import JarvisBrain
import JarvisControl
import JarvisCore

extension Orchestrator {
  func openThread(_ ref: String) async throws {
    let cached = try? await cache.read(m.config.projects)
    try Task.checkCancellation()
    let unit = m.config.harnessKind == .t3 ? "thread" : "session"
    guard let (context, _) = cached,
      let thread = conversation.resolve(
        ref, in: context.threads, read: true, projects: context.projects,
        threadProjects: context.threadProjects) else {
      say(
        m.config.projects.isEmpty
          ? "I couldn't find that \(unit)."
          : "I couldn't find that \(unit) in your configured projects.",
        localOnly: true)
      return
    }
    if m.config.harnessKind != .t3 {
      if m.config.harnessKind == .antigravity {
        _ = try? await index.value.open("Antigravity")
        try Task.checkCancellation()
      }
      try await readThread(thread)
      return
    }
    try await remember(thread)
    guard !kill.isEngaged else { return }
    let pid: pid_t
    do {
      pid = try await index.value.open("T3 Code")
    } catch {
      try Task.checkCancellation()
      say("I couldn't open T3 Code.", localOnly: true)
      return
    }
    try Task.checkCancellation()
    if m.controlPaused {
      say("Opened T3 Code. Finish Jarvis setup so it can select \(thread.title).", localOnly: true)
      return
    }
    guard let mode = m.config.activeMode, broker.status(mode).contains(.accessibility) else {
      say("Opened T3 Code. Grant Accessibility in Settings so Jarvis can select \(thread.title).",
        localOnly: true)
      return
    }
    guard mode == .background || (mode == .drive && m.config.driveEnabled), tap.running else {
      say("Opened T3 Code. Selecting a thread needs Background or Drive with Input Monitoring.",
        localOnly: true)
      return
    }
    let result = await T3Sidebar.select(thread.title, pid: pid, mode: mode, kill: kill, tap: tap)
    try Task.checkCancellation()
    switch result {
    case .opened: say("Opened \(thread.title).", localOnly: true)
    case .missing:
      say("Opened T3 Code, but I couldn't find \(thread.title) in the sidebar.", localOnly: true)
    case .blocked:
      say("Opened T3 Code, but I couldn't select \(thread.title).", localOnly: true)
    }
  }

  func wireControl() {
    release = { [weak self] in self?.executor.release() }
    cancelControl = { [weak self] in self?.executor.cancel() }
    configureControl = { [weak self] in self?.configureTap() }
    tap.onEscape = { [weak self] in self?.escape() }
    tap.onLoss = { [weak self] in
      guard let self else { return }
      tapActive = false
      event(.doubleEscape)
      updateEscape()
    }
    tap.onTakeover = { [weak self] in
      guard let self, executor.active, m.pending == nil,
        m.config.mode == .drive || m.config.mode == .background
      else { return }
      executor.pause()
      job?.cancel()
      job = nil
      Task { await self.brain.stop() }
      say("You've got it.")
    }
    executor.marks = { [weak self] mark in self?.clock.record(mark) }
    executor.onHide = { [weak self] in if self?.m.state == .listening { self?.updateEscape() } }
  }
  func configureTap() {
    tap.stop()
    tapActive = false
    guard let mode = m.config.mode else {
      broker.disable()
      updateEscape()
      return
    }
    broker.restore(for: mode)
    m.grants = broker.status(mode)
    if broker.authorizedForControl && m.grants.contains(.accessibility) {
      tapActive = tap.start(broker)
    }
    let warning = "Input monitoring is unavailable. Background and Drive are disabled."
    if !tapActive && (mode == .drive || mode == .background) {
      m.warning = warning
    } else if m.warning == warning {
      m.warning = ""
    }
    updateEscape()
  }
  func confirmed(_ kind: PendingAction.Kind, goal: String) async -> Bool {
    await withCheckedContinuation { continuation in
      onConfirmed = { continuation.resume(returning: $0) }
      ask(kind, goal: goal)
    }
  }
  func runComputer(_ goal: String, _ action: UIAction?) async {
    guard broker.authorizedForControl else {
      say("Grant Computer Use in Settings first.")
      return
    }
    // "Continue" keeps the rules of the task it resumes.
    let task = goal == "continue" ? executor.pausedGoal ?? goal : goal
    if needsStartApproval(task, direct: action != nil, origin: turnOrigin) {
      guard await confirmed(.control(goal: goal), goal: task) else {
        if !Task.isCancelled { audio.play(.cancel) }
        return
      }
      guard !Task.isCancelled else { return }
    }
    // The keyboard has to belong to the app Jarvis is working in.
    stopTyping()
    event(.actingStarted)
    do {
      var config = m.config
      if !config.strictLocalOnly, routeUsed == .qwen { config.brainChoice = .ollamaQwen }
      let allowQwen = config.effectiveBrain == .ollamaQwen
      let result = try await executor.execute(
        goal, direct: action, config: config,
        openApp: { [self] in _ = try await index.value.open($0, controlled: true) },
        visionCheck: { [self] in
          guard allowQwen else { throw ErrorCode.unavailable }
          try await brain.checkResources()
        },
        plan: { [self] prompt, image in
          try Task.checkCancellation()
          if config.useCloudVision {
            guard !m.config.strictLocalOnly else { throw ErrorCode.denied }
            routeUsed = .cloud
            defer { m.updateSpend() }
            return try await m.cloud.planComputerStep(
              config.effectiveBrain, prompt: prompt,
              imageBase64: image, cap: config.dailyBudgetUSD)
          }
          if let image {
            guard allowQwen, !m.config.strictLocalOnly else { throw ErrorCode.denied }
            routeUsed = .qwen
            return try await brain.local(prompt, image: image, session: true)
          }
          guard apple.isAvailable else { throw ErrorCode.unavailable }
          return try await apple.plan(prompt)
        },
        confirm: { [self] pending in
          let accepted = await confirmed(pending, goal: task)
          if !Task.isCancelled { event(.actingStarted) }
          return accepted
        })
      try Task.checkCancellation()
      event(.actingEnded)
      if !result.isEmpty { say(result, localOnly: true) }
    } catch {
      guard !Task.isCancelled else { return }
      executor.cancel()
      event(.actingEnded)
      DiagnosticsLog.error(cfg.turn, error as? ErrorCode ?? .unavailable)
      if let e = error as? CloudError {
        say(e.spoken, localOnly: true)
      } else if let e = error as? ResourceDenied {
        say("Vision model is off because " + e.reason.message + ".")
      } else if error as? ErrorCode == .permission {
        say("Check Computer Use permissions in Settings.")
      } else if error as? ErrorCode == .timeout {
        say("I reached the computer task limit.")
      } else {
        say("I stopped the computer task.")
      }
    }
    await brain.stop()
  }
}
