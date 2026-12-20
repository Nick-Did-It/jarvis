import Accessibility
import JarvisCore

/// Typing to Jarvis. The answer stays on screen without a sound, and a paused mic stays paused, so
/// this works during a recording or for someone who does not speak.
extension Orchestrator {
  /// Opens the box. During a question it only takes the keyboard, so ⌘Return can answer it.
  func startTyping() {
    windows.popover.performClose(nil)
    if m.pending == nil {
      switch m.state {
      case .capturing(.thought, _): parkThought()
      case .capturing, .followUp, .acting:
        // The keys would be heard as part of the request, or belong to the app Jarvis works in.
        abortTurn()
        event(.escape)
      case .muted where executor.active: endTurn(clearSession: false)
      default: break
      }
      m.typing = true
    } else {
      m.pending?.takeKeyboard()
    }
    windows.refresh()
    windows.takeKeyboard()
  }

  func stopTyping() {
    guard m.typing else { return }
    m.typing = false
    // Muting hides what was said, and so does closing the box while muted.
    if m.state.isMuted, !m.typedBusy { m.bubble = Bubble() }
    windows.refresh()
  }

  func submitTyped() {
    let text = m.typedText
    guard !text.isEmpty, text.count <= AgentMessage.limit, m.pending == nil else { return }
    m.draft = ""
    if m.state.isThinkingAloud { parkThought() }
    abortTurn()
    turn()
    typedTurn = true
    kill.reset()
    let named = WakeMatcher().match(text)?.remainder != nil
    let request = named ? WakeMatcher.stripPrefix(text) : text
    m.bubble = Bubble()
    m.bubble.hear(request, turn: cfg.turn, exact: true)
    prefetch(whileMuted: true)
    event(.typed)
    m.typedBusy = true
    turnOrigin = .pushToTalk
    route(request)
    updateEscape()
    windows.refresh()
  }

  /// The answer is on screen. Jarvis says nothing and opens no follow-up window. VoiceOver reads it.
  func endTypedTurn(_ answer: String) {
    AccessibilityNotification.Announcement(answer).post()
    m.typedBusy = false
    event(.escape)
    windows.refresh()
  }

  /// The mic came back in the middle of a typed request, by itself or by hand. The request goes on
  /// as usual, so nothing in the room can start another one over it.
  func rejoinTypedTurn() {
    guard m.state == .listening else { return }
    if let p = m.pending {
      event(.pendingCreated(p.id, deadline: p.expiresAt))
    } else if m.typedBusy {
      event(.typed)
    }
  }

  /// Typed requests stay silent.
  func playCancel() { if !typedTurn { audio.play(.cancel) } }
}
