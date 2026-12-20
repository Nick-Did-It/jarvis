import Foundation
import Synchronization
import Testing

@testable import JarvisCore
@testable import JarvisT3

let demo = Project("demo", root.resolvingSymlinksInPath().path)
func threads() throws -> [ThreadSummary] { try Status.decode(fixture("t3-thread-list.json")) }
struct T3StatusTests {
  @Test func buckets() throws {
    let list = try threads()
    let now = try Date("2026-01-01T10:00:00Z", strategy: .iso8601)
    #expect(
      list.map { bucket($0, now: now) } == [
        .working, .working, .waitingOnUser, .recentlyFinished, .other, .other, .recentlyFinished,
        .other, .other,
      ])
    #expect(
      Status.summary(list, now: now)
        == "2 working: Paper Kites 0, Paper Kites 1. 1 waiting on you: Paper Kites 2. 2 finished in the last six hours, latest: Paper Kites 3, Paper Kites 6.")
    let answer = try Status.question(fixture("t3-thread-show.json"))
    #expect(answer.prefix(2) == ["Which kite?", "Red or blue?"])
    #expect(ThreadMatcher.match("Paper Kites", list) == nil)
    #expect(ThreadMatcher.match("Paper Kites 2", list) == list[2])
  }
}
struct T3CommandBuilderTests {
  @Test func args() throws {
    let ctx = BrainContext([demo], try threads())
    for (m, p, model, opt): (Preset, String, String, String) in [
      (.opus, "claudeAgent", "claude-opus-5-5", "effort=high"),
      (.sonnet, "claudeAgent", "claude-sonnet-5-5", "effort=medium"),
      (.astra, "codex", "gpt-6.3-astra", "reasoningEffort=high"),
      (.neon, "antigravity", "gemini-4-neon", "thought_level=high"),
      (.hydrogen, "antigravity", "gemini-4-hydrogen", "thought_level=medium"),
      (.fable, "claudeAgent", "claude-fable-5-2", "effort=high"),
      (.haiku, "claudeAgent", "claude-haiku-5-5", "effort=medium"),
      (.helium, "antigravity", "gemini-helium", "thought_level=medium"),
      (.carbon, "antigravity", "gemini-4-carbon", "thought_level=high"),
    ] {
      let (args, data) = try T3CommandBuilder.build(
        .t3Start(.init(demo, m, "  body  ")), context: ctx)
      #expect(
        args == [
          "thread", "start", "--json", "--generate-title", "--provider", p, "--model", model,
          "--option", opt, demo.path, "-",
        ])
      #expect(data == Data("body".utf8))
    }
    let send = PendingAction.Kind.t3Send(.init(ctx.threads[2], "hello"))
    #expect(PendingAction(send).readback.contains("Reply to 'Paper Kites 2' (it's waiting on you)"))
    let (args, data) = try T3CommandBuilder.build(send, context: ctx)
    #expect(args == ["thread", "send", "--json", "id-2", "-"])
    #expect(data == Data("hello".utf8))
    for id in ["claude_api_reviews", "free"] {
      #expect(throws: ErrorCode.denied) { try T3CommandBuilder.provider(id) }
    }
    let full = String(repeating: "a", count: AgentMessage.limit)
    #expect(try T3CommandBuilder.build(.t3Start(.init(demo, .opus, full)), context: ctx).1 == Data(full.utf8))
    #expect(throws: ErrorCode.invalid) {
      try T3CommandBuilder.build(.t3Start(.init(demo, .opus, full + "a")), context: ctx)
    }
    #expect(throws: ErrorCode.t3ProjectUnknown) {
      try T3CommandBuilder.build(.t3Start(.init(demo, .opus, "hello")), context: .init())
    }
    let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createSymbolicLink(atPath: temp.path, withDestinationPath: "/etc")
    defer { try? FileManager.default.removeItem(at: temp) }
    #expect(throws: ErrorCode.t3ProjectUnknown) {
      try ProjectRegistry.checked(
        .init("bad", temp.path), home: temp.deletingLastPathComponent().path)
    }
  }
}
struct T3RunnerTests {
  @Test func backgroundRefreshRespectsJobLocks() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("{\"pid\":\(getpid())}".utf8).write(to: file)
    let fake = FakeLauncher()
    let cache = T3StatusCache(T3Runner(launcher: fake))
    await cache.refresh([demo], lockFiles: [file.path])
    #expect(await fake.count == 0)
    await cache.refresh([demo], background: false, lockFiles: [file.path])
    #expect(await fake.count == 1)
  }

  @Test func flight() async throws {
    let fake = FakeLauncher()
    let runner = T3Runner(launcher: fake)
    let cache = T3StatusCache(runner)
    async let a: Void = cache.refresh([demo], background: false)
    async let b: Void = cache.refresh([demo], background: false)
    _ = await (a, b)
    #expect(await fake.count == 1)
    #expect(await fake.env == ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"])
    #expect(await cache.context().threads.count == 8)
    await #expect(throws: ErrorCode.t3ProjectUnknown) {
      try await runner.run(["unknown"], seconds: 5)
    }
    await #expect(throws: ErrorCode.timeout) { try await runner.run(["timeout"], seconds: 10) }
    #expect(await fake.terminated == [3])
    let action = PendingAction(.t3Start(.init(demo, .neon, "hello")))
    await #expect(throws: ErrorCode.denied) {
      try await runner.dispatch(action, input: .timeout, context: .init([demo]), kill: KillSwitch())
    }
    #expect(await fake.count == 3)
  }
}

