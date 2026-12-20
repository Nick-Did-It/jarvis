import Foundation

/// A reminder or event waiting for approval. It never reaches a model.
public struct AgendaEntry: Equatable, Sendable {
  public enum Kind: Sendable { case reminder, event }
  public let kind: Kind, title: String, start: Date?, allDay: Bool, minutes: Int
  public init(kind: Kind, title: String, start: Date?, allDay: Bool = false, minutes: Int = 60) {
    self.kind = kind
    self.title = String(TextCleaner.oneLine(title).prefix(200))
    self.start = start
    self.allDay = allDay
    self.minutes = min(1440, max(1, minutes))
  }
}
public struct AgendaItem: Equatable, Sendable {
  public let title: String, start: Date, allDay: Bool
  public init(title: String, start: Date, allDay: Bool) {
    self.title = title
    self.start = start
    self.allDay = allDay
  }
}
public enum AgendaRequest: Equatable, Sendable {
  public enum Day: Sendable { case today, tomorrow }
  public enum Gap: Sendable { case title, time, past }
  case add(AgendaEntry)
  case events(Day)
  case nextEvent, reminders
  case unclear(Gap)
}

/// Understands reminder and calendar requests on this Mac, so neither the request nor the
/// calendar has to reach a model.
public enum Agenda {
  public static func parse(_ text: String, now: Date = Date()) -> AgendaRequest? {
    // Every request passes through here, so leave before the slower matching when none can fit.
    let lower = text.lowercased()
    guard ["remind", "calendar", "schedule", "meeting", "event", "appointment", "anything"]
      .contains(where: lower.contains) else { return nil }
    let raw = TextCleaner.withoutCourtesy(TextCleaner.oneLine(WakeMatcher.stripPrefix(text)))
      .trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
    if let question = questions[TextCleaner.normalize(raw)] { return question }
    // "Remind me what we were doing" is a question for the brain, not a reminder.
    if let found = groups(
      #"^(?:remind me(?!\s+(?:what|how|why|who|where|when|which|whether|if|again)\b)|(?:set|add|create|make)(?: me)? a reminder)\b(.*)$"#,
      raw)
    {
      return entry(.reminder, found[0], now)
    }
    if let found = groups(
      #"^(?:add|put|schedule|create|book) (.+?) (?:on|to|in|into) (?:my|the) calendar\b(.*)$"#, raw)
    {
      return entry(.event, found[0] + found[1], now)
    }
    // Without a date this could be any other request, such as "create a meeting agenda".
    if let found = groups(
      #"^(?:add|create|make|schedule|set up) (?:an? )?((?:calendar event\b|(?:event|appointment|meeting)(?=$|\s+(?:"#
        + links + #")\b)).*)$"#,
      raw), let request = entry(.event, found[0], now), request != .unclear(.time)
    {
      return request
    }
    return nil
  }
  private static let questions: [String: AgendaRequest] = {
    var all: [String: AgendaRequest] = [
      "whats my next meeting": .nextEvent, "whats my next event": .nextEvent,
      "when is my next meeting": .nextEvent, "whens my next meeting": .nextEvent,
      "whats next on my calendar": .nextEvent, "what are my reminders": .reminders,
      "read my reminders": .reminders, "what reminders do i have": .reminders,
      "any reminders": .reminders, "any reminders today": .reminders,
      "whats on my calendar": .events(.today), "whats on my schedule": .events(.today),
    ]
    for (word, day): (String, AgendaRequest.Day) in [("today", .today), ("tomorrow", .tomorrow)] {
      for phrase in [
        "whats on my calendar", "whats on my schedule", "do i have anything", "do i have any meetings",
        "any meetings", "what meetings do i have", "what do i have on my calendar",
      ] { all[phrase + " " + word] = .events(day) }
    }
    return all
  }()

  // What may follow "meeting" for it to be the event itself, unlike "meeting agenda".
  private static let links =
    #"with|for|about|called|named|at|on|in|from|today|tomorrow|tonight|this|next|(?:mon|tues|wednes|thurs|fri|satur|sun)day|january|february|march|april|may|june|july|august|september|october|november|december"#

  private static func groups(_ pattern: String, _ text: String) -> [String]? {
    guard let match = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
      .firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    return (1..<match.numberOfRanges).map {
      Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? ""
    }
  }

  private static func entry(_ kind: AgendaEntry.Kind, _ text: String, _ now: Date) -> AgendaRequest? {
    var body = text.trimmingCharacters(in: .whitespaces)
    var minutes: Int?
    if kind == .event, let range = find(#"\bfor "# + SpokenDuration.pattern + #"\b"#, body) {
      minutes = SpokenDuration.seconds(String(body[range].dropFirst(4))).map { Int($0 / 60) }
      body.removeSubrange(range)
      body = body.trimmingCharacters(in: .whitespaces)
    }
    var start: Date?, allDay = false
    digitTime(&body)
    if let range = find(#"\bin "# + SpokenDuration.pattern + #"\b"#, body),
      let seconds = SpokenDuration.seconds(String(body[range].dropFirst(3)))
    {
      start = now.addingTimeInterval(seconds)
      body.removeSubrange(range)
    } else if !settleMeridiem(&body) || isUnclearTime(body) {
      return .unclear(.time)
    } else if let found = date(in: body) {
      let phrase = body[found.range].lowercased()
      allDay = find(clock, phrase) == nil
      var date = allDay ? Calendar.current.startOfDay(for: found.date) : found.date
      if date < (allDay ? Calendar.current.startOfDay(for: now) : now) {
        // A bare clock time that has passed means tomorrow. A named day that has passed is a mistake.
        guard !allDay, find(dayWord, phrase) == nil,
          let next = Calendar.current.date(byAdding: .day, value: 1, to: date), next > now
        else { return .unclear(.past) }
        date = next
      }
      start = date
      if found.minutes > 0 { minutes = minutes ?? found.minutes }
      if !found.inside { body.removeSubrange(found.range) }
    }
    if kind == .event {
      guard start != nil else { return .unclear(.time) }
      body = body.replacingOccurrences(
        of: #"^\s*(?:calendar\s+)?event\b(?:\s+(?:called|named|for|to)\b)?"#, with: "",
        options: [.regularExpression, .caseInsensitive])
    }
    for edge in [#"^[\s,]*(?:(?:on|at|by)\s+)?(?:to|that|about|for)\b"#, #"(?:[\s,]+(?:on|at|by|for))*[\s,]*$"#] {
      body = body.replacingOccurrences(
        of: edge, with: "", options: [.regularExpression, .caseInsensitive])
    }
    let result = AgendaEntry(
      kind: kind, title: body, start: start, allDay: allDay, minutes: minutes ?? 60)
    return result.title.isEmpty ? .unclear(.title) : .add(result)
  }

  private static let hourNames = [
    "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
  ]
  private static let halfDayHour = "(?:0?[1-9]|1[0-2]|" + hourNames.joined(separator: "|") + ")"
  private static let noMeridiem = #"(?!\s*(?:a\.?m|p\.?m)\b)"#

  private static func number(_ word: String) -> Int {
    Int(word) ?? (hourNames.firstIndex(of: word.lowercased()) ?? 0) + 1
  }

  /// "At seven thirty" becomes "at 7:30", which the rules below can read.
  private static func digitTime(_ text: inout String) {
    let spoken = #"(?<=\bat |\bby |\baround )("# + hourNames.joined(separator: "|")
      + #") (ten|fifteen|(?:twenty|thirty|forty|fifty)(?:[ -]five)?)\b"#
    guard let range = find(spoken, text), let found = groups(spoken, text),
      let seconds = SpokenDuration.seconds(found[1] + " minutes") else { return }
    text.replaceSubrange(range, with: "\(number(found[0])):\(Int(seconds) / 60)")
  }

  /// Apple's detector skips "in the evening" and "at night", so "5:30 in the evening" became
  /// 5:30 a.m. It also skips hours written as words, so "tonight at eight" became 7 p.m. This
  /// writes the hour out as "8 pm". False when the hour does not fit the words, like "12 at
  /// night" or "1 tonight".
  private static func settleMeridiem(_ text: inout String) -> Bool {
    func exact(_ hour: String, _ minutes: String, _ part: String) -> String {
      "\(number(hour))\(minutes) " + (part.lowercased() == "morning" ? "am" : "pm")
    }
    func fits(_ word: String, _ part: String) -> Bool {
      let hour = number(word)
      return switch part.lowercased() {
      case "morning": hour < 12
      case "afternoon": hour == 12 || hour <= 6
      case "evening": (5...11).contains(hour)
      default: (6...11).contains(hour)
      }
    }
    let part = "(morning|afternoon|evening|tonight|night)"
    let after = #"\b"# + part + #" (?:at|by|around) ("# + halfDayHour
      + #")\b(:\d\d)?+(?:\s*o'?clock)?+"# + noMeridiem
    if let range = find(after, text), let found = groups(after, text) {
      guard fits(found[1], found[0]) else { return false }
      text.replaceSubrange(range, with: found[0] + " at " + exact(found[1], found[2], found[0]))
      return true
    }
    let spoken = #"(?:(?<=\bat )|(?<=\bby )|(?<=\baround )|\b(?=\w+(?::\d\d|\s*o'?clock)))("# + halfDayHour
      + #")(:\d\d)?(?:\s*o'?clock)?\s+(in the |at )?((?:this|tomorrow|(?:(?:on|this|next) )?\w+day) )?"# + part + #"\b"#
    guard let range = find(spoken, text), let found = groups(spoken, text) else { return true }
    guard fits(found[0], found[4]) else { return false }
    let day = found[2].isEmpty ? " " + found[3] + found[4] : ""
    text.replaceSubrange(range, with: exact(found[0], found[1], found[4]) + day)
    return true
  }

  /// "At 5" could be morning or evening, and Apple's detector would pick one.
  private static func isUnclearTime(_ text: String) -> Bool {
    // The detector misses these or reads only the last number. "Half five" also varies by country.
    if [
      #"\b(?:half|quarter) (?:past|after|to|till|before) (?:noon|midnight|"# + halfDayHour + #")\b"#,
      // Only the second hour would get the words that follow.
      #"\bfrom "# + halfDayHour + #"(?::\d\d)?\s*(?:to|until|till|-)\s*"# + halfDayHour
        + #"(?::\d\d)? (?:in the|at) (?:morning|afternoon|evening|night)\b"#,
      #"\b(?:at|by|around) (?:half|(?:five|ten|fifteen|twenty(?:[ -]five)?|\d{1,2})(?: minutes?)? (?:past|after|to|till|before)) "#
        + halfDayHour + #"\b"#,
      #"\bin (?:an? |three )?quarters? of an hour\b"#,
    ].contains(where: { find($0, text) != nil }) { return true }
    if find(#"\b(?:noon|midday|midnight|morning|afternoon|evening|night|tonight)\b"#, text) != nil {
      return false
    }
    let hour = halfDayHour, suffix = noMeridiem
    return [
      // Something after the number has to show that it was a time, unlike "at 5 Main Street".
      #"\b(?:at|by|around) "# + hour + #"(?::\d\d)?(?:\s*o'?clock)?"# + suffix
        + #"(?=$|,| (?:to|and|"# + links + #")\b)"#,
      #"\bfrom "# + hour + #"(?::\d\d)?\s*(?:to|until|till|-)\s*"# + hour + #"(?::\d\d)?\b"# + suffix,
      #"\b(?:"# + links + #") (?:0?[1-9]|1[0-2]):\d\d\b"# + suffix,
    ].contains { find($0, text) != nil }
  }
  private static let hour =
    #"(?:\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)"#
  private static let clock = hour + #"(?::\d\d)?\s*(?:a\.?m|p\.?m|o'?clock)|\d:\d\d|\bat "# + hour
    + #"|\b(?:noon|midday|midnight|morning|afternoon|evening|night|tonight)\b"#
  private static let dayWord =
    #"\b(?:today|tonight|yesterday|this|last|next|mon|tues|wednes|thurs|fri|satur|sun|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)|\d/\d|\d(?:st|nd|rd|th)\b"#

  private static func find(_ pattern: String, _ text: String) -> Range<String.Index>? {
    text.range(of: pattern, options: [.regularExpression, .caseInsensitive])
  }

  /// Apple's offline detector. A date at either end sets the time. One inside the sentence may
  /// belong to the words around it, so the caller keeps those words.
  private static func date(in text: String)
    -> (date: Date, range: Range<String.Index>, minutes: Int, inside: Bool)?
  {
    guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
    else { return nil }
    let found = detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
      match -> (Date, Range<String.Index>, Int)? in
      guard let date = match.date, var range = Range(match.range, in: text) else { return nil }
      // The detector reads "lunch tomorrow" as one date. The meal is the title.
      if let meal = text.range(
        of: #"^(?:breakfast|brunch|lunch|dinner|supper)\s+"#,
        options: [.regularExpression, .caseInsensitive], range: range)
      { range = meal.upperBound..<range.upperBound }
      return (date, range, Int(match.duration / 60))
    }
    func edge(_ part: Substring) -> Bool {
      ["", "on", "at", "by", "for"].contains(
        part.trimmingCharacters(in: CharacterSet(charactersIn: " ,")).lowercased())
    }
    if let last = found.last, edge(text[last.1.upperBound...]) { return (last.0, last.1, last.2, false) }
    if let first = found.first, edge(text[..<first.1.lowerBound]) {
      // Take the words before it too, such as "on" or "at".
      return (first.0, text.startIndex..<first.1.upperBound, first.2, false)
    }
    return found.count == 1 ? (found[0].0, found[0].1, found[0].2, true) : nil
  }
}

extension Agenda {
  private static let english = Locale(identifier: "en_US")
  private static func time(_ date: Date) -> String {
    date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: english))
  }
  private static func day(_ date: Date, _ now: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDate(date, inSameDayAs: now) { return "today" }
    if let next = calendar.date(byAdding: .day, value: 1, to: now),
      calendar.isDate(date, inSameDayAs: next) { return "tomorrow" }
    let style = Date.FormatStyle(locale: english).weekday(.wide).month(.wide).day()
    return date.formatted(
      calendar.isDate(date, equalTo: now, toGranularity: .year) ? style : style.year())
  }

  /// Names the resolved day and time, so a misheard date is caught before anything is saved.
  public static func describe(
    _ entry: AgendaEntry, now: Date = Date(), format: (String) -> String = { $0 }
  ) -> String {
    let title = ": '\(format(entry.title))'."
    guard let start = entry.start else { return "Add a reminder with no time" + title }
    let day = day(start, now)
    switch entry.kind {
    case .reminder:
      return "Add a reminder for " + day + (entry.allDay ? "" : " at " + time(start)) + title
    case .event:
      return "Add to your calendar, " + (entry.allDay ? "all day " + day
        : day + " at " + time(start) + " for \(entry.minutes) minute\(entry.minutes == 1 ? "" : "s")") + title
    }
  }
  public static func help(_ gap: AgendaRequest.Gap) -> String {
    switch gap {
    case .title: "I need something to write down. Say remind me to, then the task."
    case .time: "I need a clearer time, like 5 p.m. or tomorrow at noon."
    case .past: "That time has already passed."
    }
  }

  private static func sorted(_ items: [AgendaItem]) -> [AgendaItem] {
    items.sorted { $0.allDay != $1.allDay ? $0.allDay : $0.start < $1.start }
  }
  // People can send invitations, so a title gets the same cleanup as any outside text.
  private static func list(_ items: [AgendaItem], _ line: (AgendaItem) -> String) -> String {
    items.prefix(5).map(line).joined(separator: " ")
      + (items.count > 5 ? " And \(items.count - 5) more." : "")
  }
  private static func title(_ item: AgendaItem) -> String {
    TextCleaner.spokenTitle(item.title, empty: "Untitled")
  }
  public static func summary(_ items: [AgendaItem], day: AgendaRequest.Day) -> String {
    let when = day == .today ? "today" : "tomorrow"
    if items.isEmpty { return "Nothing on your calendar \(when)." }
    return "\(items.count) event\(items.count == 1 ? "" : "s") \(when). "
      + list(sorted(items)) { title($0) + ($0.allDay ? ", all day." : " at \(time($0.start)).") }
  }
  public static func next(_ items: [AgendaItem], now: Date) -> String {
    guard let item = items.filter({ !$0.allDay && $0.start > now }).min(by: { $0.start < $1.start })
    else { return "Nothing else on your calendar in the next week." }
    return "Next is \(title(item)), \(day(item.start, now)) at \(time(item.start))."
  }
  public static func reminders(_ items: [AgendaItem], undated: Int = 0, now: Date) -> String {
    let rest = undated == 0 ? ""
      : undated == 1 ? " One has no date." : " \(undated) have no date."
    if items.isEmpty { return "No reminders are due." + rest }
    let today = Calendar.current.startOfDay(for: now)
    let late = items.filter { $0.start < ($0.allDay ? today : now) }.sorted { $0.start > $1.start }
    let ahead = sorted(items.filter { $0.start >= ($0.allDay ? today : now) })
    return "\(items.count) reminder\(items.count == 1 ? " is" : "s are") due. "
      + list(ahead + late) { item in
        title(item) + (late.contains(item) ? ", overdue."
          : item.allDay ? ", today." : " at \(time(item.start)).")
      } + rest
  }
}
