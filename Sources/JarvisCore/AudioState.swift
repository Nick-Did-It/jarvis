import Foundation

public enum MuteReason: Equatable, Sendable {
  case manual, studioManual
  case studioAuto(StudioCause)
  case permissionMissing
}
public enum StudioCause: Equatable, Sendable {
  case abletonFrontmost, abletonInput
  case callApp(String)
  case otherAppInput(String)
  public var label: String {
    switch self {
    case .abletonFrontmost: return "Ableton Live is frontmost"
    case .abletonInput: return "Ableton Live is using the mic"
    case .callApp(let id): return "Call active (\(id))"
    case .otherAppInput(let id):
      if id == "com.apple.inputmethod.ironwood" { return "macOS Dictation is using the mic" }
      if let daw = dawName(for: id) { return "\(daw) is using the mic" }
      return "Another app is using the mic (\(id))"
    }
  }
}
public enum CaptureTrigger: Equatable, Sendable {
  case wake
  case pushToTalk(hold: Bool)
  case followUp, confirmation
  case call  // staying on the call, where no wake word is needed
  case thought(TurnOrigin)  // thinking out loud, until the person says they are done
}
/// Who could have started a turn. Room audio includes the wake word, follow-ups and voice
/// interruptions, so a video or another person can produce it. Push-to-talk needs a key or click.
/// On an open call nobody even has to say the name, so it ranks last.
public enum TurnOrigin: Int, Comparable, Sendable {
  case pushToTalk, roomAudio, openCall
  public static func < (a: TurnOrigin, b: TurnOrigin) -> Bool { a.rawValue < b.rawValue }
}
extension CaptureTrigger {
  public var origin: TurnOrigin {
    switch self {
    case .pushToTalk: .pushToTalk
    case .thought(let origin): origin
    case .wake, .followUp, .confirmation: .roomAudio
    case .call: .openCall
    }
  }
  /// Quiet and the usual time limit do not end these. The person does.
  public var staysOpen: Bool {
    switch self {
    case .thought, .pushToTalk(hold: true): true
    default: false
    }
  }
}
public enum BargeSource: Equatable, Sendable { case hotkey, escape, voice }

public enum AudioState: Equatable, Sendable {
  case muted(MuteReason)
  case listening  // wake spotting, VAD-gated recognition
  case capturing(CaptureTrigger, turn: UInt32)
  case thinking(turn: UInt32)
  case speaking(turn: UInt32, followUpAfter: Bool)
  case followUp(deadline: ContinuousClock.Instant)  // 20 s, no wake word needed
  case confirming(PendingAction.ID, deadline: ContinuousClock.Instant)
  case acting(turn: UInt32)  // computer-use session running
}

extension AudioState {
  public var hasActiveTurn: Bool {
    switch self {
    case .muted, .listening: false
    default: true
    }
  }

  public var isThinkingAloud: Bool {
    if case .capturing(.thought, _) = self { return true }
    return false
  }

  /// Esc is a system-wide hotkey, so claim it only while there is something to cancel, or for the
  /// second press of a double-Esc. A typed request made while muted has no state of its own.
  public func needsEscapeHotkey(
    tapActive: Bool, overlayVisible: Bool, typedWork: Bool = false, secondPress: Bool = false
  ) -> Bool {
    !tapActive && (hasActiveTurn || overlayVisible || typedWork || secondPress)
  }

  /// A notice starts without anyone asking, so sound in the room must not turn it into a request.
  public var takesVoiceInterruption: Bool {
    if case .speaking(_, followUpAfter: true) = self { return true }
    return false
  }

  public func shouldReopenHUD(hasPendingAction: Bool) -> Bool {
    hasPendingAction || hasActiveTurn
  }

  public var isMuted: Bool {
    if case .muted = self { return true }
    return false
  }

  public var listeningActionTitle: String {
    self == .muted(.manual) ? "Resume listening (⌥M)" : "Pause listening (⌥M)"
  }

  // A partial may rescue a command, but can never approve a pending action.
  public func transcript(final: String?, partial: String) -> String? {
    if let text = final?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
      return text
    }
    guard case .capturing = self else { return nil }
    let text = partial.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }
}

public enum AudioEvent: Equatable, Sendable {
  case wakeMatched(remainder: String?)
  case bareWake  // the final transcript held only the wake word
  case pttDown, pttUp, vadStart, vadEnd
  case typed  // a request from the keyboard, which leaves a paused mic paused
  case thoughtBegan(TurnOrigin), thoughtEnded
  case callSpeech  // words on an open call
  case transcriptFinal(String, audioStart: ContinuousClock.Instant)
  case replyReady, ttsStarted, ttsFinished
  case noticeReady  // Jarvis speaks first, with no follow-up window afterwards
  case bargeIn(BargeSource)
  case escape, doubleEscape
  case muteToggled
  case studioChanged(StudioCause?)
  case studioManualToggled
  case tick(ContinuousClock.Instant)  // 4 Hz timer for deadlines
  case pendingCreated(PendingAction.ID, deadline: ContinuousClock.Instant)
  case answerBy(ContinuousClock.Instant)  // the question ended or was asked again
  case pendingResolved
  case actingStarted, actingEnded
  case error(ErrorCode)
}

public enum AudioEffect: Equatable, Sendable {
  case startEngine, stopEngine  // stopEngine releases the mic (orange dot off)
  case startRecognition(preRollMs: Int)
  case stopRecognition
  case stopSpeechNow  // always first in the list when present
  case speak(String)
  case armEscape, disarmEscape
  case earcon(Earcon)  // .listen .done .cancel .error
  case route(String, turn: UInt32, origin: TurnOrigin)
  case resolvePending(confirm: Bool)
  case engageKillSwitch
  case mark(LatencyMark, turn: UInt32)
}