extension T3RunnerTests {
  @Test func confirmationIsSingleUse() async throws {
    let launcher = FakeLauncher()
    let runner = T3Runner(launcher: launcher)
    let context = BrainContext([demo])
    let kind = PendingAction.Kind.t3Start(.init(demo, .hydrogen, "hello"))
    let pending = PendingAction(kind, origin: .pushToTalk)
    let kill = KillSwitch()
    for input: ConfirmInput in [
      .escape, .timeout, .transcript("yes maybe"), .click(isSynthetic: true),
    ] {
      await #expect(throws: ErrorCode.denied) {
        try await runner.dispatch(pending, input: input, context: context, kill: kill)
      }
    }
    kill.engage()
    await #expect(throws: ErrorCode.denied) {
      try await runner.dispatch(pending, input: .transcript("yes"), context: context, kill: kill)
    }
    kill.reset()
    let expired = PendingAction(kind, now: Instant.now.advanced(by: .seconds(-20)))
    await #expect(throws: ErrorCode.denied) {
      try await runner.dispatch(
        expired, input: .click(isSynthetic: false), context: context, kill: kill)
    }
    #expect(await launcher.count == 0)
    try await runner.dispatch(pending, input: .transcript("send it"), context: context, kill: kill)
    await #expect(throws: ErrorCode.denied) {
      try await runner.dispatch(
        pending, input: .transcript("send it"), context: context, kill: kill)
    }
    #expect(await launcher.count == 1)
  }
}
extension T3CommandBuilderTests {
  @Test func blockedReply() throws {
    let body = try fixture("t3-thread-list.json")
    for provider in ["claude_api_reviews", "unknown"] {
      let modified = String(decoding: body, as: UTF8.self).replacingOccurrences(
        of: "codex", with: provider)
      let list = try Status.decode(Data(modified.utf8))
      #expect(throws: ErrorCode.denied) {
        try T3CommandBuilder.build(.t3Send(.init(list[0], "hello")), context: .init([], list))
      }
    }
  }
}

