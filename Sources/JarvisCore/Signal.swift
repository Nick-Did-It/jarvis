import Foundation

public struct RingBuffer<T> {
  private var storage: [T], cursor = 0
  public private(set) var count = 0
  public var capacity: Int { storage.count }
  public init(capacity: Int, repeating: T) {
    precondition(capacity > 0)
    storage = Array(repeating: repeating, count: capacity)
  }
  public mutating func append(_ value: T) {
    storage[cursor] = value
    cursor = (cursor + 1) % capacity
    count = min(capacity, count + 1)
  }
  public mutating func append(contentsOf src: UnsafeBufferPointer<T>) {
    guard !src.isEmpty else { return }
    let n = src.count
    let cap = storage.count
    let cur = cursor
    if n >= cap {
      let start = n - cap
      storage.withUnsafeMutableBufferPointer { dst in
        for i in 0..<cap { dst[i] = src[start + i] }
      }
      cursor = 0
      count = cap
      return
    }
    let first = min(n, cap - cur)
    let second = n - first
    storage.withUnsafeMutableBufferPointer { dst in
      for i in 0..<first { dst[cur + i] = src[i] }
      for i in 0..<second { dst[i] = src[first + i] }
    }
    cursor = (cur + n) % cap
    count = min(cap, count + n)
  }
  public func last(_ n: Int) -> [T] {
    let size = min(max(n, 0), count)
    return (0..<size).map { storage[(cursor + capacity - size + $0) % capacity] }
  }
}
public struct EchoGate {
  private var muted = false, resumeAt: Instant?
  public init() {}
  public var playing: Bool { muted }
  public mutating func reset() { self = EchoGate() }
  public mutating func begin() { muted = true }
  public mutating func end(at time: Instant) {
    guard muted else { return }
    muted = false
    resumeAt = time.advanced(by: .milliseconds(250))
  }
  public mutating func open() {
    muted = false
    resumeAt = nil
  }
  public func accepts(_ time: Instant) -> Bool {
    !muted && (resumeAt.map { time >= $0 } ?? true)
  }
}

public enum RecognitionPolicy {
  public static let confirmationDelayMs = 180
  public static let confirmationQuiet: Duration = .milliseconds(700)

  public static func canStartConfirmation(
    turn: UInt32, readback: Instant, config: AudioConfig, state: AudioState, started: Instant?
  ) -> Bool {
    guard case .confirming = state else { return false }
    return config.turn == turn && config.readbackEnd == readback && started == nil
  }

  public static func renewConfirmation(
    start: Instant, now: Instant, partial: String, vadActive: Bool
  ) -> Bool {
    vadActive && partial.isEmpty && start.duration(to: now) >= .milliseconds(3500)
  }

  public static let captureLimit: Duration = .seconds(30)
  static let captureQuietMs = 2200

  public static func partialTimeout(bareWake: Bool = false) -> Duration {
    .milliseconds(bareWake ? 1800 : captureQuietMs)
  }

  public static func contextualStrings(_ projects: [Project]) -> [String] {
    var hints = [
      "Jarvis", "Hey Jarvis", "Jarvis wake up", "Wake up Jarvis", "T3", "T3 Code",
      "Claude Code", "Antigravity", "Cursor", "Hermes", "Ableton", "Ableton Live",
      "Logic Pro", "GarageBand", "Pro Tools", "FL Studio", "Blender", "Neon", "Codex",
      "Astra", "Claude", "Opus", "Sonnet", "Hydrogen", "handoff", "confirm", "cancel",
    ]
    var seen = Set(hints.map { $0.lowercased() })
    for project in projects {
      for raw in [project.name] + project.aliases {
        let hint = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hint.isEmpty, seen.insert(hint.lowercased()).inserted { hints.append(hint) }
        if hints.count == 60 { return hints }
      }
    }
    return hints
  }
}

