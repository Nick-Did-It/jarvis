import AppKit
import JarvisCore
import Testing
@testable import JarvisControl

struct LocalCommandTests {
  @Test func localRequestsStayOnTheMac() {
    for phrase in [
      "set a timer for 10 minutes", "set a 10 minute timer", "timer for an hour and a half",
      "set a pasta timer for 12 minutes", "how long is left", "how much time is left on the pasta timer",
      "what timers do I have", "cancel the timer", "cancel the pasta timer", "cancel all timers",
      "volume up", "volume down", "turn it up", "turn the volume down", "set the volume to 30 percent",
      "volume 30", "mute the sound", "unmute the sound", "what's the volume",
      "pause the music", "play music", "resume the music", "next song", "skip this song", "previous song",
    ] {
      if case .passThrough = parseTier0(phrase) { Issue.record("Missed \(phrase)") }
    }
  }

  @Test func existingCommandsKeepTheirMeaning() {
    for phrase in ["mute", "stop listening"] { #expect(parseTier0(phrase) == .command(.mute)) }
    #expect(parseTier0("stop") == .command(.stop))
    for text in ["unmute", "pause", "what time is it", "turn it up a notch in the mix",
      "tell it to add a timer", "start a thread about volume", "tell it to set a timer for ten minutes",
      "ask codex to play music", "tell it to mute the sound"] {
      #expect(parseTier0(text) == .passThrough(text))
    }
    guard case .command(.agenda(.add(let entry))) = parseTier0("Remind me to check in 10 minutes")
    else { Issue.record("Expected a reminder"); return }
    #expect(entry.kind == .reminder)
  }
}

extension LocalCommandTests {
  @Test func severalTimersAndLimits() {
    let now = Instant.now
    var timers = VoiceTimers()
    #expect(parseTier0("Jarvis, set a pasta timer for 12 minutes") == .command(.timer(.start("pasta", 720))))
    #expect(parseTier0("set a 10 minute timer") == .command(.timer(.start("", 600))))
    #expect(parseTier0("timer for an hour and a half") == .command(.timer(.start("", 5400))))
    #expect(timers.run(.start("pasta", 720), at: now).contains("12 minutes"))
    #expect(timers.run(.start("", 10), at: now).contains("Timer 1 set for 10 seconds"))
    #expect(parseTier0("cancel timer 1") == .command(.timer(.cancel("1"))))
    #expect(parseTier0("how long is left on timer 1") == .command(.timer(.list("1"))))
    #expect(parseTier0("cancel the pasta timer") == .command(.timer(.cancel("pasta"))))
    #expect(parseTier0("cancel all timers") == .command(.timer(.cancelAll)))
    #expect(parseTier0("how much time is left on the pasta timer") == .command(.timer(.list("pasta"))))
    #expect(timers.run(.cancel(""), at: now).contains("Which"))
    #expect(timers.run(.list("pasta"), at: now + .seconds(60)).contains("11 minutes"))
    #expect(timers.run(.cancel("pasta"), at: now).contains("Cancelled"))
    #expect(timers.run(.cancel(""), at: now).contains("Cancelled"))
    #expect(timers.run(.start("", 86401), at: now).contains("24 hours"))
    for _ in 0..<8 { _ = timers.run(.start("", 60), at: now) }
    #expect(timers.run(.start("", 60), at: now).contains("8 timers"))
    _ = timers.run(.cancelAll, at: now)
    #expect(timers.run(.list(""), at: now).contains("No timers"))
  }

  @Test func finishedTimersWaitWithoutExposingTitles() {
    let now = Instant.now, later = now + .seconds(180)
    var timers = VoiceTimers(), queue = NoticeQueue()
    queue.add("Private thread.", at: now)
    _ = timers.run(.start("pasta", 60), at: now)
    timers.expire(into: &queue, at: now + .seconds(59))
    #expect(queue.timerText(at: now).isEmpty)
    timers.expire(into: &queue, at: now + .seconds(60))
    #expect(queue.timerText(at: now + .seconds(120)) == "Pasta timer done.")
    for state: AudioState in [.muted(.manual), .muted(.studioManual), .thinking(turn: 2)] {
      #expect(queue.next(state, idleSince: now, hearing: false, now: later) == nil)
      #expect(state.timerBanner(queue.timerText(at: later)) == (state.isMuted ? "Timer done" : "Pasta timer done. 2 minutes late."))
    }
    timers.expire(into: &queue, at: later)
    #expect(queue.next(.listening, idleSince: now, hearing: false, now: later)
      == "Private thread. Pasta timer done. 2 minutes late.")
    #expect(queue.isEmpty)
    _ = timers.run(.start("", 30), at: now)
    timers.expire(into: &queue, at: later)
    #expect(queue.timerText(at: later).contains("late"))
  }
}

