import Foundation
import Testing

@testable import JarvisCore
@testable import JarvisT3

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private func agent(
  _ id: String, _ status: String, waiting: Bool = false, settled: Bool = false,
  background: Int = 0, parent: String? = nil, title: String? = nil, updated: Date = start,
  project: String = "p"
) throws -> ThreadSummary {
  let row: [String: Any] = [
    "threadId": id, "projectId": project, "title": title ?? "Kite \(id)", "status": status,
    "waitingForInput": waiting, "settled": settled,
    "pendingBackgroundTasks": Array(repeating: [String: String](), count: background),
    "parentThreadId": parent ?? NSNull(), "updatedAt": updated.formatted(.iso8601),
  ]
  return try JSONDecoder().decode(
    ThreadSummary.self, from: JSONSerialization.data(withJSONObject: row))
}

struct AgentWatchTests {
  @Test func followedThreadReportsOnceWhenItFinishes() throws {
    var watch = AgentWatch()
    watch.follow(try agent("a", "running"), in: demo)
    #expect(watch.update([try agent("a", "running")], everyAgent: false).isEmpty)
    let done = watch.update([try agent("a", "completed")], everyAgent: false)
    #expect(done.map(\.outcome) == [.finished])
    #expect(AgentWatch.text(done) == "Kite a finished.")
    #expect(watch.projects.isEmpty)
    #expect(watch.update([try agent("a", "completed")], everyAgent: false).isEmpty)
    // A later run was never asked about.
    _ = watch.update([try agent("a", "running")], everyAgent: false)
    #expect(watch.update([try agent("a", "completed")], everyAgent: false).isEmpty)
  }

  @Test func aQuestionKeepsTheFollowUntilTheThreadEnds() throws {
    var watch = AgentWatch()
    watch.follow(try agent("a", "running"), in: demo)
    let asked = watch.update([try agent("a", "completed", waiting: true)], everyAgent: false)
    #expect(AgentWatch.text(asked) == "Kite a is waiting on you.")
    #expect(watch.update([try agent("a", "completed", waiting: true)], everyAgent: false).isEmpty)
    #expect(watch.projects == [demo])
    _ = watch.update([try agent("a", "running")], everyAgent: false)
    #expect(watch.update([try agent("a", "failed")], everyAgent: false).map(\.outcome) == [.failed])
    #expect(watch.projects.isEmpty)
  }

