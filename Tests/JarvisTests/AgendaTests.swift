import Foundation
import Testing

@testable import JarvisCore

struct AgendaParserTests {
  private let calendar = Calendar.current
  private let now = Date()
  private func parse(_ text: String) -> AgendaRequest? { Agenda.parse(text, now: now) }
  private func day(_ offset: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    let date = calendar.date(byAdding: .day, value: offset, to: now)!
    return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date)!
  }
  private func reminder(_ title: String, _ due: Date?, allDay: Bool = false) -> AgendaRequest {
    .add(.init(kind: .reminder, title: title, start: due, allDay: allDay))
  }

  @Test func remindersKeepTheWordsAndResolveTheTime() {
    for (text, expected): (String, AgendaRequest) in [
      ("Jarvis, remind me to call Sam tomorrow at 3 pm", reminder("call Sam", day(1, 15))),
      ("remind me tomorrow at 3:30 pm to call Sam", reminder("call Sam", day(1, 15, 30))),
      ("please remind me to water the kites", reminder("water the kites", nil)),
      ("remind me to buy two 2x4 boards", reminder("buy two 2x4 boards", nil)),
      ("set a reminder to pay rent tomorrow", reminder("pay rent", day(1), allDay: true)),
      ("remind me about the Kite show tomorrow at noon", reminder("the Kite show", day(1, 12))),
      ("remind me that Sam is here tomorrow morning", reminder("Sam is here", day(1, 9))),
    ] { #expect(parse(text) == expected, "\(text)") }
  }

  @Test func spokenDelaysCountFromNow() {
    for (text, seconds): (String, Double) in [
      ("remind me in 20 minutes to check the oven", 1200),
      ("remind me to check the oven in twenty minutes", 1200),
      ("remind me to check the oven in an hour", 3600),
      ("remind me in 2 hours to check the oven", 7200),
      ("remind me in half an hour to check the oven", 1800),
      ("remind me in an hour and a half to check the oven", 5400),
    ] {
      #expect(parse(text) == reminder("check the oven", now.addingTimeInterval(seconds)), "\(text)")
    }
  }

  // A date in the middle can belong to either part, so use it and keep the words.
  @Test func aDateInsideTheSentenceStaysInTheTitle() {
    #expect(parse("remind me to call Sam tomorrow about the invoice")
      == reminder("call Sam tomorrow about the invoice", day(1), allDay: true))
  }

  @Test func askingToBeRemindedOfSomethingIsAQuestion() {
    for text in ["remind me what we were doing", "remind me how to boil an egg",
      "remind me who wrote Hamlet", "remind me if it rains", "remind me again"] {
      #expect(parse(text) == nil, "\(text)")
      #expect(parseTier0(text) == .passThrough(text))
    }
  }

  @Test func unclearRequestsAskInsteadOfGuessing() {
    for text in ["remind me to call Sam at 5:30", "remind me to call Sam at 5 o'clock",
      "remind me to call Sam tomorrow at five", "remind me to call Sam Friday at 3",
      "remind me to call Sam tomorrow 5:30", "remind me to call Sam at 5 about the invoice",
      "add meeting to my calendar tomorrow from 2 to 3",
      "remind me at 5 to call Sam", "remind me to call Sam at 5",
      "remind me to call Sam at half five", "remind me to call Sam at half past five",
      "remind me tomorrow at half past five p.m. to call Sam", "remind me to call Sam by quarter to six",
      "remind me to call Sam at a quarter past 5 in the evening", "remind me to call Sam at 5 past 4",
      "remind me to call Sam at twenty-five to six tomorrow", "remind me to rest in a quarter of an hour",
      "add lunch with Sam to my calendar"] {
      #expect(parse(text) == .unclear(.time), "\(text)")
    }
    for text in ["remind me", "remind me tomorrow at 3 pm", "set a reminder"] {
      #expect(parse(text) == .unclear(.title), "\(text)")
    }
    let hour = calendar.component(.hour, from: now)
    if hour >= 2 {
      #expect(parse("remind me today at 12:01 am to call Sam") == .unclear(.past))
    }
  }

  // Apple's detector skips these words and would pick the morning.
  @Test func morningAndEveningWordsSetTheTime() {
    let evening = day(0, 17, 30) > now ? day(0, 17, 30) : day(1, 17, 30)
    #expect(parse("remind me to call Sam at 5:30 in the evening") == reminder("call Sam", evening))
    for (text, expected): (String, AgendaRequest) in [
      ("remind me to call Sam tomorrow at 5:30 in the evening", reminder("call Sam", day(1, 17, 30))),
      ("remind me tomorrow at seven in the evening to call Sam", reminder("call Sam", day(1, 19))),
      ("remind me to call Sam tomorrow at 2 in the afternoon", reminder("call Sam", day(1, 14))),
      ("remind me to call Sam tomorrow at 12:30 in the afternoon", reminder("call Sam", day(1, 12, 30))),
      ("remind me to call Sam tomorrow at 7 in the morning", reminder("call Sam", day(1, 7))),
      ("remind me to call Sam tomorrow at 8 o'clock at night", reminder("call Sam", day(1, 20))),
      ("remind me to call Sam tomorrow night at 8", reminder("call Sam", day(1, 20))),
      ("remind me to call Sam at 8 tomorrow night", reminder("call Sam", day(1, 20))),
      ("remind me to call Sam tomorrow at 3:15 a.m.", reminder("call Sam", day(1, 3, 15))),
      ("remind me to take 2 in the morning", reminder("take 2 in the morning", nil)),
    ] { #expect(parse(text) == expected, "\(text)") }
    for text in ["remind me to call Sam tomorrow at 12 at night", "remind me to call Sam at 1 tonight",
      "remind me to call Sam tonight at 2", "remind me to call Sam at 3:15 tomorrow night",
      "remind me to call Sam tomorrow at 11 in the afternoon",
      "remind me to call Sam tomorrow at 2 in the evening"] {
      #expect(parse(text) == .unclear(.time), "\(text)")
    }
  }

  // Every hour in every wording gives the hour someone meant, or a question.
  @Test func everyHourFitsItsPartOfTheDay() {
    let parts: [(String, String, (Int) -> Int?)] = [
      ("morning", "in the morning", { $0 == 12 ? nil : $0 }),
      ("afternoon", "in the afternoon", { $0 == 12 ? 12 : $0 <= 6 ? $0 + 12 : nil }),
      ("evening", "in the evening", { (5...11).contains($0) ? $0 + 12 : nil }),
      ("night", "at night", { (6...11).contains($0) ? $0 + 12 : nil }),
    ]
    // The recognizer writes "at eight", and sometimes "at seven thirty".
    let names = NumberFormatter()
    names.locale = Locale(identifier: "en_US")
    names.numberStyle = .spellOut
    for (part, after, meant) in parts {
      for hour in 1...12 {
        let word = names.string(from: NSNumber(value: hour))!
        for (time, minute) in [("\(hour)", 0), ("\(hour):30", 30), (word, 0), (word + " thirty", 30)] {
          let expected = meant(hour).map { reminder("call Sam", day(1, $0, minute)) } ?? .unclear(.time)
          for when in ["tomorrow \(part) at \(time)", "at \(time) tomorrow \(part)", "tomorrow at \(time) \(after)"] {
            for text in ["remind me to call Sam " + when, "remind me " + when + " to call Sam"] {
              #expect(parse(text) == expected, "\(text)")
            }
          }
        }
      }
    }
    for (text, expected): (String, AgendaRequest) in [
      ("remind me to call Sam by 8 tomorrow night", reminder("call Sam", day(1, 20))),
      ("remind me to call Sam by eight tomorrow night", reminder("call Sam", day(1, 20))),
      ("remind me to call Sam tomorrow night by nine", reminder("call Sam", day(1, 21))),
      ("remind me to call Sam tomorrow night at eight o'clock", reminder("call Sam", day(1, 20))),
      ("remind me to call Sam tomorrow at seven forty-five pm", reminder("call Sam", day(1, 19, 45))),
      ("remind me to call Sam tomorrow morning at eight a.m.", reminder("call Sam", day(1, 8))),
      ("remind me to meet Sam at one Main Street tomorrow",
        reminder("meet Sam at one Main Street", day(1), allDay: true)),
    ] { #expect(parse(text) == expected, "\(text)") }
    #expect(parse("remind me to call Sam tomorrow at seven thirty") == .unclear(.time))
    for (text, plain) in [
      ("at eight next Tuesday morning", "next Tuesday at 8 am"),
      ("at 8 next Tuesday morning", "next Tuesday at 8 am"),
      ("at nine this Friday night", "this Friday at 9 pm"),
      ("at nine on Friday night", "on Friday at 9 pm"),
    ] {
      let expected = parse("remind me to call Sam " + plain)
      #expect(parse("remind me to call Sam " + text) == expected, "\(text)")
      #expect(parse("remind me " + text + " to call Sam") == expected, "\(text)")
    }
    for text in ["remind me to call Sam Friday night at 5:30",
      "add lunch to my calendar tomorrow from 5 to 6 in the evening",
      "remind me to call Sam at fifteen past four", "remind me to call Sam at half past noon"] {
      #expect(parse(text) == .unclear(.time), "\(text)")
    }
    #expect(parse("do I have, anything today") == .events(.today))
  }

  @Test func clearTimesStillWork() {
    for (text, expected): (String, AgendaRequest) in [
      ("remind me to call Sam tomorrow morning at 9", reminder("call Sam", day(1, 9))),
      ("remind me to call Sam tomorrow at 17:30", reminder("call Sam", day(1, 17, 30))),
      ("remind me to meet Sam at 5 Main Street tomorrow",
        reminder("meet Sam at 5 Main Street", day(1), allDay: true)),
      ("remind me tomorrow at 3 pm call Sam", reminder("call Sam", day(1, 15))),
      ("remind me to rest in a half hour", reminder("rest", now.addingTimeInterval(1800))),
      ("remind me to move 2 to 3 boxes", reminder("move 2 to 3 boxes", nil)),
      ("remind me to sell half ten times", reminder("sell half ten times", nil)),
      ("Okay, remind me to call Sam tomorrow at 3 pm", reminder("call Sam", day(1, 15))),
    ] { #expect(parse(text) == expected, "\(text)") }
    #expect(parse("add a call to my calendar tomorrow from 12 to 1 pm")
      == .add(.init(kind: .event, title: "a call", start: day(1, 12), minutes: 60)))
    #expect(parse("Please, what's on my calendar?") == .events(.today))
  }

  @Test func eventsNeedTheCalendarOrAClearTime() {
    func event(_ title: String, _ start: Date, _ minutes: Int = 60) -> AgendaRequest {
      .add(.init(kind: .event, title: title, start: start, minutes: minutes))
    }
    #expect(parse("add lunch with Sam to my calendar tomorrow at noon")
      == event("lunch with Sam", day(1, 12)))
    #expect(parse("put lunch on the calendar tomorrow at noon for 30 minutes")
      == event("lunch", day(1, 12), 30))
    #expect(parse("add dinner tomorrow at 7 pm to my calendar") == event("dinner", day(1, 19)))
    #expect(parse("schedule a meeting with Sam tomorrow at 2 pm")
      == event("meeting with Sam", day(1, 14)))
    #expect(parse("create an event called Kite Day tomorrow at 2 pm")
      == event("Kite Day", day(1, 14)))
    #expect(parse("add Kite Day to my calendar tomorrow")
      == .add(.init(kind: .event, title: "Kite Day", start: day(1), allDay: true)))
    for text in ["schedule a meeting bot task in demo tomorrow", "create a meeting agenda for tomorrow",
      "create an event page tomorrow", "make an event listener in 5 minutes",
      "create a meeting agenda", "schedule a meeting with Sam", "add a calendar to my site",
      "what is a calendar", "open Calendar", "start a task in demo to add an event page"] {
      #expect(parse(text) == nil, "\(text)")
    }
  }

  @Test func questions() {
    for (text, request): (String, AgendaRequest) in [
      ("Hey Jarvis, what's on my calendar?", .events(.today)),
      ("what's on my calendar tomorrow", .events(.tomorrow)),
      ("do I have anything today", .events(.today)), ("what's my next meeting", .nextEvent),
      ("what are my reminders", .reminders), ("any reminders today", .reminders),
    ] {
      #expect(parse(text) == request, "\(text)")
      #expect(parseTier0(text) == .command(.agenda(request)), "\(text)")
    }
    // These phrases never reach a model, even when Jarvis cannot use them.
    #expect(parseTier0("remind me") == .command(.agenda(.unclear(.title))))
  }

  @Test func titlesAreOneCleanLineOfLimitedLength() throws {
    guard case .add(let entry) = try #require(
      parse("remind me to a\u{202E}b\nc " + String(repeating: "long ", count: 80))) else {
      Issue.record("expected an entry")
      return
    }
    #expect(entry.title.hasPrefix("a b c long"))
    #expect(entry.title.count <= 200)
  }
}