extension T3StatusTests {
  @Test func installedCLISchema() throws {
    let row = try #require(Status.decode(fixture("t3-live-list.json")).first)
    #expect(row.threadId == "test-thread")
    #expect(row.providerInstanceId == "antigravity")
    #expect(row.parentThreadId == nil)
    #expect(row.pendingBackgroundTaskCount == 1)
    #expect(!row.waitingForInput)
    #expect(bucket(row, now: .now) == .working)
    let base = try Date("2026-12-17T08:32:50Z", strategy: .iso8601)
    #expect(abs(row.updatedAt.timeIntervalSince(base) - 0.262) < 0.001)
    let show = Data(#"{"thread":{"threadId":"test-thread"},"messages":[{"role":"assistant","runId":"test-run","text":"Ready to continue?"}],"error":null}"#.utf8)
    #expect(try Status.question(show) == ["Ready to continue?"])
  }
}

private actor DelayedList: ProcessLauncher {
  private(set) var calls = 0
  let delay: Duration
  init(_ delay: Duration = .milliseconds(150)) { self.delay = delay }
  func run(executable: URL, args: [String], stdin: Data?, env: [String: String], timeout: Duration, cwd: URL? = nil)
    async throws -> ProcessResult {
    calls += 1
    if args.last == demo.path {
      try await Task.sleep(for: delay)
      return try .init(0, fixture("t3-live-list.json"), Data())
    }
    return .init(0, Data("[]".utf8), Data())
  }
}
extension T3RunnerTests {
  @Test func coldReadWaitsForSlowProject() async throws {
    let cache = T3StatusCache(T3Runner(launcher: DelayedList()))
    let other = Project("fast", demo.path + "/Sources")
    let (ctx, stale) = try await cache.read([demo, other])
    #expect(ctx.projects.count == 2)
    #expect(ctx.threads.count == 1)
    #expect(!stale)
  }
}

extension T3RunnerTests {
  @Test func followUpUsesConfirmedReceipt() async throws {
    struct ReceiptLauncher: ProcessLauncher {
      func run(executable: URL, args: [String], stdin: Data?, env: [String: String],
        timeout: Duration, cwd: URL? = nil) async throws -> ProcessResult {
        if args.prefix(2) == ["thread", "start"] {
          return .init(0, Data(#"{"threadId":"id-1"}"#.utf8))
        }
        return try .init(0, fixture("t3-thread-list.json"))
      }
    }
    let runner = T3Runner(launcher: ReceiptLauncher())
    let cache = T3StatusCache(runner)
    let message = String(repeating: "word ", count: 26) + "last word"
    let action = PendingAction(.t3Start(.init(demo, .neon, message)))
    #expect(action.confirmationText.contains(message))
    #expect(!action.readback.contains("last word"))
    #expect(action.requiresClick)
    await #expect(throws: ErrorCode.denied) {
      try await runner.dispatch(action, input: .transcript("confirm"),
        context: .init([demo]), kill: KillSwitch())
    }
    let id = try #require(try await runner.dispatch(action, input: .click(isSynthetic: false),
      context: .init([demo]), kill: KillSwitch()).threadId)
    let started = try #require(await cache.startedThread(id, in: demo))
    #expect(started.threadId == "id-1")
    #expect(await cache.project(for: started) == demo)
    #expect(await cache.startedThread("missing", in: demo) == nil)
  }
}

extension T3RunnerTests {
  @Test func listRejectsInvalidProjectBeforeLaunch() async {
    let fake = FakeLauncher()
    let runner = T3Runner(launcher: fake)
    await #expect(throws: ErrorCode.t3ProjectUnknown) { try await runner.list(.init("bad", "/")) }
    #expect(await fake.count == 0)
  }

  @Test func inheritedPipesRespectDeadline() async {
    let start = Instant.now
    // A fixed local fixture exits immediately, leaving a short-lived child holding both pipes.
    await #expect(throws: ErrorCode.timeout) {
      try await LocalLauncher().run(executable: URL(filePath: "/bin/sh"),
        args: ["-c", "/bin/sleep 2 & echo ok"], stdin: nil, env: [:], timeout: .milliseconds(200))
    }
    #expect(start.duration(to: .now) < .seconds(1))
  }

  @Test func boundedProcessIO() async throws {
    let launcher = LocalLauncher()
    let input = Data(repeating: 65, count: 256 * 1024)
    let result = try await launcher.run(executable: URL(filePath: "/bin/cat"),
      args: [], stdin: input, env: [:], timeout: .seconds(5))
    #expect(result.stdout == input)
    for redirect in ["", " >&2"] {
      await #expect(throws: ErrorCode.overflow) {
        try await launcher.run(executable: URL(filePath: "/bin/sh"),
          args: ["-c", "/usr/bin/head -c 4194305 /dev/zero" + redirect], stdin: nil, env: [:], timeout: .seconds(5))
      }
    }
  }
}

