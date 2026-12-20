import AVFoundation
import Foundation
import Testing

@testable import JarvisAudio
@testable import JarvisCore

struct AudioReducerTests {
  @Test func manualPauseStopsAndRestartsTheMic() {
    let (paused, stop) = reduce(.listening, .muteToggled, now: .now, config: AudioConfig())
    #expect(paused == .muted(.manual))
    #expect(paused.isMuted)
    #expect(stop.contains(.stopEngine))
    #expect(paused.listeningActionTitle == "Resume listening (⌥M)")
    let (ready, restart) = reduce(paused, .muteToggled, now: .now, config: AudioConfig())
    #expect(ready == .listening)
    #expect(!ready.isMuted)
    #expect(restart == [.startEngine])
    for state in [ready, .muted(.studioManual), .muted(.studioAuto(.abletonInput)),
      .muted(.permissionMissing)] {
      #expect(state.listeningActionTitle == "Pause listening (⌥M)")
    }
  }

  @Test func reopenPrioritizesPendingActionsAndActiveTurns() {
    for state: AudioState in [.listening, .muted(.manual), .muted(.studioManual),
      .muted(.permissionMissing)] {
      #expect(!state.shouldReopenHUD(hasPendingAction: false))
      #expect(state.shouldReopenHUD(hasPendingAction: true))
    }
    for state: AudioState in [.capturing(.wake, turn: 1), .thinking(turn: 1), .acting(turn: 1),
      .speaking(turn: 1, followUpAfter: true), .followUp(deadline: .now),
      .confirming(UUID(), deadline: .now)] {
      #expect(state.shouldReopenHUD(hasPendingAction: false))
    }
  }

  @Test func transitions() {
    let t = Instant.now
    let s = AudioState.speaking(turn: 1, followUpAfter: true)
    var c = AudioConfig()
    c.pttStart = t
    c.readbackEnd = t
    func run(_ state: AudioState, _ event: AudioEvent, _ ms: Int = 0) -> (AudioState, [AudioEffect])
    { reduce(state, event, now: t.advanced(by: .milliseconds(ms)), config: c) }
    for b: BargeSource in [.voice, .hotkey, .escape] {
      let r = run(s, .bargeIn(b))
      #expect(r.1.first == .stopSpeechNow)
      #expect(r.0 != s)
    }
    #expect(
      run(s, .muteToggled).1 == [.stopSpeechNow, .stopRecognition, .stopEngine, .disarmEscape])
    #expect(run(s, .studioChanged(.abletonInput)).0 == .muted(.studioAuto(.abletonInput)))
    let f = run(s, .ttsFinished)
    #expect(f.0 == .followUp(deadline: t.advanced(by: .seconds(20))))
    #expect(run(f.0, .vadStart).0 == .capturing(.followUp, turn: 1))
    #expect(run(f.0, .tick(t.advanced(by: .seconds(20)))).0 == .listening)
    let p = run(.listening, .pttDown)
    #expect(p.1.contains(.armEscape))
    #expect(run(p.0, .pttUp, 301).1 == [.stopRecognition])
    let tap = run(p.0, .pttUp, 299)
    #expect(tap.1.isEmpty)
    #expect(run(tap.0, .vadEnd).1 == [.stopRecognition])
    let q = run(s, .pendingCreated(UUID(), deadline: t.advanced(by: .seconds(12)))).0
    for e: AudioEvent in [.escape, .tick(t.advanced(by: .seconds(12)))] {
      #expect(run(q, e).1.contains(.resolvePending(confirm: false)))
    }
    for i in [149, 150] {
      let r = run(q, .transcriptFinal("yes", audioStart: t.advanced(by: .milliseconds(i))), 200)
      #expect(r.1.contains(.resolvePending(confirm: true)) == (i == 150))
    }
    for state in [
      s, q, p.0, f.0, .acting(turn: 1), .muted(.manual), .listening, .thinking(turn: 1),
    ] {
      #expect(
        run(state, .doubleEscape).1 == [
          .engageKillSwitch, .stopSpeechNow, .resolvePending(confirm: false), .disarmEscape,
        ])
    }
  }
}
struct WakeMatcherTests {
  @Test func tokens() {
    let m = WakeMatcher()
    for word in [
      "Jarvis.", "Jervis", "jarvus", "hey jarvis", "hi jarvis", "ok jarvis", "okay jarvis",
      "yo jarvis", "jarvis wake up", "hey jarvis wake up", "wake up jarvis",
    ] {
      #expect(m.match(word)?.remainder == nil)
      if !word.contains("wake up") {
        #expect(m.match(word + " open blender")?.remainder == "open blender")
      }
    }
    for word in ["ask jarvis later", "jar of this", "harvest", "service"] {
      #expect(m.match(word) == nil)
    }
    var b = WakeBudget()
    for _ in 0..<40 {
      let ok = b.admit(.now)
      #expect(ok)
    }
    let ok = b.admit(.now)
    #expect(!ok)
  }
}
struct EnergyVADTests {
  @Test func timeQuestionsShareTheExactLocalPhrases() {
    let wake = AudioState.capturing(.wake, turn: 1)
    for phrase in ["what time is it", "what's the time", "what time is it right now", "tell me the time"] {
      for text in [phrase, "Hey Jarvis, " + phrase + "?"] {
        #expect(RecognitionPolicy.isTimeQuestion(text))
        #expect(RecognitionPolicy.captureHangMs(text, state: wake) == 1000)
        #expect(RecognitionPolicy.captureHangMs(text, state: .capturing(.pushToTalk(hold: true), turn: 1)) == 2200)
      }
    }
    for text in ["what time is it in Tokyo", "tell me the time tomorrow", "ask it what time is it"] {
      #expect(!RecognitionPolicy.isTimeQuestion(text))
      #expect(RecognitionPolicy.captureHangMs(text, state: wake) == 2200)
    }
  }

  @Test func fastCaptureOnlyForCompleteLocalCommands() {
    let wake = AudioState.capturing(.wake, turn: 1)
    for text in ["Hey Jarvis, what's waiting?", "mute", "repeat", "Jarvis, please say that again",
      "go quiet", "what's my spend", "which threads are working"] {
      for state in [wake, .capturing(.followUp, turn: 2), .capturing(.pushToTalk(hold: false), turn: 3)] {
        #expect(RecognitionPolicy.captureHangMs(text, state: state) == 1000)
      }
    }
    for text in ["", "Hey Jarvis", "yes", "confirm", "cancel", "stop", "scroll down", "scroll down a lot",
      "open Mail", "open example.com", "open the downloads folder", "read the blue thread",
      "read the second one", "repeat after me", "what's waiting for the bus", "tell it to mute",
      "start a task", "what do you think", "click repeat", "git status"] {
      #expect(RecognitionPolicy.captureHangMs(text, state: wake) == 2200)
    }
    for state: AudioState in [.capturing(.pushToTalk(hold: true), turn: 4), .listening,
      .confirming(UUID(), deadline: .now)] {
      #expect(RecognitionPolicy.captureHangMs("repeat", state: state) == 2200)
    }
  }