struct AgendaApprovalTests {
  private let start = Calendar.current.date(
    from: DateComponents(year: 2031, month: 3, day: 4, hour: 15))!
  private var now: Date { start.addingTimeInterval(-86400 * 40) }

  @Test func everyWriteFollowsTheApprovalRules() {
    let kind = PendingAction.Kind.agenda(.init(kind: .reminder, title: "call Sam", start: start))
    let room = PendingAction(kind, origin: .roomAudio)
    #expect(room.requiresClick)
    #expect(resolve(room, .transcript("yes"), reprompted: false) == .cancelled)
    #expect(resolve(room, .click(isSynthetic: true), reprompted: false) == .cancelled)
    #expect(resolve(room, .click(isSynthetic: false), reprompted: false) == .confirmed)
    let held = PendingAction(kind, origin: .pushToTalk)
    #expect(resolve(held, .transcript("confirm"), reprompted: false) == .confirmed)
    let long = PendingAction(.agenda(.init(kind: .reminder, title: String(
      repeating: "go ", count: 30), start: nil)), origin: .pushToTalk)
    #expect(long.requiresClick)
  }

  @Test func theAgentRunnerRefusesAgendaWrites() async {
    var talk = Conversation()
    let action = PendingAction(.agenda(.init(kind: .reminder, title: "call Sam", start: nil)))
    #expect(talk.recordDelivery(action).isEmpty)
    #expect(talk.history().isEmpty)
  }