  @Test func aThreadAnsweredAndFinishedBetweenChecksStillReports() throws {
    var watch = AgentWatch()
    watch.follow(try agent("a", "running"), in: demo)
    _ = watch.update([try agent("a", "completed", waiting: true)], everyAgent: false)
    #expect(watch.update([try agent("a", "completed")], everyAgent: false).map(\.outcome)
      == [.finished])
  }

  @Test func backgroundWorkAndUnknownStatesAreNotTheEnd() throws {
    var watch = AgentWatch()
    watch.follow(try agent("a", "starting"), in: demo)
    for row in [
      try agent("a", "waiting", background: 1), try agent("a", "starting"), try agent("a", "waiting"),
    ] {
      #expect(watch.update([row], everyAgent: false).isEmpty)
    }
    // A failed refresh or a cleared cache has no rows at all.
    #expect(watch.update([], everyAgent: false).isEmpty)
    #expect(watch.update([try agent("a", "interrupted")], everyAgent: false).map(\.outcome)
      == [.stopped])
  }

  @Test func everyAgentNeedsTheSettingAndSkipsOldClosedAndChildThreads() throws {
    let before = [
      try agent("a", "running"), try agent("b", "running"), try agent("c", "running"),
      try agent("d", "running", parent: "a"), try agent("e", "completed"),
    ]
    let after = [
      try agent("a", "completed"), try agent("b", "completed", settled: true),
      try agent("c", "interrupted"), try agent("d", "completed", parent: "a"),
      try agent("e", "completed"), try agent("new", "completed"),
    ]
    var off = AgentWatch(), on = AgentWatch()
    #expect(off.update(before, everyAgent: false).isEmpty)
    #expect(off.update(after, everyAgent: false).isEmpty)
    #expect(on.update(before, everyAgent: true).isEmpty)
    #expect(on.update(after, everyAgent: true).map(\.thread.threadId) == ["a"])
  }

  @Test func followingAFinishedThreadWaitsForItsNextRun() throws {
    var watch = AgentWatch()
    let old = try agent("a", "completed")
    #expect(AgentWatch.promise(old)
      == "Kite a wasn't working when I last checked. I'll tell you if it runs and finishes.")
    #expect(AgentWatch.promise(try agent("a", "starting")) == "I'll tell you when Kite a is done.")
    #expect(AgentWatch.promise(try agent("a", "completed", waiting: true))
      == "Kite a is waiting on you. I'll tell you when it's done.")
    watch.follow(old, in: demo)
    #expect(watch.update([old], everyAgent: false).isEmpty)
    _ = watch.update([try agent("a", "running")], everyAgent: false)
    #expect(watch.update([old], everyAgent: false).map(\.outcome) == [.finished])
  }

  // Custom harnesses may reuse an ID in another project.
  @Test func sameIDInAnotherProjectIsAnotherThread() throws {
    var watch = AgentWatch()
    let mine = try agent("1", "running"), other = try agent("1", "completed", project: "q")
    watch.follow(mine, in: demo)
    for _ in 0..<3 { #expect(watch.update([mine, other], everyAgent: true).isEmpty) }
    #expect(watch.projects == [demo])
    #expect(watch.update([try agent("1", "completed"), other], everyAgent: true).count == 1)
  }

  @Test func everyAgentHearsTheEndAfterAQuickAnswer() throws {
    var watch = AgentWatch()
    _ = watch.update([try agent("a", "running")], everyAgent: true)
    let asked = try agent("a", "completed", waiting: true)
    #expect(watch.update([asked], everyAgent: true).map(\.outcome) == [.waiting])
    #expect(watch.update([try agent("a", "completed")], everyAgent: true).map(\.outcome)
      == [.finished])
  }

  @Test func stopForgetsEveryFollow() throws {
    var watch = AgentWatch()
    watch.follow(try agent("a", "running"), in: demo)
    watch.unfollowAll()
    #expect(watch.projects.isEmpty)
    #expect(watch.update([try agent("a", "completed")], everyAgent: false).isEmpty)
  }

  @Test func spokenTextIsShortPlainAndTitleOnly() throws {
    let long = String(repeating: "kite ", count: 40)
    func text(_ rows: [(String, AgentNotice.Outcome)]) throws -> String {
      AgentWatch.text(try rows.map { .init(thread: try agent("x", "completed", title: $0.0), outcome: $0.1) })
    }
    #expect(try text([("**Fix** `login`\nnow", .finished)]) == "Fix login now finished.")
    #expect(try text([("a\u{202E}b\u{7}c", .finished)]) == "a b c finished.")
    #expect(try text([("", .failed)]) == "An agent failed.")
    #expect(try text([(long, .finished)]).count < 80)
    #expect(try text([("A", .finished), ("B", .waiting), ("C", .finished)])
      == "2 agents finished: A and C. B is waiting on you.")
    #expect(try text(["A", "B", "C", "D", "E"].map { ($0, .finished) })
      == "5 agents finished: A, B, C and 2 more.")
  }
}

struct NoticeQueueTests {
  @Test func waitsForAnIdleMomentThenSpeaksOnce() {
    let now = Instant.now
    var queue = NoticeQueue()
    #expect(queue.next(.listening, idleSince: now, hearing: false, now: now + .seconds(9)) == nil)
    queue.add("One finished.", at: now)
    queue.add("Two finished.", at: now)
    for state: AudioState in [
      .capturing(.wake, turn: 1), .thinking(turn: 1), .speaking(turn: 1, followUpAfter: true),
      .followUp(deadline: now), .confirming(UUID(), deadline: now), .acting(turn: 1),
    ] {
      #expect(queue.next(state, idleSince: now, hearing: false, now: now + .seconds(60)) == nil)
    }
    #expect(queue.next(.listening, idleSince: now, hearing: false, now: now + .seconds(1)) == nil)
    #expect(queue.next(.listening, idleSince: now, hearing: false, now: now + .seconds(2))
      == "One finished. Two finished.")
    #expect(queue.next(.listening, idleSince: now, hearing: false, now: now + .seconds(3)) == nil)
  }

  @Test func givesSoundInTheRoomTimeToEnd() {
    let now = Instant.now
    var queue = NoticeQueue()
    queue.add("Done.", at: now)
    #expect(queue.next(.listening, idleSince: now, hearing: true, now: now + .seconds(14)) == nil)
    // Sound counts from the moment Jarvis went idle, not from a long turn before it.
    let idle = now + .seconds(60)
    #expect(queue.next(.listening, idleSince: idle, hearing: true, now: idle + .seconds(14)) == nil)
    #expect(queue.next(.listening, idleSince: idle, hearing: true, now: idle + .seconds(15))
      == "Done.")
  }

  @Test func staysQuietWhileMutedAndSpeaksAfterwards() {
    let now = Instant.now
    for reason: MuteReason in [
      .manual, .studioManual, .studioAuto(.callApp("us.zoom.xos")), .permissionMissing,
    ] {
      var queue = NoticeQueue()
      queue.add("Done.", at: now)
      let later = now + .seconds(3600)
      #expect(queue.next(.muted(reason), idleSince: now, hearing: false, now: later) == nil)
      #expect(queue.next(.listening, idleSince: later, hearing: false, now: later + .seconds(2))
        == "Done.")
    }
  }
}

