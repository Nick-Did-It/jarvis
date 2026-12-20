import JarvisCore

extension Orchestrator {
  func timerCommand(_ request: TimerRequest) {
    let now = Instant.now
    updateTimers(now)
    say(timers.run(request, at: now), localOnly: true)
  }

  func updateTimers(_ now: Instant) {
    timers.expire(into: &notices, at: now)
    let text = notices.timerText(at: now)
    if text.isEmpty, case .speaking(_, false) = m.state { return }
    if text != m.timerNotice {
      m.timerNotice = text
      windows.refresh()
    }
  }
}
