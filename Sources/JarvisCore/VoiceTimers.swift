import Foundation

public enum TimerRequest: Equatable, Sendable {
  case start(String, Double), list(String), cancel(String), cancelAll

  static func parse(_ s: String) -> Self? {
    switch s {
    case "how long is left", "how much time is left", "what timers do i have": return .list("")
    case "cancel all timers": return .cancelAll
    default: break
    }
    guard s.contains("timer") else { return nil }
    if s.hasPrefix("set a ") || s.hasPrefix("timer for ") {
      let body = s.hasPrefix("set a ") ? String(s.dropFirst(6)) : s
      if let range = body.range(of: "timer for "), range.lowerBound == body.startIndex
        || body[body.index(before: range.lowerBound)] == " "
      {
        let name = body[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        return .start(name, SpokenDuration.seconds(String(body[range.upperBound...])) ?? 0)
      }
      if body.hasSuffix(" timer") {
        return .start("", SpokenDuration.seconds(String(body.dropLast(6))) ?? 0)
      }
    }
    for prefix in ["cancel ", "how long is left on ", "how much time is left on "] where s.hasPrefix(prefix) {
      var label = String(s.dropFirst(prefix.count))
      if label.hasPrefix("the ") { label.removeFirst(4) }
      let name: String
      if label.hasPrefix("timer "), let number = Int(label.dropFirst(6)) {
        name = String(number)
      } else if label == "timer" || label.hasSuffix(" timer") {
        name = String(label.dropLast(6))
      } else { return nil }
      return prefix == "cancel " ? .cancel(name) : .list(name)
    }
    return nil
  }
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
    case .start(var name, let seconds):
      guard running.count < 8 else { return "I can run up to 8 timers at once." }
      guard (1...86400).contains(seconds) else { return "Choose between 1 second and 24 hours." }
      guard name.count <= 40 else { return "Please use a shorter timer name." }
      if name.isEmpty {
        name = (1...8).map(String.init).first { id in !running.contains { $0.name == id } } ?? ""
      }
      guard !running.contains(where: { $0.name == name }) else { return "That timer is already running." }
      running.append((name, now + .seconds(seconds)))
      return "\(Self.label(name)) set for \(Self.time(Int(seconds.rounded(.up)))). Quitting Jarvis cancels timers."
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
