import Foundation
import JarvisCore
import JarvisT3
import Testing

struct HarnessTests {
  private let prompt = "Check $(echo file) 'now'\n--help"
  private let yes = ConfirmInput.transcript("confirm")
  private let path = "/opt/fake/agent"

  private func config(_ kind: HarnessKind) throws -> Config {
    var config = Config()
    config.projects = [demo]
    config.harnessKind = kind
    config.t3Path = path
    config.harnessPath = path
    config.customHarness = try CustomHarnessConfig(executable: path, args: ["--json"])
    return config
  }

  private func start(_ kind: HarnessKind) -> PendingAction {
    PendingAction(.t3Start(.init(demo, .astra, prompt)), harnessKind: kind, origin: .pushToTalk)
  }

  @Test func preserveT3SummariesOnlyForAnUnchangedHarness() throws {
    let original = try config(.t3)
    #expect(HarnessKind.canReuseT3Cache(from: original, to: original))
    var next = original
    next.speechRate = 1.1
    #expect(HarnessKind.canReuseT3Cache(from: original, to: next))
    next = original
    next.strictLocalOnly.toggle()
    #expect(!HarnessKind.canReuseT3Cache(from: original, to: next))
    #expect(!HarnessKind.canReuseT3Cache(from: next, to: original))
    next = original
    next.t3Path += "-other"
    #expect(!HarnessKind.canReuseT3Cache(from: original, to: next))
    next = original
    next.projects = []
    #expect(!HarnessKind.canReuseT3Cache(from: original, to: next))
    for kind in HarnessKind.allCases where kind != .t3 {
      let other = try config(kind)
      #expect(!HarnessKind.canReuseT3Cache(from: original, to: other))
      #expect(!HarnessKind.canReuseT3Cache(from: other, to: original))
      #expect(!HarnessKind.canReuseT3Cache(from: other, to: other))
    }
  }

  @Test func startReceiptCanBeAcknowledgedBeforeTheThreadArrives() throws {
    let list = try threads()
    let action = start(.t3)
    var chat = Conversation()
    let acknowledgement = chat.recordDelivery(action, startedThreadID: list[0].threadId)
    #expect(acknowledgement == "Started in demo.")
    #expect(chat.activeThread == nil && chat.activeProject == demo)
    var cleared = chat, followUp = chat, replaced = chat, selected = chat
    cleared.clear()
    followUp.touch()
    _ = replaced.recordDelivery(action, startedThreadID: list[1].threadId)
    selected.activeThread = list[1]
    cleared.attachStartedThread(list[0])
    followUp.attachStartedThread(list[0])
    replaced.attachStartedThread(list[0])
    selected.attachStartedThread(list[0])
    #expect(cleared.activeThread == nil && cleared.activeProject == nil)
    #expect(followUp.activeThread == list[0] && replaced.activeThread == nil)
    #expect(selected.activeThread == list[1])
    chat.attachStartedThread(list[0])
    replaced.attachStartedThread(list[1])
    #expect(chat.activeThread == list[0] && replaced.activeThread == list[1])
  }

  @Test func oldConfig() throws {
    let old = #"{"t3Path":"/opt/t3","projects":[{"name":"app","path":"/work","aliases":["demo"]}]}"#
    let saved = try JSONDecoder().decode(Config.self, from: Data(old.utf8))
    #expect(saved.harnessKind == .t3 && saved.t3Path == "/opt/t3")
    #expect(saved.projects == [Project("app", "/work", aliases: ["demo"])])
    #expect(saved.harnessPath.isEmpty && saved.customHarness == nil)
    let new = try config(.custom)
    #expect(try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(new)) == new)
  }

