import EventKit
import JarvisCore

/// Calendar and Reminders on this Mac. It opens the store for each call, so a permission change
/// applies at once, and it can only add. It never edits, deletes or invites anyone.
public enum AgendaStore {
  public static func events(from start: Date, to end: Date) throws -> [AgendaItem] {
    guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
      throw ErrorCode.permission
    }
    let store = EKEventStore()
    return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
      .filter { event in
        event.startDate < end && event.status != .canceled
          && event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } != true
      }
      .map { .init(title: $0.title ?? "", start: $0.startDate, allDay: $0.isAllDay) }
  }

  public static func reminders(dueBefore end: Date) async throws -> (due: [AgendaItem], undated: Int) {
    guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
      throw ErrorCode.permission
    }
    let store = EKEventStore()
    let open = store.predicateForIncompleteReminders(
      withDueDateStarting: nil, ending: nil, calendars: nil)
    return try await withCheckedThrowingContinuation { continuation in
      store.fetchReminders(matching: open) { found in
        _ = store  // The store must outlive the request.
        guard let found else {
          continuation.resume(throwing: ErrorCode.unavailable)
          return
        }
        let dated = found.compactMap { reminder -> AgendaItem? in
          guard let parts = reminder.dueDateComponents,
            let date = Calendar.current.date(from: parts) else { return nil }
          return .init(title: reminder.title ?? "", start: date, allDay: parts.hour == nil)
        }
        continuation.resume(returning: (dated.filter { $0.start < end }, found.count - dated.count))
      }
    }
  }

  public static func add(_ entry: AgendaEntry) throws {
    let store = EKEventStore()
    switch entry.kind {
    case .reminder:
      guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
        throw ErrorCode.permission
      }
      guard let list = store.defaultCalendarForNewReminders() else { throw ErrorCode.unavailable }
      let item = EKReminder(eventStore: store)
      item.title = entry.title
      item.calendar = list
      if let start = entry.start {
        item.dueDateComponents = Calendar.current.dateComponents(
          entry.allDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute], from: start)
        if !entry.allDay { item.addAlarm(EKAlarm(absoluteDate: start)) }
      }
      try store.save(item, commit: true)
    case .event:
      guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
        throw ErrorCode.permission
      }
      guard let start = entry.start, let calendar = store.defaultCalendarForNewEvents else {
        throw ErrorCode.unavailable
      }
      let item = EKEvent(eventStore: store)
      item.title = entry.title
      item.calendar = calendar
      item.startDate = start
      item.isAllDay = entry.allDay
      item.endDate = entry.allDay ? start : start.addingTimeInterval(Double(entry.minutes) * 60)
      try store.save(item, span: .thisEvent, commit: true)
    }
  }
}
