import Foundation
import JarvisControl
import JarvisCore

extension Orchestrator {
  /// Every line here uses the Mac voice and stays out of the conversation a cloud brain can see.
  func agenda(_ request: AgendaRequest) async throws {
    let need: Permission
    switch request {
    case .unclear(let gap):
      say(Agenda.help(gap), localOnly: true)
      return
    case .add(let entry): need = entry.kind == .reminder ? .reminders : .calendar
    case .reminders: need = .reminders
    case .events, .nextEvent: need = .calendar
    }
    guard broker.status(nil).contains(need) else {
      let name = need == .reminders ? "Reminders" : "Calendar"
      say("Allow \(name) first. Open Jarvis Settings and look under Permissions.", localOnly: true)
      return
    }
    let now = Date(), calendar = Calendar.current, today = calendar.startOfDay(for: now)
    func midnight(_ days: Int) -> Date {
      calendar.date(byAdding: .day, value: days, to: today) ?? today.addingTimeInterval(86400 * Double(days))
    }
    func events(_ from: Date, _ to: Date) async throws -> [AgendaItem] {
      try await Task.detached { try AgendaStore.events(from: from, to: to) }.value
    }
    let answer: String
    switch request {
    case .events(let day):
      let first = day == .today ? 0 : 1
      answer = Agenda.summary(try await events(midnight(first), midnight(first + 1)), day: day)
    case .nextEvent: answer = Agenda.next(try await events(now, midnight(7)), now: now)
    case .reminders:
      let found = try await AgendaStore.reminders(dueBefore: midnight(1))
      answer = Agenda.reminders(found.due, undated: found.undated, now: now)
    case .add(let entry):
      guard await confirmed(.agenda(entry), goal: "") else {
        if !Task.isCancelled { audio.play(.cancel) }
        return
      }
      guard !Task.isCancelled, !kill.isEngaged else { return }
      resumeTurn()
      try await Task.detached { try AgendaStore.add(entry) }.value
      answer = entry.kind == .reminder ? "Reminder added." : "Added to your calendar."
    case .unclear: return
    }
    try Task.checkCancellation()
    say(answer, localOnly: true)
  }
}