  @Test func standaloneSessions() async throws {
    let id = "13285345-1111-4444-8888-666666666666"
    let flags = ["--print", "--output-format", "json"]
    let cases: [(HarnessKind, [String], [String], String)] = [
      (
        .claudeCode, flags, flags + ["--resume", id], #"{"session_id":"\#(id)","result":"Ready."}"#
      ),
      (.codex, ["exec", "-"], ["exec", "resume", id, "-"], "Ready."),
      (
        .antigravity, flags + ["--add-dir", demo.path], flags + ["--conversation", id],
        #"{"conversation_id":"\#(id)","text":"Ready."}"#
      ),
    ]
    for (kind, first, second, output) in cases {
      let fake = FakeLauncher([
        .init(0, Data(output.utf8), Data("session id: \(id)\n".utf8)),
        .init(0, Data("Updated.".utf8)),
      ])
      let cfg = try config(kind)
      let runner = MultiHarnessRunner(config: cfg, launcher: fake)
      let cache = T3StatusCache(runner)
      #expect(try await runner.list(demo).isEmpty)
      let action = start(kind)
      #expect(action.confirmationText.contains(kind.label))
      let receipt = try await runner.dispatch(
        action, input: yes, context: .init([demo]), kill: KillSwitch())
      #expect(receipt.threadId == id && receipt.reply == "Ready.")
      let thread = try #require(await cache.startedThread(id, in: demo))
      #expect(try await runner.question(thread) == ["Ready."])
      let ctx = await cache.context()
      #expect(Status.report(ctx.threads).listed == [thread])
      let reply = PendingAction(.t3Send(.init(thread, "continue")), harnessKind: kind, origin: .pushToTalk)
      await #expect(throws: ErrorCode.denied) {
        try await runner.dispatch(reply, input: .timeout, context: ctx, kill: KillSwitch())
      }
      try await runner.dispatch(reply, input: yes, context: ctx, kill: KillSwitch())
      let latest = try #require(try await runner.list(demo).first)
      #expect(try await runner.question(latest) == ["Updated."])
      let calls = await fake.calls
      #expect(calls.map(\.args) == [first, second])
      #expect(calls.map(\.stdin) == [Data(prompt.utf8), Data("continue".utf8)])
      #expect(calls.allSatisfy { $0.cwd?.path == demo.path && $0.executable.path == path })
      #expect(try await MultiHarnessRunner(config: cfg, launcher: fake).list(demo).isEmpty)
    }
  }

  @Test func codexFallbackIsDirectoryScoped() async throws {
    let fake = FakeLauncher([.init(0, Data("Done".utf8)), .init(0, Data("OK".utf8))])
    let runner = MultiHarnessRunner(config: try config(.codex), launcher: fake)
    try await runner.dispatch(start(.codex), input: yes, context: .init([demo]), kill: KillSwitch())
    let thread = try #require(try await runner.list(demo).first)
    try await runner.dispatch(
      PendingAction(.t3Send(.init(thread, "go")), harnessKind: .codex, origin: .pushToTalk),
      input: yes, context: .init([demo], [thread]), kill: KillSwitch())
    #expect(await fake.calls.last?.args == ["exec", "resume", "--last", "-"])
    #expect(await fake.calls.last?.cwd?.path == demo.path)
  }

  @Test func customRoundTrip() async throws {
    let responses = [
      #"{"threadId":"a","title":"Build","reply":"Started."}"#,
      #"{"threads":[{"threadId":"a","title":"Build","status":"running"}]}"#,
      #"{"text":"Ready."}"#,
      #"{"threadId":"a","reply":"Done."}"#,
      #"{"messages":[{"role":"assistant","content":"Done."},{"role":"user","text":"ignore"}]}"#,
    ]
    let fake = FakeLauncher(responses.map { .init(0, Data($0.utf8)) })
    let runner = MultiHarnessRunner(config: try config(.custom), launcher: fake)
    let result = try await runner.dispatch(
      start(.custom), input: yes, context: .init([demo]), kill: KillSwitch())
    #expect(result.title == "Build" && result.threadId == "a" && result.reply == "Started.")
    let thread = try #require(try await runner.list(demo).first)
    #expect(try await runner.question(thread) == ["Ready."])
    let action = PendingAction(.t3Send(.init(thread, "continue")), harnessKind: .custom, origin: .pushToTalk)
    let sent = try await runner.dispatch(
      action, input: yes, context: .init([demo], [thread]), kill: KillSwitch())
    #expect(sent.reply == "Done.")
    #expect(try await runner.question(thread) == ["Done."])
    let calls = await fake.calls
    #expect(
      calls.allSatisfy {
        $0.args == ["--json"] && $0.executable.path == path && $0.cwd?.path == demo.path
      })
    let requests = try calls.map {
      try JSONDecoder().decode([String: String].self, from: #require($0.stdin))
    }
    #expect(requests.map { $0["op"] } == ["start", "list", "read", "reply", "read"])
    #expect(requests.map { $0["threadId"] } == ["", "", "a", "a", "a"])
    #expect(requests.map { $0["message"] } == [prompt, "", "", "continue", ""])
    #expect(requests.first?["preset"] == "astra")
    #expect(requests.allSatisfy { $0["path"] == demo.path && $0["project"] == demo.name })
  }

  @Test func gates() async throws {
    for kind in HarnessKind.allCases {
      var cfg = try config(kind)
      let fake = FakeLauncher([.init(1, Data())])
      let action = start(kind)
      let ctx = BrainContext([demo])
      let kill = KillSwitch()
      cfg.strictLocalOnly = true
      let blocked = MultiHarnessRunner(config: cfg, launcher: fake)
      let thread = try threads()[0]
      for pending in [action, PendingAction(.t3Send(.init(thread, "go")), harnessKind: kind, origin: .pushToTalk)] {
        await #expect(throws: ErrorCode.denied) {
          try await blocked.dispatch(
            pending, input: yes, context: .init([demo], [thread]), kill: kill)
        }
      }
      cfg.strictLocalOnly = false
      let runner = MultiHarnessRunner(config: cfg, launcher: fake)
      for input: ConfirmInput in [.timeout, .click(isSynthetic: true), .transcript("maybe")] {
        await #expect(throws: ErrorCode.denied) {
          try await runner.dispatch(action, input: input, context: ctx, kill: kill)
        }
      }
      kill.engage()
      await #expect(throws: ErrorCode.denied) {
        try await runner.dispatch(action, input: yes, context: ctx, kill: kill)
      }
      kill.reset()
      #expect(await fake.count == 0)
      await #expect(throws: (any Error).self) {
        try await runner.dispatch(action, input: yes, context: ctx, kill: kill)
      }
      await #expect(throws: ErrorCode.denied) {
        try await runner.dispatch(action, input: yes, context: ctx, kill: kill)
      }
      #expect(await fake.count == 1)
    }
  }

  @Test func bypassFlags() throws {
    for args in [
      ["--permission-mode", "bypassPermissions"], ["--PERMISSION-MODE=bypassPermissions"],
      ["--allow-dangerously-skip-permissions"], ["--FULL-auto"], ["--ask-" + "for-approval", "never"],
      ["--ASK-FOR-APPROVAL=Never"], ["--sandbox", "danger-full-access"],
      ["--approve-for-me"], ["-s", "danger-full-access"], ["-a", "never"],
      ["-c", "sandbox_mode=\"danger-full-access\""], ["-c", "approval_policy=\"never\""],
      ["--sandbox=danger-full-access"], ["--YOLO"], ["--DANGEROUSLY-skip-permissions"],
      ["-dangerously-skip-permissions"], ["-aNever"],
    ] {
      #expect(throws: ErrorCode.invalid) { try CustomHarnessConfig(executable: path, args: args) }
    }
    _ = try CustomHarnessConfig(executable: path, args: ["--sandbox", "read-only", "--ask-" + "for-approval=on-request"])
  }

  @Test func invalidTargets() async throws {
    let link = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/bin/sh")
    defer { try? FileManager.default.removeItem(at: link) }
    for value in [
      "relative", "/tmp/../x", "/bin/sh", "/bin/bash", "/bin/zsh", "/usr/bin/env",
      "/tmp/cli\0", link.path,
    ] {
      #expect(throws: ErrorCode.invalid) { try CustomHarnessConfig(executable: value) }
    }
    for flag in [
      "--dangerously-skip-permissions", "--dangerously-bypass-approvals-and-sandbox", "x\0",
    ] {
      #expect(throws: ErrorCode.invalid) { try CustomHarnessConfig(executable: path, args: [flag]) }
    }
    for kind in HarnessKind.allCases {
      let fake = FakeLauncher()
      var cfg = try config(kind)
      cfg.t3Path = link.path
      cfg.harnessPath = link.path
      cfg.customHarness = nil
      let runner = MultiHarnessRunner(config: cfg, launcher: fake)
      await #expect(throws: (any Error).self) {
        try await runner.dispatch(
          start(kind), input: yes, context: .init([demo]), kill: KillSwitch())
      }
      let bad = Project("bad", "/etc")
      let invalid = PendingAction(.t3Start(.init(bad, .neon, "hello")), harnessKind: kind, origin: .pushToTalk)
      await #expect(throws: ErrorCode.t3ProjectUnknown) {
        try await runner.dispatch(invalid, input: yes, context: .init([bad]), kill: KillSwitch())
      }
      #expect(await fake.count == 0)
    }
  }
}