private final class FakeOutput: SoundOutput {
  var volume: Float? = 0.7
  var muted: Bool? = false
  var changes = 0
  func setVolume(_ value: Float) -> Bool { volume = value; changes += 1; return true }
  func setMuted(_ value: Bool) -> Bool { muted = value; changes += 1; return true }
}

extension LocalCommandTests {
  @Test func volumeLimits() {
    let out = FakeOutput()
    func run(_ request: VolumeRequest, _ origin: TurnOrigin = .roomAudio) {
      _ = request.apply(to: out, origin: origin)
    }
    run(.up)
    #expect(out.volume == 0.75)
    run(.set(100))
    #expect(out.volume == 0.75)
    run(.set(90), .pushToTalk)
    run(.up)
    run(.set(100))
    run(.set(100), .openCall)
    #expect(out.volume == 0.9 && out.changes == 2)
    run(.mute(true))
    run(.mute(false))
    run(.mute(false), .openCall)
    #expect(out.muted == true)
    run(.down)
    #expect(abs((out.volume ?? 0) - 0.85) < 0.001)
    run(.set(30))
    run(.mute(false))
    #expect(out.muted == false && out.volume == 0.3)
    out.volume = nil
    #expect(VolumeRequest.up.apply(to: out, origin: .pushToTalk) == "This output has no volume control.")
    #expect(parseTier0("set the volume to thirty percent") == .command(.volume(.set(30))))
    #expect(parseTier0("volume eighty five") == .command(.volume(.set(85))))
    #expect(parseTier0("turn it up") == .command(.volume(.up)))
    #expect(parseTier0("turn the volume down") == .command(.volume(.down)))
    #expect(parseTier0("mute the sound") == .command(.volume(.mute(true))))
    #expect(parseTier0("unmute the sound") == .command(.volume(.mute(false))))
    #expect(parseTier0("set the volume to 30%") == .command(.volume(.set(30))))
  }

  @Test @MainActor func mediaKeysNeedPermissionAndAnActiveTurn() {
    let kill = KillSwitch()
    var sent = [Int64]()
    func run(_ access: Bool, _ state: AudioState) -> String {
      MediaKey.play.send(allowed: access, state: state, kill: kill, playing: { [] }) {
        sent.append($0.getIntegerValueField(.eventSourceUserData))
      }
    }
    #expect(run(false, .listening).contains("Accessibility"))
    _ = run(true, .muted(.studioManual))
    kill.engage()
    _ = run(true, .listening)
    #expect(sent.isEmpty)
    kill.reset()
    #expect(run(true, .listening) == "Sent play or pause.")
    #expect(sent == [jarvisTag, jarvisTag])
    for (phrase, key, code) in [("play music", MediaKey.play, 16), ("pause the music", .pause, 16),
      ("skip this song", .next, 17), ("previous song", .previous, 18)] {
      #expect(parseTier0(phrase) == .command(.music(key)))
      var payload = [Int]()
      _ = key.send(allowed: true, state: .listening, kill: kill, playing: { ["org.videolan.vlc"] }) { event in
        if let e = NSEvent(cgEvent: event), e.type == .systemDefined, e.subtype.rawValue == 8 {
          payload.append(e.data1)
        }
      }
      #expect(payload == [code << 16 | 0xA00, code << 16 | 0xB00])
    }
  }
}

extension LocalCommandTests {
  @Test func timerPhrasing() {
    for text in ["start a timer for 5 minutes", "set timer for 5 minutes", "set me a timer for 5 minutes",
      "5 minute timer", "create a timer for five minutes", "make a 5 minute timer",
      "give me a timer for five minutes"] {
      #expect(parseTier0(text) == .command(.timer(.start("", 300))))
    }
    #expect(parseTier0("set an egg timer for 5 minutes") == .command(.timer(.start("egg", 300))))
    #expect(parseTier0("set an hour timer") == .command(.timer(.start("", 3600))))
    for text in ["set a timer for 10 minutes for the pasta", "set a 10 minute timer called pasta",
      "set a 10 minute timer for the pasta", "set a 10-minute timer for pasta please",
      "set another 10 minute timer for the pasta"] {
      #expect(parseTier0(text) == .command(.timer(.start("pasta", 600))))
    }
    for text in ["set a timer for 10 minutes please", "set another timer for 10 minutes",
      "set a timer for 10 minutes to check the oven", "set another 10 minute timer",
      "start a new ten minute timer", "set a 10 minute timer to check the oven"] {
      #expect(parseTier0(text) == .command(.timer(.start("", 600))))
    }
    // A clock time is not a ten minute timer.
    #expect(parseTier0("set a timer for 10 minutes to 5") == .command(.timer(.missingDuration)))
    #expect(parseTier0("set a timer for ten minutes to five") == .command(.timer(.missingDuration)))
    for text in ["cancel timer", "cancel my timer", "stop the timer"] {
      #expect(parseTier0(text) == .command(.timer(.cancel(""))))
    }
    #expect(parseTier0("cancel the timer for the pasta") == .command(.timer(.cancel("pasta"))))
    for text in ["cancel my timers", "cancel all the timers"] {
      #expect(parseTier0(text) == .command(.timer(.cancelAll)))
    }
    for text in ["how long is left on my timer", "how much time is left on the timer", "check the timer"] {
      #expect(parseTier0(text) == .command(.timer(.list(""))))
    }
    for text in ["start a timer app in demo", "create a timer for the landing page",
      "tell it to set a timer for ten minutes", "start a thread about a timer",
      "start an agent to fix the timer", "start codex to build a timer", "start fixing the timer",
      "start codex to make a timer for 10 minutes", "start an agent to set a timer for 5 minutes",
      "create a view with a timer for 30 seconds",
      "stop working on the timer", "start a build with a timer",
      "make a timer for the website", "create a 5 minute timer for the landing page", "give me a timer design", "create a timer for five ministries"] {
      #expect(parseTier0(text) == .passThrough(text))
    }
  }