  @Test func commandSilenceTracksSpeechAndRevisedPartials() {
    var vad = EnergyVAD()
    var hang = RecognitionPolicy.captureHangMs("repeat", state: .capturing(.wake, turn: 1))
    func feed(_ sample: Float) -> AudioEvent? {
      [sample].withUnsafeBufferPointer { vad.feed($0, hang: hang, capturing: true) }
    }
    for _ in 0..<3 { _ = feed(0.1) }
    for _ in 0..<49 { #expect(feed(0) == nil) }
    for _ in 0..<90 { #expect(feed(0.1) == nil) }
    for _ in 0..<49 { #expect(feed(0) == nil) }
    #expect(feed(0) == .vadEnd)

    for _ in 0..<3 { _ = feed(0.1) }
    for _ in 0..<40 { #expect(feed(0) == nil) }
    hang = RecognitionPolicy.captureHangMs("repeat after me", state: .capturing(.wake, turn: 1))
    for _ in 0..<69 { #expect(feed(0) == nil) }
    #expect(feed(0) == .vadEnd)
  }

  @Test func tone() {
    var v = EnergyVAD()
    func feed(_ x: [Float]) -> AudioEvent? { x.withUnsafeBufferPointer { v.feed($0, hang: 600) } }
    let quiet = [Float](repeating: 0, count: 320)
    for _ in 0..<40 {
      #expect(feed((0..<320).map { _ in Float.random(in: -0.002...0.002) }) == nil)
    }
    #expect(v.floor < 0.003)
    let tone = (0..<320).map { Float(sin(Double($0) * 300 * 2 * Double.pi / 16000)) }
    for i in 1...3 { #expect(feed(tone) == (i == 3 ? .vadStart : nil)) }
    for i in 1...30 { #expect(feed(quiet) == (i == 30 ? .vadEnd : nil)) }
  }

  @Test func continuousMusicDoesNotPushFloorAboveSpeech() {
    var v = EnergyVAD()
    func feed(_ x: [Float]) -> AudioEvent? { x.withUnsafeBufferPointer { v.feed($0, hang: 750) } }
    // Simulate ~40 seconds of continuous fingerpicked acoustic guitar around RMS 0.04.
    let guitar = (0..<320).map { Float(0.056 * sin(Double($0) * 220 * 2 * Double.pi / 16000)) }
    for _ in 0..<2000 { _ = feed(guitar) }
    #expect(v.floor <= 0.012)
    // Quiet gap to reset speaking, then a normal speech burst (~0.05 RMS) must still trigger vadStart.
    let quiet = [Float](repeating: 0, count: 320)
    for _ in 0..<50 { _ = feed(quiet) }
    let speech = (0..<320).map { Float(0.07 * sin(Double($0) * 300 * 2 * Double.pi / 16000)) }
    var triggered = false
    for _ in 0..<5 { if feed(speech) == .vadStart { triggered = true } }
    #expect(triggered)
  }
}
struct RingBufferTests {
  @Test func wrap() {
    var b = RingBuffer(capacity: 32000, repeating: 0)
    for i in 0..<70000 { b.append(i) }
    #expect(b.count == 32000)
    #expect(b.capacity == 32000)
    #expect(b.last(6400) == Array(63600..<70000))
    var bulk = RingBuffer(capacity: 32000, repeating: 0)
    let all = Array(0..<70000)
    for offset in stride(from: 0, to: 70000, by: 320) {
      Array(all[offset..<min(offset + 320, 70000)]).withUnsafeBufferPointer {
        bulk.append(contentsOf: $0)
      }
    }
    #expect(bulk.count == 32000)
    #expect(bulk.last(6400) == Array(63600..<70000))
  }
}
struct SentenceChunkerTests {
  @Test func cumulative() {
    var c = SentenceChunker()
    #expect(c.snapshot("Hi there.") == ["Hi there."])
    #expect(
      c.snapshot("Hi there. Dr. A. Smith uses Opus 5.5 and macOS 27.3.") == [
        "Dr. A. Smith uses Opus 5.5 and macOS 27.3."
      ])
    #expect(TextCleaner.clean("**see** https://example.org") == "see link")
    let a = c.delta(String(repeating: "x", count: 300)) + c.finish()
    #expect(a.map(\.count) == [140, 140, 20])
  }
}
struct Tier0ParserTests {
  @Test func conversationalLaunches() {
    for prefix in ["All right,", "Alright", "OK", "Okay", "Now", "So", "So, okay, now"] {
      #expect(parseTier0(prefix + " can you open Ableton?") == .command(.openApp("ableton")))
    }
    #expect(parseTier0("Can you please open up Ableton Live") == .command(.openApp("ableton live")))
    #expect(parseTier0("Open up Logic Pro") == .command(.openApp("logic pro")))
    #expect(parseTier0("Please open up") == .passThrough("Please open up"))
    #expect(parseTier0("Please open Voice Memos") == .command(.openApp("voice memos")))
    let request = "Okay, open Mail and click Send"
    #expect(parseTier0(request) == .passThrough(request))
  }

  @Test func appNameResolution() {
    let voice = URL(filePath: "/apps/VoiceMemos.app")
    let other = URL(filePath: "/apps/Voice Memos.app")
    for name in ["Voice Memos", "Face Time", "Text Edit"] {
      let key = TextCleaner.normalize(name).replacingOccurrences(of: " ", with: "")
      #expect(AppResolver.resolve(name, in: [key: voice], controlled: true) == voice)
    }
    var apps = ["voicememos": voice, "voice memos": other]
    #expect(AppResolver.resolve("Voice-Memos", in: apps) == other)
    #expect(AppResolver.resolve("VoiceMemos", in: apps) == voice)
    #expect(AppResolver.resolve("Voice Me Mos", in: apps) == nil)
    #expect(AppResolver.resolve("Memos", in: apps) == nil)
    apps["voice memos"] = voice
    #expect(AppResolver.resolve("Memos", in: apps) == voice)
    #expect(AppResolver.resolve("Memos", in: apps, controlled: true) == nil)
    #expect(AppResolver.resolve("...", in: apps) == nil)

    let live11 = URL(filePath: "/Applications/Ableton Live 11 Standard.app")
    let live12 = URL(filePath: "/Applications/Ableton Live 12 Suite.app")
    let logic = URL(filePath: "/Applications/Logic Pro.app")
    let fl = URL(filePath: "/Applications/FL Studio 2024.app")
    let proTools = URL(filePath: "/Applications/Pro Tools.app")
    let garage = URL(filePath: "/Applications/GarageBand.app")
    let dawApps = [
      "ableton live 11 standard": live11, "ableton": live11, "ableton live": live11,
      "logic pro": logic, "logic": logic,
      "fl studio 2024": fl, "fl studio": fl,
      "pro tools": proTools,
      "garageband": garage, "garage band": garage,
    ]
    #expect(AppResolver.resolve("Ableton Live Suite", in: dawApps) == live11)
    #expect(AppResolver.resolve("Ableton Live 11 Suite", in: dawApps) == live11)
    #expect(AppResolver.resolve("Ableton Live 11 Suite", in: dawApps, controlled: true) == nil)
    #expect(AppResolver.resolve("Logic Pro X", in: dawApps) == logic)
    #expect(AppResolver.resolve("FL Studio 21", in: dawApps) == fl)
    #expect(AppResolver.resolve("Pro Tools Ultimate", in: dawApps) == proTools)
    #expect(AppResolver.resolve("Garage Band", in: dawApps) == garage)

    let twoLives = ["ableton live 11 standard": live11, "ableton live 12 suite": live12]
    #expect(AppResolver.resolve("Ableton Live Suite", in: twoLives) == nil)
    #expect(AppResolver.resolve("Ableton Live 11 Suite", in: twoLives) == live11)
    let compactConflict = [
      "protools": proTools, "pro tools": other, "pro to ols studio": live11,
    ]
    #expect(AppResolver.resolve("Pro-Tools", in: compactConflict) == other)
    #expect(AppResolver.resolve("Pro To Ols", in: compactConflict) == nil)
    #expect(AppResolver.resolve("Pro To Ols 11", in: compactConflict) == nil)

    // Short filler words never match substrings like "audio midi setup".
    let midi = URL(filePath: "/System/Applications/Utilities/Audio MIDI Setup.app")
    #expect(AppResolver.resolve("up", in: ["audio midi setup": midi]) == nil)
    #expect(AppResolver.resolve("set", in: ["audio midi setup": midi]) == nil)
    // Speech mishearings (e.g. "Mableton" / "Appleton") resolve locally for voice launches only.
    #expect(AppResolver.resolve("Mableton", in: dawApps) == live11)
    #expect(AppResolver.resolve("Appleton", in: dawApps) == live11)
    #expect(AppResolver.resolve("Mableton live 11", in: dawApps) == live11)
    #expect(AppResolver.resolve("Appleton live 11", in: dawApps) == live11)
    #expect(AppResolver.resolve("Mableton", in: dawApps, controlled: true) == nil)
    #expect(AppResolver.resolve("Mableton", in: twoLives) == nil)
    // Unrelated close-spelling app names must never hijack another installed app.
    let mail = URL(filePath: "/System/Applications/Mail.app")
    let motion = URL(filePath: "/Applications/Motion.app")
    #expect(AppResolver.resolve("Gmail", in: ["email": mail, "mail": mail]) == nil)
    #expect(AppResolver.resolve("Notion", in: ["motion": motion]) == nil)
  }

  @Test func threadRequestsBypassLaunches() {
    for request in [
      "pull up the recent handoff from T3", "pull up a new T3 thread", "open my sessions",
      "launch the latest task", "open T three status", "pull up T 3", "open last started",
      "open the report we discussed yesterday", "show the recent handoff",
    ] {
      #expect(parseTier0(request) == .passThrough(request))
    }
    let folder = "files from the summer trip"
    let custom = [folder: "Trips"]
    for request in ["show " + folder, "open " + folder + " folder"] {
      #expect(parseTier0(request, customFolders: custom) == .command(.openFolder(folder)))
    }
    #expect(parseTier0("pull up T3 Code") == .command(.openApp("t3 code")))
    #expect(parseTier0("open Chrome") == .command(.openApp("chrome")))
    #expect(parseTier0("open TextEdit") == .command(.openApp("textedit")))
    #expect(parseTier0("open Downloads folder") == .command(.openFolder("downloads")))
    #expect(parseTier0("launch News") == .command(.openApp("news")))
  }

  @Test func websiteNavigationValidationAndParsing() {
    #expect(
      parseTier0("Can you go to gmail.com?")
        == .command(.openURL("https://gmail.com", browser: nil)))
    #expect(
      parseTier0("Hey Jarvis, go to gmail dot com")
        == .command(.openURL("https://gmail.com", browser: nil)))
    #expect(
      parseTier0("Open up Google Chrome and go to my Gmail")
        == .command(.openURL("https://mail.google.com", browser: "google chrome")))
    #expect(
      parseTier0("Open Safari and go to github.com/Owner/Repo/blob/main/README.md")
        == .command(.openURL("https://github.com/Owner/Repo/blob/main/README.md", browser: "safari")))
    // Preserve domain punctuation and path casing across the wake-word stripping path used by Orchestrator.
    let wakeSpeech = "Hey Jarvis, go to github.com/Owner/Repo/blob/main/README.md"
    #expect(WakeMatcher().match(wakeSpeech)?.remainder != nil)
    let stripped = WakeMatcher.stripPrefix(wakeSpeech)
    #expect(stripped == "go to github.com/Owner/Repo/blob/main/README.md")
    #expect(
      parseTier0(stripped)
        == .command(.openURL("https://github.com/Owner/Repo/blob/main/README.md", browser: nil)))
    #expect(
      parseTier0(WakeMatcher.stripPrefix("Hey, Jarvis: go to gmail.com"))
        == .command(.openURL("https://gmail.com", browser: nil)))
    #expect(
      parseTier0("go to youtube")
        == .command(.openURL("https://youtube.com", browser: nil)))
    #expect(
      parseTier0("open github.com")
        == .command(.openURL("https://github.com", browser: nil)))
    // Bare app names without a dot still route to app launch or Brain, not URL navigation.
    #expect(parseTier0("open GitHub") == .command(.openApp("github")))
    #expect(parseTier0("open Gmail") == .command(.openApp("gmail")))
    #expect(
      parseTier0("open Launchpad and click Atlas")
        == .passThrough("open Launchpad and click Atlas"))
    let preview = "can you go to the most recent preview page listed in that thread"
    #expect(parseTier0(preview) == .passThrough(preview))
    for bad in [
      "http://gmail.com", "file:///etc/passwd", "javascript:alert(1)",
      "https://user:pass@gmail.com", "https://gmail.com:8443", "https://gmail.com?q=1",
      "https://gmail.com#frag", "https://gmail.com/../etc", "localhost", "127.0.0.1",
      "router.local", "host.internal", "notadomain",
    ] {
      #expect(URLResolver.validate(bad) == nil)
    }
    #expect(URLResolver.validate("https://docs.google.com/document")?.absoluteString == "https://docs.google.com/document")
  }

  @Test func table() {
    let table: [(String, Command)] = [
      ("stop|stop talking|shut up|that's enough", .stop), ("go quiet|be quiet", .goQuiet),
      ("mute|stop listening", .mute), ("repeat|say that again|what did you say", .repeatLast),
      ("studio mode on|recording mode on", .studio(on: true)),
      ("studio mode off|recording mode off", .studio(on: false)),
      ("open blender|launch blender|can you open blender|pull up blender", .openApp("blender")),
      ("can you open my email|open email", .openApp("email")),
      ("can you open Claude", .openApp("claude")),
      (
        "what's the most recent one that's working|what's the two that are working",
        .t3Status(.working)
      ),
      ("open the downloads folder|show downloads", .openFolder("downloads")),
      ("page up|scroll up a lot", .scroll(.up, amount: 15)),
      ("scroll down", .scroll(.down, amount: 4)), ("next tab", .tab(.next)),
      ("previous tab", .tab(.previous)), ("new tab", .tab(.new)),
      ("close window|close tab", .tab(.close)), ("zoom in", .zoom(in: true)),
      ("zoom out", .zoom(in: false)), ("what's waiting on me", .t3Status(.waiting)),
      ("t3 status", .t3Status(.all)), ("what's working|what's running", .t3Status(.working)),
      ("anything finished", .t3Status(.finished)),
      ("read the question|read question", .readWaitingQuestion(index: nil)),
      ("read the second one", .readWaitingQuestion(index: 1)),
      ("computer use off|stop computer use", .computerUse(nil)),
    ]
    for (words, cmd) in table {
      for w in words.components(separatedBy: "|") {
        for prefix in ["", "Jarvis, please "] { #expect(parseTier0(prefix + w) == .command(cmd)) }
      }
    }
    for w in ["confirm", "yes", "cancel", "no"] { #expect(parseTier0(w) == .passThrough(w)) }
    let duration = ContinuousClock().measure {
      for _ in 0..<1000 { _ = parseTier0("Jarvis what's running") }
    }
    #expect(duration < .milliseconds(200))
  }
}

struct VoiceRecoveryTests {
  @Test func captureFallbackDoesNotConfirm() {
    for trigger: CaptureTrigger in [
      .wake, .pushToTalk(hold: false), .pushToTalk(hold: true), .followUp,
    ] {
      let state = AudioState.capturing(trigger, turn: 1)
      #expect(state.transcript(final: nil, partial: " Hey Jarvis ") == "Hey Jarvis")
      #expect(state.transcript(final: " ", partial: "T3 status") == "T3 status")
      #expect(state.transcript(final: "stop talking", partial: "stop") == "stop talking")
      #expect(state.transcript(final: nil, partial: " ") == nil)
    }
    let pending = AudioState.confirming(UUID(), deadline: .now)
    #expect(pending.transcript(final: nil, partial: "yes") == nil)
    #expect(pending.transcript(final: "", partial: "send it") == nil)
    #expect(AudioState.listening.transcript(final: nil, partial: "open Mail") == nil)
  }

  @Test func echoTailAndRepeatedChunks() {
    var gate = EchoGate()
    let t = Instant.now
    #expect(gate.accepts(t))
    gate.begin()
    #expect(!gate.accepts(t))
    gate.end(at: t)
    #expect(!gate.accepts(t.advanced(by: .milliseconds(249))))
    #expect(gate.accepts(t.advanced(by: .milliseconds(250))))
    gate.begin()
    #expect(!gate.accepts(t.advanced(by: .seconds(1))))
    // Push-to-talk opens the gate immediately during playback or the 250 ms echo tail.
    gate.end(at: t.advanced(by: .seconds(1)))
    #expect(!gate.accepts(t.advanced(by: .milliseconds(1050))))
    gate.open()
    #expect(gate.accepts(t.advanced(by: .milliseconds(1050))))
    gate.begin()
    gate.open()
    #expect(gate.accepts(t.advanced(by: .milliseconds(1050))))
  }

  @Test func statusQuestionsAndRepeatedSnapshots() {
    for text in [
      "What's waiting on me in T3?", "Hey Jarvis what is waiting on me in T 3",
      "what’s waiting on me in T three",
    ] {
      #expect(parseTier0(text) == .command(.t3Status(.waiting)))
    }
    var chunks = SentenceChunker()
    #expect(chunks.snapshot("Here I am. I") == ["Here I am."])
    #expect(chunks.snapshot("Here I am. I can hear you.") == ["I can hear you."])
    #expect(chunks.snapshot("Here I am. I can hear you.").isEmpty)
    #expect(chunks.finish().isEmpty)
  }
}

@MainActor
struct HybridSpeechTests {
  @Test func fallbackAndPrivacy() async throws {
    let system = FakeSpeech()
    var sent = [String]()
    var starts = [UInt32]()
    var ends = [UInt32]()
    let sink = HybridSpeechSink(
      system: system, play: { _, _ in Issue.record("Unexpected playback") }
    ) {
      text, voice in
      sent.append(text)
      #expect(voice == "Puck")
      throw URLError(.notConnectedToInternet)
    }
    sink.onStarted = { starts.append($0) }
    sink.onFinished = { ends.append($0) }
    sink.voiceEngine = .gemini
    sink.geminiVoice = "Puck"
    sink.enqueue("Hello", turn: 12)
    for _ in 0..<100 where !system.isSpeaking { await Task.yield() }
    #expect(system.isSpeaking && starts == [12])
    sink.enqueue("Private", turn: 12, localOnly: true)
    #expect(sent == ["Hello"] && starts == [12])
    system.isSpeaking = false
    system.onFinished?(12)
    #expect(ends == [12] && !sink.isSpeaking)
  }

  @Test func cancellation() async throws {
    let system = FakeSpeech()
    var calls = 0
    var cancelled = 0
    let sink = HybridSpeechSink(system: system, play: { _, _ in Issue.record("Late audio") }) {
      _, _ in
      calls += 1
      do { try await Task.sleep(for: .seconds(60)) } catch {
        cancelled += 1
        throw error
      }
      return (Data(), 24000)
    }
    sink.voiceEngine = .gemini
    sink.enqueue("First", turn: 1)
    sink.enqueue("Queued", turn: 1)
    sink.enqueue("Third", turn: 1)
    sink.enqueue("Fourth", turn: 1)
    for _ in 0..<100 where calls < 3 { await Task.yield() }
    #expect(calls == 3 && sink.isSpeaking)
    let start = Instant.now
    sink.stopNow()
    #expect(start.duration(to: .now) < .milliseconds(50))
    #expect(!sink.isSpeaking)
    for _ in 0..<100 where cancelled < 3 { await Task.yield() }
    #expect(cancelled == 3 && calls == 3 && !system.isSpeaking)
  }

  @Test func orderedPlayback() async throws {
    let system = FakeSpeech()
    var sent = [String]()
    var starts = [UInt32]()
    var ends = [UInt32]()
    let (stream, events) = AsyncStream<UInt32>.makeStream()
    let sink = HybridSpeechSink(
      system: system,
      play: { buffer, turn in
        #expect(buffer.format.sampleRate == 44100)
        system.isSpeaking = true
        system.onStarted?(turn)
        events.yield(turn)
      }
    ) { text, _ in
      sent.append(text)
      return (Data(repeating: 16, count: 4800), 24000)
    }
    sink.voiceEngine = .gemini
    sink.onStarted = { starts.append($0) }
    sink.onFinished = { ends.append($0) }
    sink.enqueue("First", turn: 9)
    sink.enqueue("Second", turn: 9)
    let timeout = Task {
      try await Task.sleep(for: .seconds(2))
      events.finish()
    }
    defer { timeout.cancel() }
    var received = [UInt32]()
    for await turn in stream {
      received.append(turn)
      if received.count == 2 { break }
    }
    #expect(received == [9, 9] && sent == ["First", "Second"])
    #expect(starts == [9] && ends.isEmpty)
    system.isSpeaking = false
    system.onFinished?(9)
    #expect(ends == [9] && !sink.isSpeaking)
  }

  @Test func conversion() throws {
    let pcm = Data(repeating: 32, count: 4800)
    let buffer = try #require(HybridSpeechSink.convert(pcm, rate: 24000))
    #expect(buffer.format.commonFormat == .pcmFormatFloat32)
    #expect(buffer.format.channelCount == 1 && buffer.format.sampleRate == 44100)
    #expect(abs(Int(buffer.frameLength) - 4410) <= 1)
    #expect(buffer.floatChannelData![0][100] > 0.2)
    #expect(HybridSpeechSink.convert(Data([1]), rate: 24000) == nil)
  }
}

extension HybridSpeechTests {
  @Test func outOfOrderPrefetch() async throws {
    let system = FakeSpeech()
    var order = [UInt32]()
    var release: CheckedContinuation<Void, Never>?
    var completed = [String]()
    let sink = HybridSpeechSink(system: system, play: { _, turn in order.append(turn) }) {
      text, _ in
      if text == "First" { await withCheckedContinuation { release = $0 } }
      completed.append(text)
      return (Data(repeating: 16, count: 4800), 24000)
    }
    sink.voiceEngine = .gemini
    sink.enqueue("First", turn: 1)
    sink.enqueue("Second", turn: 2)
    sink.enqueue("Third", turn: 3)
    for _ in 0..<100 where completed.count < 2 || release == nil { await Task.yield() }
    #expect(completed.sorted() == ["Second", "Third"] && order.isEmpty)
    release?.resume()
    for _ in 0..<200 where order.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(order == [1, 2, 3])
  }

  @Test func adaptiveBargeIn() {
    var detector = BargeInDetector()
    func frame(_ level: Float) -> Bool {
      Array(repeating: level, count: 320).withUnsafeBufferPointer { detector.feed($0) }
    }
    for _ in 0..<8 { #expect(!frame(0.025)) }
    for _ in 0..<20 { #expect(!frame(0.11)) }
    // Brief phone beep (~220 ms / 11 frames) must not interrupt Jarvis.
    for _ in 0..<11 { #expect(!frame(0.4)) }
    #expect(!frame(0.02))
    // Sustained speech (360 ms / 18 frames) clearly above bleed interrupts.
    for _ in 0..<17 { #expect(!frame(0.25)) }
    #expect(frame(0.25))
    detector = BargeInDetector()
    for _ in 0..<20 { #expect(!frame(0.005)) }
    for _ in 0..<20 { #expect(!frame(0.06)) }
    for _ in 0..<17 { #expect(!frame(0.10)) }
    #expect(frame(0.10))
  }
}

extension HybridSpeechTests {
  @Test func cancelledProviderCannotPlayIntoNextTurn() async throws {
    let system = FakeSpeech()
    var release: CheckedContinuation<Void, Never>?
    var playback = [UInt32]()
    let sink = HybridSpeechSink(system: system, play: { _, turn in playback.append(turn) }) {
      text, _ in
      if text == "Old" { await withCheckedContinuation { release = $0 } }
      return (Data(repeating: 16, count: 4800), 24000)
    }
    sink.voiceEngine = .gemini
    sink.enqueue("Old", turn: 1)
    for _ in 0..<100 where release == nil { await Task.yield() }
    let late = try #require(release)
    sink.stopNow()
    sink.enqueue("New", turn: 2)
    late.resume()
    for _ in 0..<200 where playback.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(playback == [2] && !system.isSpeaking && !sink.isSpeaking)
  }
}

extension VoiceRecoveryTests {
  @Test func confirmationStartsWithoutAnotherVoiceEdge() {
    let end = Instant.now
    let pending = AudioState.confirming(UUID(), deadline: end.advanced(by: .seconds(12)))
    var config = AudioConfig()
    config.readbackEnd = end
    func start(_ state: AudioState, _ started: Instant? = nil) -> Bool {
      RecognitionPolicy.canStartConfirmation(turn: 1, readback: end, config: config,
        state: state, started: started)
    }
    #expect(RecognitionPolicy.confirmationDelayMs == 180)
    #expect(RecognitionPolicy.confirmationQuiet == .milliseconds(700))
    #expect(start(pending))
    #expect(!start(pending, end.advanced(by: .milliseconds(155))))
    #expect(!start(.listening))
    config.readbackEnd = nil
    #expect(!start(pending))
    config.readbackEnd = end.advanced(by: .seconds(1))
    #expect(!start(pending))
    config.readbackEnd = end
    config.turn = 2
    #expect(!start(pending))
  }

  @Test func onlyRenewEmptyConfirmationDuringContinuousSound() {
    let start = Instant.now
    func renew(_ ms: Int, _ partial: String = "", active: Bool = true, sound: Int = 0) -> Bool {
      RecognitionPolicy.renewConfirmation(start: start, sound: start.advanced(by: .milliseconds(sound)),
        now: start.advanced(by: .milliseconds(ms)), partial: partial, vadActive: active)
    }
    // Someone who answers late has only just begun. Starting over would cut "go ahead" to "ahead".
    #expect(!renew(3500, sound: 3400))
    #expect(!renew(11000, sound: 8000))
    #expect(renew(11500, sound: 8000))
    // Words are never cut at a fixed time, however late or long the answer is.
    for ms in [12_000, 13_000, 59_000] {
      for active in [true, false] { #expect(!renew(ms, "yes", active: active, sound: 11_800)) }
    }
    // Long quiet starts over too, so a soft voice is still heard near the end of a long wait.
    #expect(!renew(11_900, active: false) && renew(12_000, active: false))
    #expect(!renew(3499))
    #expect(renew(3500))
    #expect(!renew(4000, "yes"))
    #expect(!renew(4000, active: false))
  }

  @Test func dictationCanPauseAndContinuePastNoiseReset() {
    #expect(RecognitionPolicy.captureLimit == .seconds(30))
    #expect(RecognitionPolicy.partialTimeout() == .milliseconds(2200))
    #expect(RecognitionPolicy.partialTimeout(bareWake: true) == .milliseconds(1800))
    var vad = EnergyVAD()
    func feed(_ sample: Float) -> AudioEvent? {
      [sample].withUnsafeBufferPointer { vad.feed($0, hang: 1100, capturing: true) }
    }
    for _ in 0..<3 { _ = feed(0.1) }
    for _ in 0..<650 { #expect(feed(0.1) == nil) }
    for _ in 0..<90 { #expect(feed(0) == nil) }
    #expect(feed(0.1) == nil)
    for _ in 0..<109 { #expect(feed(0) == nil) }
    #expect(feed(0) == .vadEnd)
  }

  @Test func recognitionHintsAreBoundedAndLocal() {
    let projects = [Project("Demo", "/private", aliases: [" demo ", "T3", "  ", "Sky Lab"])]
      + (0..<70).map { Project("Page \($0)", "/private") }
    let hints = RecognitionPolicy.contextualStrings(projects)
    #expect(hints.count == 60 && Set(hints.map { $0.lowercased() }).count == 60)
    for hint in ["Jarvis", "Hey Jarvis", "Jarvis wake up", "Wake up Jarvis", "T3", "T3 Code",
      "Neon", "Codex", "Astra", "Claude", "Opus", "Sonnet", "Hydrogen", "handoff", "confirm",
      "cancel", "Demo", "Sky Lab"] {
      #expect(hints.contains(hint))
    }
    #expect(!hints.contains("/private") && !hints.contains(""))
  }
}

extension WakeMatcherTests {
  @Test func continuousSoundRollsOnlyWithinBudget() {
    let start = Instant.now, end = start.advanced(by: .milliseconds(3500))
    var budget = WakeBudget()
    let initial = budget.admit(start)
    #expect(initial)
    #expect(
      budget.window(
        start: start, now: start.advanced(by: .milliseconds(3499)), vadActive: true, partial: "talk"
      ) == .keep)
    #expect(budget.window(start: start, now: end, vadActive: false, partial: "talk") == .cancel)
    #expect(
      budget.window(start: start, now: end, vadActive: true, partial: "talk")
        == .restart(preRollMs: 400))
    for _ in 0..<38 {
      let admitted = budget.admit(end)
      #expect(admitted)
    }
    #expect(budget.window(start: start, now: end, vadActive: true, partial: "talk") == .cancel)
    #expect(WakeBudget.quietUntil(after: start, end: end) == nil)
    let stop = start.advanced(by: .seconds(4))
    #expect(WakeBudget.quietUntil(after: start, end: stop) == stop.advanced(by: .milliseconds(250)))
  }

  @Test func wakeAcrossSeamOrdinaryTalkMusicAndBudgetTimelines() {
    let t0 = Instant.now
    func at(_ ms: Int) -> Instant { t0.advanced(by: .milliseconds(ms)) }

    // 1. Wake across the seam during music: no 3.5 s seam when partial is empty;
    //    rolls at 8.0 s with 900 ms pre-roll so a wake onset across the seam stays intact.
    var musicBudget = WakeBudget()
    let musicInit = musicBudget.admit(t0)
    #expect(musicInit)
    var windowStart = t0
    var restarts = [(ms: Int, preRollMs: Int)]()
    for ms in stride(from: 250, through: 60000, by: 250) {
      let now = at(ms)
      switch musicBudget.window(start: windowStart, now: now, vadActive: true, partial: "") {
      case .keep: break
      case .restart(let preRoll):
        restarts.append((ms, preRoll))
        windowStart = now
      case .cancel:
        Issue.record("Music timeline should stay well inside 40/min budget")
      }
    }
    #expect(restarts.count == 7)
    #expect(restarts.first?.ms == 8000)
    #expect(restarts.allSatisfy { $0.preRollMs == 900 })

    // 2. Wake prefix ("hey", "wake up") right before the seam holds the window open through grace.
    var prefixBudget = WakeBudget()
    let prefixInit = prefixBudget.admit(t0)
    #expect(prefixInit)
    #expect(prefixBudget.window(start: t0, now: at(7750), vadActive: true, partial: "hey") == .keep)
    #expect(prefixBudget.window(start: t0, now: at(8000), vadActive: true, partial: "hey") == .keep)
    #expect(prefixBudget.window(start: t0, now: at(9000), vadActive: true, partial: "hey") == .keep)
    // Once 1500 ms grace expires without "Jarvis", rolls cleanly.
    #expect(
      prefixBudget.window(start: t0, now: at(9250), vadActive: true, partial: "hey")
        == .restart(preRollMs: 400))
    // If "hey" turns into non-wake "hey man" past 3.5 s, rolls immediately.
    var falsePrefix = WakeBudget()
    let falseInit = falsePrefix.admit(t0)
    #expect(falseInit)
    #expect(falsePrefix.window(start: t0, now: at(3250), vadActive: true, partial: "wake up") == .keep)
    #expect(falsePrefix.window(start: t0, now: at(3500), vadActive: true, partial: "wake up") == .keep)
    #expect(
      falsePrefix.window(start: t0, now: at(3750), vadActive: true, partial: "wake up early")
        == .restart(preRollMs: 400))

    // 3. Ordinary talk with a brief pause flushes stale non-wake words at >= 2.0 s after 500 ms quiet
    //    so a subsequent "Jarvis" lands at the start of a fresh window.
    var pauseTalk = WakeBudget()
    let pauseInit = pauseTalk.admit(t0)
    #expect(pauseInit)
    #expect(pauseTalk.window(start: t0, now: at(500), vadActive: true, partial: "check the") == .keep)
    #expect(pauseTalk.window(start: t0, now: at(1500), vadActive: true, partial: "check the mix") == .keep)
    #expect(pauseTalk.window(start: t0, now: at(1750), vadActive: true, partial: "check the mix") == .keep)
    #expect(
      pauseTalk.window(start: t0, now: at(2000), vadActive: true, partial: "check the mix")
        == .restart(preRollMs: 400))
    // Fresh window starts at 2000 ms; WakeMatcher still requires wake at the start.
    #expect(WakeMatcher().match("check the mix Jarvis") == nil)
    #expect(WakeMatcher().match("Jarvis open Blender")?.remainder == "open blender")

    // 4. Worst-case bursty talk (restarting every 2.0 s) still stays under the 40/min budget.
    var bursty = WakeBudget()
    let burstInit = bursty.admit(t0)
    #expect(burstInit)
    var burstStart = t0
    var burstRestarts = 0
    for ms in stride(from: 250, through: 60000, by: 250) {
      let now = at(ms)
      let age = burstStart.duration(to: now)
      let spoken = age < .milliseconds(1000) ? "talk \(ms)" : "talk done"
      switch bursty.window(start: burstStart, now: now, vadActive: true, partial: spoken) {
      case .keep: break
      case .restart(let preRoll):
        #expect(preRoll == 400)
        burstRestarts += 1
        burstStart = now
      case .cancel:
        Issue.record("Bursty talk should stay within 40/min budget")
      }
    }
    #expect(burstRestarts <= 30 && burstRestarts >= 25)
  }

  @Test func finalActionIgnoresCorrectedFalseWakesWithoutBreakingBargeInOrFollowUp() {
    // Wake-triggered capture requires the wake word in the final transcript.
    #expect(WakeBudget.finalAction(for: "Jarvis, open Chrome", requiresWake: true) == .route("open Chrome"))
    #expect(
      WakeBudget.finalAction(for: "Hey Jarvis, go to github.com/Owner/Repo", requiresWake: true)
        == .route("go to github.com/Owner/Repo"))
    #expect(WakeBudget.finalAction(for: "Jarvis", requiresWake: true) == .bareWake)
    #expect(WakeBudget.finalAction(for: "Hey Jarvis wake up", requiresWake: true) == .bareWake)

    // Corrected false-positive partials (room speech where partials already lost the wake word)
    // are silently ignored.
    for roomSpeech in [
      "Harvest is great", "Service the engine", "Jar of this", "Drivers are updated",
      "I told Jarvis to wait", "Uh harvest is great", "So Jarvis, open Chrome",
      "Well Jarvis, open Chrome", "And Jarvis, open Chrome",
    ] {
      #expect(
        WakeBudget.finalAction(for: roomSpeech, partial: roomSpeech, requiresWake: true) == .ignore)
    }

    // If the final alone revised "Jarvis" away while the last partial still matched the wake word,
    // rescue the stripped partial instead of dropping a real request.
    #expect(
      WakeBudget.finalAction(
        for: "Travis, what's waiting", partial: "Jarvis, what's waiting", requiresWake: true)
        == .route("what's waiting"))
    #expect(
      WakeBudget.finalAction(for: "Travis", partial: "Jarvis", requiresWake: true) == .bareWake)

    // A single retro-inserted hesitation word (uh/um/ah/oh) from pre-roll before wake still passes.
    #expect(
      WakeBudget.finalAction(for: "Uh, Jarvis, open Chrome", requiresWake: true)
        == .route("open Chrome"))
    #expect(WakeBudget.finalAction(for: "Um hey Jarvis", requiresWake: true) == .bareWake)

    // Voice barge-in, push-to-talk, and follow-up after bare "Jarvis" do not require the wake word.
    #expect(
      WakeBudget.finalAction(for: "open Chrome", partial: "open", requiresWake: false)
        == .route("open Chrome"))
    #expect(WakeBudget.finalAction(for: "stop talking", requiresWake: false) == .route("stop talking"))
    #expect(WakeBudget.finalAction(for: "Jarvis", requiresWake: false) == .bareWake)
    #expect(
      WakeBudget.finalAction(for: "Jarvis open Chrome", requiresWake: false)
        == .route("open Chrome"))
  }
}