struct NoticeStateTests {
  @Test func aNoticeNeverOpensTheMicWithoutTheWakeWord() {
    let now = Instant.now
    let config = AudioConfig()
    let (speaking, effects) = reduce(.listening, .noticeReady, now: now, config: config)
    #expect(speaking == .speaking(turn: 1, followUpAfter: false))
    #expect(effects == [.armEscape])
    #expect(!speaking.takesVoiceInterruption)
    #expect(reduce(speaking, .bargeIn(.voice), now: now, config: config).0 == speaking)
    let (after, done) = reduce(speaking, .ttsFinished, now: now, config: config)
    #expect(after == .listening)
    #expect(!done.contains(.startRecognition(preRollMs: 0)))
    #expect(reduce(speaking, .escape, now: now, config: config).0 == .listening)
    #expect(reduce(speaking, .pttDown, now: now, config: config).0
      == .capturing(.pushToTalk(hold: true), turn: 1))
    #expect(AudioState.speaking(turn: 1, followUpAfter: true).takesVoiceInterruption)
  }

  @Test func aNoticeCannotReplaceAnotherState() {
    let now = Instant.now
    for state: AudioState in [
      .muted(.manual), .muted(.studioAuto(.abletonInput)), .capturing(.wake, turn: 1),
      .thinking(turn: 1), .confirming(UUID(), deadline: now + .seconds(9)), .acting(turn: 1),
      .followUp(deadline: now + .seconds(9)),
    ] {
      #expect(reduce(state, .noticeReady, now: now, config: AudioConfig()).0 == state)
    }
  }
}

struct FollowCommandTests {
  @Test func phrases() {
    for (text, ref): (String, String?) in [
      ("tell me when it's done", "it"), ("Jarvis, let me know when it's finished", "it"),
      ("let me know when that's done", "that"), ("notify me when it finishes", "it"),
      ("tell me when that thread is done", "that thread"),
      ("tell me when this session is done", "this session"),
      ("tell me when the Paper Kites thread is finished", "paper kites"),
      ("please let me know once the second one is ready", "second one"),
      ("tell me when anything finishes", nil), ("tell me when they're all done", nil),
      ("let me know when all of them are done", nil), ("tell me when every agent is done", nil),
    ] {
      #expect(parseTier0(text) == .command(.followAgent(ref)), "\(text)")
    }
    for text in ["stop telling me", "stop agent alerts", "cancel agent alerts"] {
      #expect(parseTier0(text) == .command(.unfollowAgents))
    }
    for text in [
      "tell me when you're done", "tell me when you are done", "tell me when the war ended",
      "tell me what's done", "tell it when it's done", "tell me when my ten minute timer is done",
      "tell me when its done and start a task in demo",
    ] {
      #expect(parseTier0(text) == .passThrough(text), "\(text)")
    }
  }

  @Test func announcedThreadAnswersReadsButNeverRedirectsReplies() throws {
    let a = try agent("a", "completed"), b = try agent("b", "completed")
    var talk = Conversation()
    talk.activeThread = a
    talk.announcedThread = b
    #expect(talk.resolve("that thread", in: [a, b], read: true) == b)
    #expect(talk.resolve("latest reply", in: [a, b], read: true) == b)
    #expect(talk.resolve("that thread", in: [a, b]) == a)
    talk.activeThread = a
    #expect(talk.announcedThread == nil)
    talk.announcedThread = b
    talk.lastThreads = [a]
    #expect(talk.announcedThread == nil)
  }

  @Test func readTheQuestionMeansTheOneJustAnnounced() throws {
    let a = try agent("a", "completed", waiting: true), b = try agent("b", "completed", waiting: true)
    var talk = Conversation()
    talk.lastThreads = [a]
    talk.announcedThread = b
    #expect(talk.waitingQuestion(in: [a, b]) == b)
    talk.announcedThread = nil
    #expect(talk.waitingQuestion(in: [a, b]) == a)
  }

  @Test func alertsForEveryAgentStartOff() throws {
    #expect(!Config().announceAgents)
    #expect(!(try JSONDecoder().decode(Config.self, from: Data("{}".utf8)).announceAgents))
    #expect(!(try JSONDecoder().decode(
      Config.self, from: Data(#"{"announceAgents":"yes"}"#.utf8)).announceAgents))
    var config = Config()
    config.announceAgents = true
    #expect(try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config)) == config)
  }
}