  @Test func timerPromptsStayLocal() {
    var timers = VoiceTimers()
    for text in ["set a timer", "start a timer", "set a timer for a while", "set a timer for ten",
      "set a timer for five minutes tomorrow"] {
      guard case .command(.timer(let request)) = parseTier0(text) else {
        Issue.record("Expected a duration prompt for \(text)")
        continue
      }
      #expect(timers.run(request, at: .now) == "For how long? Say set a timer for 10 minutes.")
    }
    for text in ["set a timer for 0 seconds", "set a timer for 25 hours"] {
      guard case .command(.timer(let request)) = parseTier0(text) else {
        Issue.record("Expected timer limits for \(text)")
        continue
      }
      #expect(timers.run(request, at: .now).contains("1 second and 24 hours"))
    }
    #expect(timers.run(.start("pasta", 300), at: .now) == "Pasta timer set for 5 minutes.")
  }

  @Test func separateMusicIntents() {
    #expect(parseTier0("pause the music") != parseTier0("play music"))
    for (phrase, equivalent) in [("pause music", "pause the music"), ("pause the song", "pause the music"),
      ("turn up the volume", "volume up"), ("turn down the volume", "volume down"),
      ("turn the volume to 30", "volume 30"), ("louder", "volume up"), ("quieter", "volume down"),
      ("next track", "next song"), ("skip song", "next song"), ("previous track", "previous song")] {
      #expect(parseTier0(phrase) == parseTier0(equivalent))
    }
  }
}

extension LocalCommandTests {
  @Test @MainActor func onlyToggleWhenPlaybackFitsTheRequest() {
    func attempt(_ key: MediaKey, _ active: [String]?, events: Int) -> String {
      var sent = 0
      let reply = key.send(allowed: true, state: .listening, kill: KillSwitch(), playing: { active }) { _ in sent += 1 }
      #expect(sent == events)
      return reply
    }
    for active: [String]? in [nil, [], ["com.apple.inputmethod.ironwood", "net.example.jarvis",
      "com.ableton.live", "com.apple.logic10", "com.apple.MusicMaker"]] {
      #expect(attempt(.pause, active, events: 0) == "I don't see music playing.")
    }
    for player in ["com.apple.Music", "com.spotify.client.helper"] {
      #expect(attempt(.play, [player], events: 0) == "Music is already playing.")
      _ = attempt(.pause, [player], events: 2)
    }
    for id in ["com.apple.Podcasts", "com.apple.TV", "com.tidal.desktop", "org.videolan.vlc",
      "com.google.Chrome.helper", "com.apple.Safari", "com.apple.WebKit.GPU", "org.mozilla.firefox",
      "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac"] {
      _ = attempt(.pause, [id], events: 2)
      _ = attempt(.play, [id], events: 2)
    }
  }

  @Test func dismissFinishedTimersLeavesAgentsAndRunningTimersAlone() {
    var timers = VoiceTimers(), queue = NoticeQueue()
    let now = Instant.now
    _ = timers.run(.start("tea", 5), at: now)
    _ = timers.run(.start("pasta", 10), at: now)
    _ = timers.run(.start("eggs", 30), at: now)
    queue.add("Agent finished.", at: now)
    timers.expire(into: &queue, at: now + .seconds(15))
    queue.dismissTimers()
    #expect(queue.timerText(at: now + .seconds(15)).isEmpty)
    #expect(queue.next(.listening, idleSince: now, hearing: false, now: now + .seconds(16))
      == "Agent finished.")
    timers.expire(into: &queue, at: now + .seconds(30))
    #expect(queue.timerText(at: now + .seconds(30)) == "Eggs timer done.")
  }
}