public struct EnergyVAD {
  // Cap the adaptive noise floor so continuous acoustic music/guitar never pushes wake above speech.
  private static let maxFloor: Float = 0.012
  public private(set) var floor: Float = 0.0015, speaking = false
  private var frames = 0, speakingFrames = 0
  public init() {}
  public mutating func feed(
    _ samples: UnsafeBufferPointer<Float>, hang: Int, capturing: Bool = false
  ) -> AudioEvent? {
    guard !samples.isEmpty else { return nil }
    let rms = sqrt(samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count))
    if speaking {
      speakingFrames += 1
      frames = rms < floor * 2 ? frames + 1 : 0
      if frames * 20 >= (capturing ? RecognitionPolicy.captureQuietMs : hang) {
        frames = 0
        speakingFrames = 0
        speaking = false
        return .vadEnd
      }
      // Recover if steady room hum or preamp noise keeps RMS above floor indefinitely.
      if !capturing && speakingFrames >= 400 {
        floor = min(Self.maxFloor, max(0.00015, 0.9 * floor + 0.1 * rms))
        frames = 0
        speakingFrames = 0
        speaking = false
        return .vadEnd
      }
    } else if rms > floor * 2.6 {
      frames += 1
      if frames == 3 {
        frames = 0
        speakingFrames = 0
        speaking = true
        return .vadStart
      }
    } else {
      frames = 0
      floor = min(Self.maxFloor, max(0.00015, 0.95 * floor + 0.05 * rms))
    }
    return nil
  }
}
public struct WakeBudget: Sendable {
  private var attempts = [Instant](), pause: Instant?
  private var trackedStart: Instant?, lastPartial = "", lastPartialAt: Instant?
  public init() {}
  public static func quietUntil(after soundStart: Instant, end: Instant) -> Instant? {
    soundStart.duration(to: end) >= .seconds(4) ? end.advanced(by: .milliseconds(250)) : nil
  }

  public enum Window: Equatable, Sendable {
    case keep
    case restart(preRollMs: Int)
    case cancel
  }

  public static func isWakePrefix(_ text: String) -> Bool {
    let words = TextCleaner.normalize(text).split(separator: " ")
    switch words {
    case ["hey"], ["hi"], ["ok"], ["okay"], ["yo"], ["alright"], ["wake"], ["wake", "up"]:
      return true
    default:
      return false
    }
  }

  public mutating func window(
    start: Instant, now: Instant, vadActive: Bool, partial: String = ""
  ) -> Window {
    if trackedStart != start {
      trackedStart = start
      lastPartial = ""
      lastPartialAt = nil
    }
    let normalized = TextCleaner.normalize(partial)
    if normalized != lastPartial {
      lastPartial = normalized
      lastPartialAt = normalized.isEmpty ? nil : now
    }
    let elapsed = start.duration(to: now)
    let rollPreRollMs: Int?
    if normalized.isEmpty {
      rollPreRollMs = elapsed >= .milliseconds(8000) ? 900 : nil
    } else if Self.isWakePrefix(normalized) {
      let quiet = lastPartialAt.map { $0.duration(to: now) >= .milliseconds(1500) } ?? true
      rollPreRollMs =
        (elapsed >= .milliseconds(3500) && (quiet || elapsed >= .milliseconds(10000))) ? 400 : nil
    } else {
      let quiet = lastPartialAt.map { $0.duration(to: now) >= .milliseconds(500) } ?? false
      let due = elapsed >= .milliseconds(3500) || (elapsed >= .milliseconds(2000) && quiet)
      rollPreRollMs = due ? 400 : nil
    }
    guard let preRollMs = rollPreRollMs else { return .keep }
    return vadActive && admit(now) ? .restart(preRollMs: preRollMs) : .cancel
  }

  public enum FinalCaptureAction: Equatable, Sendable {
    case route(String)
    case bareWake
    case ignore
  }

  public static func finalAction(for text: String, requiresWake: Bool) -> FinalCaptureAction {
    let matcher = WakeMatcher()
    if let wake = matcher.match(text) {
      return wake.remainder == nil ? .bareWake : .route(WakeMatcher.stripPrefix(text))
    }
    guard requiresWake else { return .route(text) }
    // Allow one retro-inserted hesitation word from pre-roll only after a partial already matched.
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let fillerPattern = #"^(?:uh|um|ah|oh|well|so|and)[\s,.:;!?]+"#
    if let range = trimmed.range(of: fillerPattern, options: [.regularExpression, .caseInsensitive]) {
      let rest = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
      if let wake = matcher.match(rest) {
        return wake.remainder == nil ? .bareWake : .route(WakeMatcher.stripPrefix(rest))
      }
    }
    return .ignore
  }