struct MicChannelTests {
  private func mix(_ input: [[Float]], channel: Int) -> [Float] {
    let frames = input[0].count
    let pointers = input.map { samples -> UnsafeMutablePointer<Float> in
      let p = UnsafeMutablePointer<Float>.allocate(capacity: frames)
      p.initialize(from: samples, count: frames)
      return p
    }
    defer { pointers.forEach { $0.deallocate() } }
    var out = [Float](repeating: 9, count: frames)
    pointers.withUnsafeBufferPointer { source in
      out.withUnsafeMutableBufferPointer {
        ChannelMix.write(source.baseAddress!, channels: input.count, channel: channel,
          frames: frames, to: $0.baseAddress!)
      }
    }
    return out
  }

  @Test func theDefaultStillMixesTheFirstTwoChannels() {
    #expect(mix([[0.2, 0.5]], channel: 0) == [0.2, 0.5])
    #expect(mix([[0.25, 0.75], [0.5, 0.75]], channel: 0) == [0.75, 1])
    #expect(mix([[0.25], [0.5], [0.1]], channel: 0) == [0.75])
  }

  @Test func aChosenChannelIsUsedAlone() {
    let inputs: [[Float]] = [[0.1, 0.1], [0.2, 0.2], [0.3, 0.4], [0, 0]]
    #expect(mix(inputs, channel: 1) == [0.1, 0.1])
    #expect(mix(inputs, channel: 3) == [0.3, 0.4])
  }

