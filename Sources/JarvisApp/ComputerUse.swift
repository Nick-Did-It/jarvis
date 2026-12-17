import Foundation
import JarvisBrain
import JarvisControl
import JarvisCore

extension Orchestrator {
  func wireControl() {
    release = { [weak self] in self?.executor.release() }
    cancelControl = { [weak self] in self?.executor.cancel() }
    configureControl = { [weak self] in self?.configureTap() }
    tap.onEscape = { [weak self] in self?.escape() }
    tap.onLoss = { [weak self] in
      guard let self else { return }
      tapActive = false
      event(.doubleEscape)
      arm(false)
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
    executor.onHide = { [weak self] in if self?.m.state == .listening { self?.arm(false) } }
  }
  func configureTap() {
    tap.stop()
    tapActive = false
    guard let mode = m.config.mode else {
      broker.disable()
      arm(false)
      return
    }
    broker.restore(for: mode)
    m.grants = broker.status(mode)
    if broker.authorizedForControl && m.grants.contains(.accessibility) {
      tapActive = tap.start(broker)
    }
    if !tapActive && (mode == .drive || mode == .background) {
      m.warning = "Input monitoring is unavailable. Background and Drive are disabled."
    }
    arm(false)
  }
  func runComputer(_ goal: String, _ action: UIAction?) async {
    guard broker.authorizedForControl else {
      say("Grant Computer Use in Settings first.")
      return
    }
    event(.actingStarted)
    do {
      var config = m.config
      if !config.strictLocalOnly, routeUsed == .qwen { config.brainChoice = .ollamaQwen }
      let allowQwen = config.effectiveBrain == .ollamaQwen
      let result = try await executor.execute(
        goal, direct: action, config: config,
        openApp: { [self] in try await index.value.open($0, controlled: true) },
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
        confirm: { [self] action, risk in
          let accepted = await withCheckedContinuation { continuation in
            onConfirmed = { continuation.resume(returning: $0) }
            ask(.ui(action, risk))
          }
          if !Task.isCancelled { event(.actingStarted) }
          return accepted
        })
      try Task.checkCancellation()
      event(.actingEnded)
      say(result, localOnly: true)
    } catch {
      guard !Task.isCancelled else { return }
      executor.cancel()
      event(.actingEnded)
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