  @Test func thePromptNamesTheExactDayAndTime() {
    func text(_ entry: AgendaEntry) -> String { Agenda.describe(entry, now: now) }
    #expect(text(.init(kind: .reminder, title: "call Sam", start: nil))
      == "Add a reminder with no time: 'call Sam'.")
    let timed = text(.init(kind: .reminder, title: "call Sam", start: start))
    #expect(timed.hasPrefix("Add a reminder for Tuesday, March 4 at 3:00"))
    #expect(Agenda.describe(.init(kind: .reminder, title: "call Sam", start: start),
      now: now.addingTimeInterval(-86400 * 60)).contains("March 4, 2031"))
    #expect(timed.hasSuffix(": 'call Sam'."))
    let day = text(.init(kind: .event, title: "Kite Day", start: start, allDay: true))
    #expect(day.hasPrefix("Add to your calendar, all day Tuesday, March 4"))
    #expect(text(.init(kind: .event, title: "lunch", start: start, minutes: 90))
      .contains("for 90 minutes"))
    #expect(text(.init(kind: .event, title: "bell", start: start, minutes: 1)).contains("for 1 minute:"))
  }
}

struct AgendaSummaryTests {
  private let base = Calendar.current.date(
    from: DateComponents(year: 2031, month: 3, day: 4, hour: 9))!
  private func item(_ title: String, _ hours: Double, allDay: Bool = false) -> AgendaItem {
    .init(title: title, start: base.addingTimeInterval(hours * 3600), allDay: allDay)
  }

