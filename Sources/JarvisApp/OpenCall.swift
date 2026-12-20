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

  func hangUp() {
    guard cfg.onCall else { return }
    cfg.onCall = false
    m.onCall = false
    // Whatever is being heard now was not meant for him.
    if m.state == .listening { cancelRecognition() }
    windows.refresh()
  }
}
