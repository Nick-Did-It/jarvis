import Foundation

public func reduce(_ s: AudioState, _ e: AudioEvent, now: Instant, config c: AudioConfig) -> (
  AudioState, [AudioEffect]
) {
  let idle: (AudioState, [AudioEffect]) = (.listening, [.stopRecognition, .disarmEscape])
  let mute: [AudioEffect] = [.stopSpeechNow, .stopRecognition, .stopEngine, .disarmEscape]
  func capture(_ trigger: CaptureTrigger, _ effects: [AudioEffect] = []) -> (
    AudioState, [AudioEffect]
  ) {
    (.capturing(trigger, turn: c.turn), effects + [.armEscape])
  }
  switch (s, e) {
  case (_, .doubleEscape):
    var next: AudioState = .listening
    if case .muted = s { next = s }
    return (
      next, [.engageKillSwitch, .stopSpeechNow, .resolvePending(confirm: false), .disarmEscape]
    )
  case (.muted(.manual), .muteToggled), (.muted(.studioManual), .studioManualToggled),
    (.muted(.studioAuto), .studioChanged(nil)):
    return (.listening, [.startEngine])
  case (.muted(.manual), _), (.muted(.permissionMissing), _): break
  case (_, .muteToggled): return (.muted(.manual), mute)
  case (.muted(.studioManual), _): break
  case (_, .studioManualToggled): return (.muted(.studioManual), mute)
  case (_, .studioChanged(let cause?)): return (.muted(.studioAuto(cause)), mute)
  case (.muted, _): break
  case (_, .pendingCreated(let id, let deadline)):
    return (.confirming(id, deadline: deadline), [.armEscape])
  case (.confirming(let id, let deadline), _):
    func resolve(_ b: Bool) -> (AudioState, [AudioEffect]) {
      (.listening, [.stopSpeechNow, .stopRecognition, .resolvePending(confirm: b), .disarmEscape])
    }
    if now >= deadline { return resolve(false) }
    switch e {
    case .escape: return resolve(false)
    case .tick(let t) where t >= deadline: return resolve(false)
    case .pendingResolved: return idle
    case .answerBy(let end): return (.confirming(id, deadline: end), [])
    case .transcriptFinal(let text, let start):
      guard let end = c.readbackEnd, start >= end.advanced(by: .milliseconds(150)) else { break }
      switch confirmation(.transcript(text), reprompted: c.reprompted) {
      case .confirmed: return resolve(true)
      case .cancelled: return resolve(false)
      case .reprompt: return (s, [.speak(PendingAction.question)])
      }
    default: break
    }
  case (_, .escape), (.speaking, .bargeIn(.escape)): return (.listening, [.stopSpeechNow] + idle.1)
  case (.speaking(_, followUpAfter: true), .bargeIn(.voice)):
    return capture(c.onCall ? .call : .wake, [.stopSpeechNow, .startRecognition(preRollMs: 400)])
  case (_, .pttDown), (.speaking, .bargeIn(.hotkey)):
    return capture(.pushToTalk(hold: true), [.stopSpeechNow, .startRecognition(preRollMs: 0)])
  case (_, .typed): return (.thinking(turn: c.turn), [.stopSpeechNow, .stopRecognition, .armEscape])
  case (.capturing(.pushToTalk(true), let turn), .pttUp):
    if let start = c.pttStart, now < start.advanced(by: .milliseconds(300)) {
      return (.capturing(.pushToTalk(hold: false), turn: turn), [])
    }
    return (s, [.stopRecognition])
  // Already recording, so switch over without losing a word.
  case (.capturing(let trigger, let turn), .thoughtBegan):
    return (.capturing(.thought(trigger.origin), turn: turn), [.earcon(.listen)])
  case (_, .thoughtBegan(let origin)):
    return capture(.thought(origin), [.stopSpeechNow, .earcon(.listen), .startRecognition(preRollMs: 0)])
  case (.capturing(.thought, let turn), .thoughtEnded): return (.thinking(turn: turn), [])
  case (.capturing(let trigger, _), .vadEnd) where trigger.staysOpen: break
  case (.capturing, .vadEnd): return (s, [.stopRecognition])
  case (.listening, .callSpeech) where c.onCall: return capture(.call)
  // Still on the call, so there is no follow-up window to open or close.
  case (.capturing, .bareWake) where c.onCall, (.speaking(_, true), .ttsFinished) where c.onCall:
    return idle
  case (.listening, .wakeMatched): return capture(.wake, [.earcon(.listen)])
  case (.capturing(let trigger, let t), .transcriptFinal(let text, _)):
    return (.thinking(turn: t), [.route(text, turn: t, origin: trigger.origin)])
  case (.capturing, .bareWake):
    return (
      .followUp(deadline: now.advanced(by: .seconds(20))),
      [.armEscape, .startRecognition(preRollMs: 0)]
    )
  case (.listening, .noticeReady):
    return (.speaking(turn: c.turn, followUpAfter: false), [.armEscape])
  case (_, .replyReady): return (.speaking(turn: c.turn, followUpAfter: true), [.armEscape])
  case (.speaking(_, true), .ttsFinished):
    return (
      .followUp(deadline: now.advanced(by: .seconds(20))),
      [.earcon(.listen), .startRecognition(preRollMs: 0)]
    )
  case (.speaking, .ttsFinished), (_, .actingEnded): return idle
  case (.followUp(let d), .tick(let t)) where t >= d: return idle
  case (.followUp(let d), .vadStart) where now < d: return capture(.followUp)
  case (_, .actingStarted): return (.acting(turn: c.turn), [.armEscape])
  case (_, .error): return (.listening, [.stopSpeechNow, .earcon(.error)] + idle.1)
  default: break
  }
  return (s, [])
}
