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
    #expect(out.volume == 0.9 && out.changes == 2)
    run(.mute(true))
    run(.mute(false))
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
      MediaKey.playPause.send(allowed: access, state: state, kill: kill) {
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
    for (phrase, key) in [("play music", MediaKey.playPause), ("skip this song", .next), ("previous song", .previous)] {
      #expect(parseTier0(phrase) == .command(.music(key)))
      var payload = [Int]()
      _ = key.send(allowed: true, state: .listening, kill: kill) { event in
        if let e = NSEvent(cgEvent: event), e.type == .systemDefined, e.subtype.rawValue == 8 {
          payload.append(e.data1)
        }
      }
      #expect(payload == [key.rawValue << 16 | 0xA00, key.rawValue << 16 | 0xB00])
    }
  }
}
