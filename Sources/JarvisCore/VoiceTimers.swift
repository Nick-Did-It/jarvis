import Foundation

public enum TimerRequest: Equatable, Sendable {
  case start(String, Double), list(String), cancel(String), cancelAll, missingDuration

  static func parse(_ s: String) -> Self? {
    switch s {
    case "how long is left", "how much time is left", "what timers do i have": return .list("")
    case "cancel all timers", "cancel my timers", "cancel all the timers": return .cancelAll
    default: break
    }
    guard s.contains("timer") else { return nil }
    var words = s.split(separator: " ")
    if words.last == "please" { words.removeLast() }
    guard let index = words.firstIndex(of: "timer") else { return nil }
    var before = words[..<index], after = words[(index + 1)...]
    func label(_ words: ArraySlice<Substring>) -> String {
      words.drop { ["the", "my", "a", "an", "another", "new"].contains($0) }.joined(separator: " ")
    }

    // "Stop working on the timer" and "start an agent to fix the timer" are for an agent.
    func isName(_ words: ArraySlice<Substring>) -> Bool {
      Set(label(words).split(separator: " ")).isDisjoint(with: ["the", "a", "an", "to", "on", "with", "about"])
    }

    for prefix in ["cancel", "stop", "check", "how long is left on", "how much time is left on"] {
      let verb = prefix.split(separator: " ")
      guard before.starts(with: verb) else { continue }
      guard isName(before.dropFirst(verb.count)) else { return nil }
      var name = label(before.dropFirst(verb.count))
      if !after.isEmpty {
        guard name.isEmpty else { return nil }
        if after.count == 1, let id = Int(after[after.startIndex]) { name = String(id) }
        else if after.first == "for" { name = label(after.dropFirst()) }
        else { return nil }
        guard !name.isEmpty else { return nil }
      }
      return prefix == "cancel" || prefix == "stop" ? .cancel(name) : .list(name)
    }

    let direct = before.first == "set" || before.first == "start" || before.isEmpty
    if direct || before.first == "make" || before.first == "create" {
      before = before.dropFirst()
      if before.first == "me" { before = before.dropFirst() }
    } else if before.starts(with: ["give", "me"]) {
      before = before.dropFirst(2)
    } else if !after.isEmpty { return nil }
    guard !before.contains("thread"), !before.contains("session"), !before.contains("task") else { return nil }

    // "To check the oven" is a purpose. "To 5" is a clock time.
    func isPurpose(_ words: ArraySlice<Substring>) -> Bool {
      words.first == "to" && words.count > 1
        && SpokenDuration.seconds("\(words[words.startIndex + 1]) minutes") == nil
    }
    var name = "", length = before
    if direct, seconds(before) != nil, after.first == "for" || isPurpose(after) {
      if after.first == "for" { name = label(after.dropFirst()) }  // "a 10 minute timer for the pasta"
    } else if after.first == "for" {
      guard isName(before) else { return nil }
      name = label(before)
      after = after.dropFirst()
      let split = after.indices.first {
        after[$0] == "for" || after[$0] == "called" || isPurpose(after[$0...])
      } ?? after.endIndex
      length = after[..<split]
      if split < after.endIndex, after[split] != "to" { name = label(after[(split + 1)...]) }
    } else if after.first == "called" {
      name = label(after.dropFirst())
    } else if !after.isEmpty { return nil }

    if let seconds = seconds(length) { return .start(name, seconds) }
    return direct && isName(before) ? .missingDuration : nil
  }

  /// "10 minutes", "another 10 minute" or "an hour". Nil unless it ends in a unit.
  private static func seconds(_ words: ArraySlice<Substring>) -> Double? {
    var words = words
    while words.count > 1, ["a", "an", "another", "new"].contains(words.first ?? ""),
      !units.contains(words.dropFirst().first ?? "") {
      words = words.dropFirst()
    }
    guard let unit = words.last, units.contains(unit) || unit == "half" else { return nil }
    if words.count == 2, words.first == "0" || words.first == "zero" { return 0 }
    return SpokenDuration.seconds(words.joined(separator: " "))
  }

  private static let units: Set<Substring> = [
    "second", "seconds", "sec", "secs", "minute", "minutes", "min", "mins", "hour", "hours", "hr", "hrs",
  ]
}

public struct VoiceTimers: Sendable {
  private var running = [(name: String, deadline: Instant)]()
  public init() {}

  public mutating func expire(into queue: inout NoticeQueue, at now: Instant) {
    running.removeAll { timer in
      guard timer.deadline <= now else { return false }
      queue.add(Self.label(timer.name) + " done.", at: now, deadline: timer.deadline)
      return true
    }
  }

  private static func label(_ name: String) -> String {
    Int(name) != nil ? "Timer " + name : name.prefix(1).uppercased() + name.dropFirst() + " timer"
  }

  public mutating func run(_ request: TimerRequest, at now: Instant) -> String {
    switch request {
    case .missingDuration: return "For how long? Say set a timer for 10 minutes."
    case .start(var name, let seconds):
      guard running.count < 8 else { return "I can run up to 8 timers at once." }
      guard (1...86400).contains(seconds) else { return "Choose between 1 second and 24 hours." }
      guard name.count <= 40 else { return "Please use a shorter timer name." }
      if name.isEmpty {
        name = (1...8).map(String.init).first { id in !running.contains { $0.name == id } } ?? ""
      }
      guard !running.contains(where: { $0.name == name }) else { return "That timer is already running." }
      running.append((name, now + .seconds(seconds)))
      return "\(Self.label(name)) set for \(Self.time(Int(seconds.rounded(.up))))."
    case .cancelAll:
      running.removeAll()
      return "Cancelled all timers."
    case .list(let name), .cancel(let name):
      let matches = running.filter { name.isEmpty || $0.name == name }
      guard let timer = matches.first else { return name.isEmpty ? "No timers running." : "No such timer." }
      if case .cancel = request {
        guard matches.count == 1 else {
          return "Which timer? " + matches.map { Self.label($0.name) }.joined(separator: ", ")
            + ". Say cancel " + Self.label(timer.name) + ", for example."
        }
        running.removeAll { $0.name == timer.name }
        return "Cancelled \(Self.label(timer.name))."
      }
      return matches.map {
        let d = now.duration(to: $0.deadline).components
        let left = max(0, Int(d.seconds) + (d.attoseconds > 0 ? 1 : 0))
        return "\(Self.label($0.name)) has \(Self.time(left)) left."
      }.joined(separator: " ")
    }
  }

  private static func time(_ seconds: Int) -> String {
    [(seconds / 3600, "hour"), (seconds / 60 % 60, "minute"), (seconds % 60, "second")]
      .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" + ($0.0 == 1 ? "" : "s") }
      .joined(separator: " ")
  }
}