  // Unplugging a large interface must not leave Jarvis deaf.
  @Test func aMissingChannelFallsBackToTheDefault() {
    #expect(mix([[0.25], [0.5]], channel: 7) == [0.75])
    #expect(mix([[0.25]], channel: 2) == [0.25])
  }

  @Test func savedChannelIsChecked() throws {
    func decode(_ json: String) throws -> Int {
      try JSONDecoder().decode(Config.self, from: Data(json.utf8)).micChannel
    }
    #expect(try decode("{}") == 0)
    #expect(try decode(#"{"micChannel":3}"#) == 3)
    for bad in ["-1", "65", "\"2\"", "1.5"] { #expect(try decode(#"{"micChannel":"# + bad + "}") == 0) }
  }
}

struct EngineRecoveryTests {
  @Test func stalledEngineAndStoppedEngineBackOffUntilFramesArrive() {
    let t0 = Instant.now
    func at(_ ms: Int) -> Instant { t0.advanced(by: .milliseconds(ms)) }
    var recovery = EngineRecovery()
    func check(
      _ state: AudioState = .listening, running: Bool = true, studio: Bool = false,
      lastFrame: Instant? = nil, startedAt: Instant? = nil, ms: Int
    ) -> Bool {
      recovery.shouldRestart(
        state: state, engineRunning: running, studioBlocked: studio,
        lastFrame: lastFrame, startedAt: startedAt, now: at(ms))
    }

    // Healthy engine delivering frames never restarts.
    #expect(!check(lastFrame: at(1000), startedAt: t0, ms: 3900))
    // No frames for 3 s triggers a restart.
    #expect(check(lastFrame: at(1000), startedAt: t0, ms: 4000))
    // Even if the restart "succeeds" (engineRunning == true, startedAt updated), backoff applies
    // and counts the successful restart until real frames arrive.
    #expect(!check(running: false, lastFrame: nil, startedAt: at(4000), ms: 4900))
    #expect(check(running: false, lastFrame: nil, startedAt: at(4000), ms: 5000))  // 1 s
    #expect(!check(running: false, lastFrame: nil, startedAt: at(5000), ms: 6900))
    #expect(check(running: false, lastFrame: nil, startedAt: at(5000), ms: 7000))  // 2 s
    #expect(!check(running: false, lastFrame: nil, startedAt: at(7000), ms: 10_900))
    #expect(check(running: false, lastFrame: nil, startedAt: at(7000), ms: 11_000))  // 4 s
    #expect(recovery.attempts == 4)

    // Real frame arriving after the restart resets backoff.
    #expect(!check(running: true, lastFrame: at(11_100), startedAt: at(11_000), ms: 11_200))
    #expect(recovery.attempts == 0)
    // Next stall restarts immediately (attempt 0).
    #expect(check(running: true, lastFrame: at(11_100), startedAt: at(11_000), ms: 14_100))
  }