  @Test func eventsAreShortAndInOrder() {
    #expect(Agenda.summary([], day: .today) == "Nothing on your calendar today.")
    #expect(Agenda.summary([], day: .tomorrow) == "Nothing on your calendar tomorrow.")
    let text = Agenda.summary([item("Lunch", 3), item("Kite Day", 0, allDay: true), item("Call", 1)],
      day: .today)
    #expect(text.hasPrefix("3 events today. Kite Day, all day. Call at 10:00"))
    let many = Agenda.summary((0..<8).map { item("E\($0)", Double($0)) }, day: .today)
    #expect(many.hasPrefix("8 events today.") && many.hasSuffix("And 3 more."))
  }

  // Anyone can send an invitation, so its title is untrusted text.
  @Test func titlesAreCleanedBeforeSpeech() {
    let text = Agenda.summary([item("**Pay**\n\u{202E}now " + String(repeating: "x ", count: 99), 1)],
      day: .today)
    #expect(text.hasPrefix("1 event today. Pay now x"))
    #expect(text.count < 120)
  }

  @Test func nextEventAndReminders() {
    #expect(Agenda.next([], now: base) == "Nothing else on your calendar in the next week.")
    #expect(Agenda.next([item("Call", 1), item("Kite Day", 0, allDay: true)], now: base)
      .hasPrefix("Next is Call, today at 10:00"))
    #expect(Agenda.reminders([], now: base) == "No reminders are due.")
    let due = Agenda.reminders(
      [item("Older", -60), item("Old", -30), item("Rent", 2)], undated: 1, now: base)
    #expect(due.hasPrefix("3 reminders are due. Rent at 11:00"))
    #expect(due.hasSuffix("Old, overdue. Older, overdue. One has no date."))
  }
}

struct AgendaPermissionTests {
  // Both stay optional. Nothing about them can hold up setup or bring it back.
  @Test func setupOffersThemWithoutRequiringThem() {
    let c = Config()
    #expect(SetupPolicy.steps(c) == [.permissions, .voice, .agenda, .computerUse, .finish])
    #expect(SetupPolicy.canContinue(.agenda, c, SetupProgress()))
    #expect(SetupPolicy.task(.agenda, c, SetupProgress()) == nil)
    #expect(SetupPolicy.version == 1)
    for mode: ComputerUseMode? in [nil, .dryRun, .guide, .background, .drive] {
      #expect(requiredPermissions(mode).isDisjoint(with: [.calendar, .reminders]))
    }
  }
}