  public mutating func admit(_ t: Instant) -> Bool {
    if let pause, t < pause { return false }
    attempts.removeAll { $0.duration(to: t) >= .seconds(60) }
    if attempts.count >= 40 {
      pause = t.advanced(by: .seconds(3))
      return false
    }
    attempts.append(t)
    return true
  }
}

/// One 20 ms mono frame per call, reset at the start of actual playback.
public struct BargeInDetector {
  public private(set) var bleedFloor: Float = 0
  private var warmup = 0, sustained = 0
  public init() {}
  public mutating func feed(_ samples: UnsafeBufferPointer<Float>) -> Bool {
    guard !samples.isEmpty else { return false }
    let rms = sqrt(samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(samples.count))
    if warmup < 8 {
      warmup += 1
      bleedFloor += (rms - bleedFloor) / Float(warmup)
    } else if rms > max(0.075, bleedFloor * 5) {
      sustained += 1
      return sustained == 18
    } else {
      sustained = 0
      bleedFloor += (rms - bleedFloor) * 0.01
    }
    return false
  }
}

public enum EngineAction: Equatable, Sendable {
  case none
  case stop
  case restart
}

public struct EngineRecovery: Sendable {
  public private(set) var sleeping = false
  public private(set) var waitingForDevice = false
  public private(set) var consecutiveFailures = 0
  private var pendingRestartAt: Instant?

  public init() {}

  public mutating func noteConfigChange(at now: Instant) {
    guard !sleeping else { return }
    waitingForDevice = false
    pendingRestartAt = now.advanced(by: .milliseconds(400))
  }

  public mutating func noteDevicesChanged(at now: Instant, engineRunning: Bool) {
    guard !sleeping, waitingForDevice || !engineRunning else { return }
    waitingForDevice = false
    consecutiveFailures = 0
    pendingRestartAt = now.advanced(by: .milliseconds(400))
  }

  public mutating func noteWillSleep() {
    sleeping = true
    pendingRestartAt = nil
  }

  public mutating func noteDidWake(at now: Instant) {
    sleeping = false
    waitingForDevice = false
    consecutiveFailures = 0
    pendingRestartAt = now.advanced(by: .seconds(1))
  }

  public mutating func noteStartSucceeded() {
    waitingForDevice = false
    consecutiveFailures = 0
    pendingRestartAt = nil
  }

  /// Returns true on the first failure in a streak so diagnostics log once instead of spamming.
  @discardableResult
  public mutating func noteStartFailed(missingSelectedMic: Bool, at now: Instant) -> Bool {
    let first = consecutiveFailures == 0 && !waitingForDevice
    if missingSelectedMic {
      waitingForDevice = true
      pendingRestartAt = nil
      return first
    }
    consecutiveFailures = min(consecutiveFailures + 1, 6)
    let delaySeconds = min(30, 1 << (consecutiveFailures - 1))
    pendingRestartAt = now.advanced(by: .seconds(delaySeconds))
    return first
  }

  public mutating func reset() {
    waitingForDevice = false
    consecutiveFailures = 0
    pendingRestartAt = nil
  }

  public mutating func poll(
    state: AudioState, engineRunning: Bool, studioBlocked: Bool, now: Instant
  ) -> EngineAction {
    if sleeping {
      pendingRestartAt = nil
      return engineRunning ? .stop : .none
    }
    if state.isMuted || studioBlocked {
      pendingRestartAt = nil
      return .none
    }
    if let deadline = pendingRestartAt {
      guard now >= deadline else { return .none }
      pendingRestartAt = nil
      return .restart
    }
    if !engineRunning && !waitingForDevice {
      let delay: Duration =
        consecutiveFailures == 0
        ? .milliseconds(400)
        : .seconds(min(30, 1 << min(consecutiveFailures - 1, 5)))
      pendingRestartAt = now.advanced(by: delay)
    }
    return .none
  }

  public static func statusMessage(
    selectedMicUID: String, previousMic: String, activeMic: String,
    started: Bool, missingSelectedMic: Bool
  ) -> String {
    if !started {
      return missingSelectedMic
        ? "Selected microphone disconnected. Reconnect it or choose another in Settings."
        : "Microphone unavailable."
    }
    if selectedMicUID.isEmpty, !previousMic.isEmpty, !activeMic.isEmpty, previousMic != activeMic {
      return "Microphone changed to \(activeMic)."
    }
    return "Ready. Say \"Jarvis\" or use push-to-talk."
  }
}