extension T3RunnerTests {
  // A lookup can begin while Jarvis is checking only the project of a thread someone asked about.
  @Test func aLookupThatJoinsAPartialRefreshStillSeesEveryProject() async throws {
    let launcher = DelayedList()
    let cache = T3StatusCache(T3Runner(launcher: launcher))
    let other = Project("other", demo.path + "/Sources")
    async let partial: Void = cache.refresh([demo], background: false, partial: true)
    for _ in 0..<100 {
      if await launcher.calls == 1 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(try await cache.read([demo, other]).0.projects.count == 2)
    await partial
  }

  @Test func aPartialStatusFetchesTheMissingProjects() async throws {
    let cache = T3StatusCache(T3Runner(launcher: FakeLauncher()))
    let other = Project("other", demo.path + "/Sources")
    await cache.refresh([other], background: false, partial: true)
    #expect(try await cache.status([demo, other]).partial)
    for _ in 0..<100 {
      if await cache.context().projects.count == 2 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(try await !cache.status([demo, other]).partial)
  }

  // A job lock only lets Jarvis check the thread someone asked about.
  @Test func lookingAtOneProjectDoesNotHideTheOthers() async throws {
    let fake = FakeLauncher()
    let cache = T3StatusCache(T3Runner(launcher: fake))
    let other = Project("other", demo.path + "/Sources")
    await cache.refresh([demo], background: false, partial: true)
    #expect(await cache.context().projects.count == 1)
    #expect(try await cache.read([demo, other]).0.projects.count == 2)
    let count = await fake.count
    _ = try await cache.read([demo, other])
    #expect(await fake.count == count)
    _ = try await cache.read([demo, other], maxAge: -1)
    #expect(await fake.count == count + 2)
  }
}

extension T3StatusTests {
  @Test func statusCountsEachCacheEntryOnce() async throws {
    let fake = FakeLauncher([try .init(0, fixture("t3-live-list.json"))])
    let cache = T3StatusCache(T3Runner(launcher: fake))
    await cache.refresh([demo])
    let report = try await cache.status([demo, Project(demo.name, demo.path + "/Sources")])
    #expect(report.threads.count == 1)
    #expect(report.partial && !report.stale)
  }

  @Test func cancelRefreshKeepsSummariesButDiscardsLateResults() async throws {
    let launcher = DelayedList(.milliseconds(400))
    let cache = T3StatusCache(T3Runner(launcher: launcher))
    let other = Project("fast", demo.path + "/Sources")
    await cache.refresh([other])
    async let refresh: Void = cache.refresh([demo])
    for _ in 0..<100 {
      if await launcher.calls == 2 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await launcher.calls == 2)
    await cache.cancelRefresh()
    await refresh
    #expect(await cache.context().projects == [other])
    await cache.clear()
    #expect(await cache.context().projects.isEmpty)
  }

  @Test func coldStatusWaitsForMoreThanTheFirstEmptyProject() async throws {
    let cache = T3StatusCache(T3Runner(launcher: DelayedList()))
    let projects = [demo, Project("fast", demo.path + "/Sources")]
    let result = try await cache.status(projects)
    #expect(!result.partial && !result.stale)
    #expect(result.threads.count == 1)
  }

  @Test func coldStatusJoinsPrefetchWithPartialResults() async throws {
    let cache = T3StatusCache(T3Runner(launcher: DelayedList(.milliseconds(400))))
    let projects = [demo, Project("fast", demo.path + "/Sources")]
    async let refresh: Void = cache.refresh(projects)
    for _ in 0..<100 {
      if await !cache.context().projects.isEmpty { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let result = try await cache.status(projects)
    #expect(!result.partial && result.threads.count == 1)
    await refresh
  }

  @Test func coldStatusLimitsPartialWaitButAllowsFirstResultMoreTime() async throws {
    let projects = [demo, Project("fast", demo.path + "/Sources")]
    let cache = T3StatusCache(T3Runner(launcher: DelayedList(.seconds(4))))
    let only = T3StatusCache(T3Runner(launcher: DelayedList(.milliseconds(2250))))
    async let single = only.status([demo])
    let start = Instant.now
    let result = try await cache.status(projects)
    #expect(start.duration(to: .now) >= .seconds(2))
    #expect(result.partial && !result.stale)
    await cache.clear()
    let full = try await single
    #expect(!full.partial && full.threads.count == 1)
  }

  @Test func statusReportSeparatesAgeFromCoverage() {
    let fresh = Status.report([], query: .working, partial: true).summary
    #expect(fresh.contains("Some projects") && fresh.contains("in the projects that reported"))
    #expect(!fresh.contains("Last known") && !fresh.contains("0 working"))
    let all = Status.report([], partial: true).summary
    #expect(all == "Some projects haven't reported. No active, waiting or recently finished threads in the projects that reported.")
    let older = Status.report([], query: .working, stale: true, partial: true).summary
    #expect(older == "Last known status. " + fresh)
    #expect(Status.report([], query: .working, stale: true).summary == "Last known status. 0 working.")
  }

  @Test func statusFromCacheWhileRefreshing() async throws {
    let now = Mutex(Date())
    let fake = FakeLauncher([try .init(0, fixture("t3-live-list.json")), .init(0, Data("[]".utf8))])
    let cache = T3StatusCache(T3Runner(launcher: fake), now: { now.withLock { $0 } })
    await cache.refresh([demo])
    now.withLock { $0.addTimeInterval(30) }
    #expect(try await !cache.status([demo]).stale)
    now.withLock { $0.addTimeInterval(1) }
    #expect(try await cache.status([demo]).stale)
    now.withLock { $0.addTimeInterval(150) }
    let saved = try await cache.status([demo])
    #expect(saved.stale && !saved.partial)
    #expect(saved.threads.count == 1)
    for _ in 0..<100 {
      if await cache.context().threads.isEmpty { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await fake.count == 2)
    #expect(await cache.context().threads.isEmpty)
  }

  @Test func statusOmitsExpiredProjectAndRespectsBackgroundLock() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("{\"pid\":\(getpid())}".utf8).write(to: file)
    let now = Mutex(Date())
    let fake = FakeLauncher([try .init(0, fixture("t3-live-list.json")), .init(0, Data("[]".utf8)),
      .init(1, Data(), Data("server down".utf8))])
    let cache = T3StatusCache(T3Runner(launcher: fake), now: { now.withLock { $0 } })
    let other = Project("other", demo.path + "/Sources")
    await cache.refresh([demo])
    now.withLock { $0.addTimeInterval(301) }
    await cache.refresh([other])
    await cache.refresh([demo])
    let saved = try await cache.status([demo, other], lockFiles: [file.path])
    #expect(saved.partial && !saved.stale)
    #expect(saved.threads.isEmpty)
    await cache.refresh([demo, other], lockFiles: [file.path])
    #expect(await fake.count == 3)
  }

  @Test func expiredStatusFailsWhenRefreshFails() async throws {
    let now = Mutex(Date())
    let fake = FakeLauncher([try .init(0, fixture("t3-live-list.json")),
      .init(1, Data(), Data("server down".utf8))])
    let cache = T3StatusCache(T3Runner(launcher: fake), now: { now.withLock { $0 } })
    await cache.refresh([demo])
    now.withLock { $0.addTimeInterval(301) }
    await #expect(throws: ErrorCode.t3ServerDown) { try await cache.status([demo]) }
  }
}
