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
  }
}