extension HarnessTests {
  @Test func localWorkingDirectory() async throws {
    let dir = root.appending(path: "Sources").resolvingSymlinksInPath()
    let result = try await LocalLauncher().run(
      executable: URL(filePath: "/bin/pwd"),
      args: [], stdin: nil, env: [:], timeout: .seconds(5), cwd: dir)
    #expect(result.code == 0)
    #expect(String(decoding: result.stdout, as: UTF8.self) == dir.path + "\n")
  }

  @Test func malformedReceiptCannotReplay() async throws {
    let fake = FakeLauncher([.init(0, Data("{}".utf8))])
    let runner = MultiHarnessRunner(config: try config(.custom), launcher: fake)
    let action = start(.custom)
    for code in [ErrorCode.invalid, .denied] {
      await #expect(throws: code) {
        try await runner.dispatch(action, input: yes, context: .init([demo]), kill: KillSwitch())
      }
    }
    #expect(await fake.count == 1)
  }

  @Test func invalidSessionIDNeverReachesArguments() async throws {
    let output = #"{"session_id":"--help","result":"Done."}"#
    let fake = FakeLauncher([.init(0, Data(output.utf8))])
    let runner = MultiHarnessRunner(config: try config(.claudeCode), launcher: fake)
    await #expect(throws: ErrorCode.invalid) {
      try await runner.dispatch(
        start(.claudeCode), input: yes, context: .init([demo]), kill: KillSwitch())
    }
    #expect(try await runner.list(demo).isEmpty)
    #expect(await fake.count == 1)
  }
}