  @Test func wakeRestartsOnceAndMutedOrStudioNeverStarts() {
    let t0 = Instant.now
    func at(_ ms: Int) -> Instant { t0.advanced(by: .milliseconds(ms)) }
    var recovery = EngineRecovery()
    func check(
      _ state: AudioState = .listening, running: Bool = true, studio: Bool = false,
      lastFrame: Instant? = nil, ms: Int
    ) -> Bool {
      recovery.shouldRestart(
        state: state, engineRunning: running, studioBlocked: studio,
        lastFrame: lastFrame, startedAt: t0, now: at(ms))
    }

    // While asleep, never restart.
    recovery.noteWillSleep()
    #expect(!check(running: false, ms: 1000))
    // After wake, wait ~1 s then restart once.
    recovery.noteDidWake(at: at(2000))
    // Alerts wait, because this restart would cut them off.
    #expect(recovery.settling)
    #expect(!check(running: true, lastFrame: at(2500), ms: 2900))
    #expect(recovery.settling)
    #expect(check(running: true, lastFrame: at(2500), ms: 3000))
    #expect(!recovery.settling)
    // Second check right after wake restart does not loop.
    #expect(!check(running: true, lastFrame: at(3100), ms: 3500))

    // Never starts while muted or in Studio mode, and clears pending wake so unmute doesn't double-restart.
    for muted: AudioState in [
      .muted(.manual), .muted(.studioManual), .muted(.studioAuto(.abletonInput)),
      .muted(.permissionMissing),
    ] {
      recovery.noteDidWake(at: at(5000))
      #expect(!check(muted, running: false, ms: 7000))
      #expect(!recovery.settling)
      #expect(!check(.listening, running: true, lastFrame: at(7100), ms: 7200))
    }
    recovery.noteDidWake(at: at(8000))
    #expect(!check(.listening, running: false, studio: true, ms: 10_000))

    // Never restart during confirming, thinking, or acting; restart once back in listening.
    for busy: AudioState in [.confirming(UUID(), deadline: at(20_000)), .thinking(turn: 1), .acting(turn: 1)] {
      var pending = EngineRecovery()
      pending.noteDidWake(at: at(10_000))
      let busyWake = pending.shouldRestart(
        state: busy, engineRunning: false, studioBlocked: false,
        lastFrame: nil, startedAt: t0, now: at(12_000))
      #expect(!busyWake)
      let busyStall = pending.shouldRestart(
        state: busy, engineRunning: true, studioBlocked: false,
        lastFrame: at(1000), startedAt: t0, now: at(15_000))
      #expect(!busyStall)
      let resumed = pending.shouldRestart(
        state: .listening, engineRunning: true, studioBlocked: false,
        lastFrame: at(1000), startedAt: t0, now: at(15_100))
      #expect(resumed)
    }
  }
}

struct SpeechVoiceTests {
  private final class Catalog: VoiceCatalog {
    var scans = 0, best = "first"
    func voices() -> [VoiceInfo] {
      scans += 1
      return [VoiceInfo(best, "Voice", 1)]
    }
  }

