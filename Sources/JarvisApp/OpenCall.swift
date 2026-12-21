import JarvisCore

/// Staying on the call. Jarvis waits in `.listening` as always, only without needing his name, so
/// alerts and timers still come through and Esc stays free for other apps.
extension Orchestrator {
  func startCall() {
    cfg.onCall = true
    m.onCall = true
    callHeardAt = .now
    say("I'm on the call. Just talk, and say goodbye when you're done.", localOnly: true)
  }

  var readyCaption: String {
    cfg.onCall ? "On the call. No wake word needed." : "Ready. Say \"Jarvis\" or use push-to-talk."
  }

  /// Nothing half heard on a call, and no reply that would listen for more, carries on after waking.
  func goToSleep() {
    parkThought()
    if cfg.onCall {
      switch m.state {
      case .capturing, .speaking(_, followUpAfter: true): endTurn(clearSession: false)
      default: break
      }
    }
    hangUp()
    engineRecovery.noteWillSleep()
  }

  func hangUp() {
    guard cfg.onCall else { return }
    cfg.onCall = false
    m.onCall = false
    thoughtAskedUntil = nil
    if m.state == .listening {
      // Whatever is being heard now was not meant for him.
      cancelRecognition()
      m.caption = readyCaption
    }
    windows.refresh()
    // Every way off the call, spoken goodbye included, lets the warm local model go.
    Task { await brain.stop() }
  }
}
