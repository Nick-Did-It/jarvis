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

  fileprivate static let commandQuietMs = 1000

  public static func isTimeQuestion(_ text: String) -> Bool {
    let normalized = WakeMatcher().match(text)?.remainder ?? TextCleaner.normalize(text)
    return [
      "what time is it", "whats the time", "what time is it right now", "tell me the time",
    ].contains(normalized)
  }

  // Shorten only measured silence. A stalled recognizer can still be hearing speech.
  public static func captureHangMs(_ partial: String, state: AudioState) -> Int {
    guard case .capturing(let trigger, _) = state, trigger != .pushToTalk(hold: true),
      !partial.isEmpty, partial.utf8.count <= 100
    else { return captureQuietMs }
    if isTimeQuestion(partial) { return commandQuietMs }
    switch parseTier0(partial) {
    case .command(.t3Status), .command(.repeatLast), .command(.usageSummary),
      .command(.mute), .command(.goQuiet):
      return commandQuietMs
    // "Stop" and "scroll down" can still become different commands.
    default: return captureQuietMs
    }
  }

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
      // Ignore the listening and confirmation hang times during dictation.
      let dictating = capturing && hang != RecognitionPolicy.commandQuietMs
      if frames * 20 >= (dictating ? RecognitionPolicy.captureQuietMs : hang) {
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
public struct WakeBudget {
  private var attempts = [Instant](), pause: Instant?
  public init() {}
  public static func quietUntil(after soundStart: Instant, end: Instant) -> Instant? {
    soundStart.duration(to: end) >= .seconds(4) ? end.advanced(by: .milliseconds(250)) : nil
  }

  public enum Window: Equatable { case keep, restart, cancel }
  public mutating func window(start: Instant, now: Instant, vadActive: Bool) -> Window {
    guard start.duration(to: now) >= .milliseconds(3500) else { return .keep }
    return vadActive && admit(now) ? .restart : .cancel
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