  @Test @MainActor func fallbackVoiceTracksCatalogChangesAndExplicitSelection() {
    let catalog = Catalog(), center = NotificationCenter()
    let selection = SpeechVoiceSelection(catalog, center: center)
    func resolve(_ id: String) -> String? { id == "missing" || id.isEmpty ? nil : id }
    #expect(selection.voice("chosen", using: resolve) == "chosen")
    #expect(catalog.scans == 0)
    #expect(selection.voice("", using: resolve) == "first")
    #expect(selection.voice("missing", using: resolve) == "first")
    #expect(selection.voice("chosen", using: resolve) == "chosen")
    #expect(catalog.scans == 1)
    catalog.best = "second"
    center.post(name: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil)
    #expect(selection.voice("", using: resolve) == "second")
    #expect(catalog.scans == 2)
    // Removal can race the notification. Retry the catalog when the cached ID fails.
    catalog.best = "third"
    #expect(selection.voice("") { $0 == "third" ? $0 : nil } == "third")
    #expect(catalog.scans == 3)
  }
}

struct SpeechLocaleTests {
  @Test func configDecodingSanitizesUnknownAndNonEnglishLocales() throws {
    let old = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
    #expect(old.speechLocale == "en-US")

    var gb = try JSONDecoder().decode(Config.self, from: Data(#"{"speechLocale":"en_gb"}"#.utf8))
    #expect(gb.speechLocale == "en-GB")
    let roundTrip = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(gb))
    #expect(roundTrip.speechLocale == "en-GB")
    gb.speechLocale = "fr-FR"
    #expect(gb.speechLocale == "en-US")

    for bad in [#"{"speechLocale":"fr-FR"}"#, #"{"speechLocale":"en-ZZ"}"#,
                #"{"speechLocale":"en"}"#, #"{"speechLocale":""}"#, #"{"speechLocale":17}"#] {
      let decoded = try JSONDecoder().decode(Config.self, from: Data(bad.utf8))
      #expect(decoded.speechLocale == "en-US")
    }
  }

  @Test func fallbackDisplayNamesAndSafeRebuildGate() {
    let us = SpeechLocaleOption("en-US", SpeechLocale.displayName("en-US"))
    let uk = SpeechLocaleOption("en-GB", SpeechLocale.displayName("en-GB"))
    #expect(us.name == "English (United States)")
    #expect(uk.name == "English (United Kingdom)")

    let activeUK = SpeechLocale.resolve(saved: "en-GB", available: [us, uk])
    #expect(activeUK.active == "en-GB" && !activeUK.fellBack)

    // Missing saved locale falls back to en-US and flags fallback without mutating the saved value.
    let missingUK = SpeechLocale.resolve(saved: "en-GB", available: [us])
    #expect(missingUK.active == "en-US" && missingUK.fellBack)

    // Empty list means "not loaded yet": never revert saved en-GB or warn before availability is known.
    let unloaded = SpeechLocale.resolve(saved: "en-GB", available: [])
    #expect(unloaded.active == "en-GB" && !unloaded.fellBack)
    let unloadedAvailable = SpeechLocale.resolve(saved: "en-GB", available: [], isAvailable: { $0 == "en-GB" })
    #expect(unloadedAvailable.active == "en-GB" && !unloadedAvailable.fellBack)
    let unloadedMissing = SpeechLocale.resolve(saved: "en-GB", available: [], isAvailable: { $0 == "en-US" })
    #expect(unloadedMissing.active == "en-US" && unloadedMissing.fellBack)

    let defaultUS = SpeechLocale.resolve(saved: "en-US", available: [us])
    #expect(defaultUS.active == "en-US" && !defaultUS.fellBack)

    // Never rebuild mid-capture or during a pending approval.
    let now = Instant.now
    for blocked: AudioState in [
      .capturing(.wake, turn: 1), .capturing(.pushToTalk(hold: true), turn: 1),
      .capturing(.followUp, turn: 1), .confirming(UUID(), deadline: now),
    ] {
      #expect(!SpeechLocale.canRebuild(in: blocked))
    }
    for allowed: AudioState in [
      .listening, .muted(.manual), .thinking(turn: 1), .speaking(turn: 1, followUpAfter: false),
      .followUp(deadline: now), .acting(turn: 1),
    ] {
      #expect(SpeechLocale.canRebuild(in: allowed))
    }

    // Catalog offers only on-device English locales, en-US first, with readable names.
    let filtered = SpeechLocale.options(
      from: ["fr-FR", "en-GB", "en-AU", "en-US", "en-IN", "en-ZZ"],
      onDevice: { ["fr-FR", "en-GB", "en-US", "en-IN"].contains($0) })
    #expect(filtered.map(\.id) == ["en-US", "en-IN", "en-GB"])
    #expect(filtered.map(\.name) == [
      "English (United States)", "English (India)", "English (United Kingdom)",
    ])
  }
}
