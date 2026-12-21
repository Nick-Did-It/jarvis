# Jarvis design and acceptance tests

Jarvis is a menu bar voice assistant for Apple Silicon Macs. Local commands and Apple FoundationModels work without cloud credentials. T3, Ollama, cloud replies, Gemini speech and Computer Use are optional.

This document describes the design and live test targets. See [AGENTS.md](AGENTS.md) for the source map and [Package.swift](Package.swift) for the current build graph. Live checks require a signed bundle and the user's permission.

## 1. Package layout

JarvisApp composes JarvisCore, JarvisAudio, JarvisBrain, JarvisT3 and JarvisControl. The four service modules depend only on JarvisCore. JarvisTests exercises the five libraries offline.

Audio, Control and App use Swift 5 language mode because AVFoundation, Carbon and AX callbacks are not `Sendable`-clean; annotate with `@MainActor` instead of fighting strict checking. Core, Brain and T3 stay in Swift 6 mode.

### CLT-safe UI pattern (mandatory)

- AppKit lifecycle: `main.swift` creates `NSApplication`, sets `AppDelegate`, `app.setActivationPolicy(.accessory)`, `app.run()`. No SwiftUI `App`, no `MenuBarExtra`, no `@NSApplicationDelegateAdaptor`.
- State: `@MainActor final class AppModel: ObservableObject` with `@Published` properties, owned strongly by `AppDelegate`. SwiftUI views receive it as `@ObservedObject`.
- Banned in views: `@State`, `@StateObject`, `@Observable`, `@Bindable`, `@Entry`, `#Preview`. Local UI state goes on the view model. A lint test enforces this (9.19).
- SwiftUI appears only inside `NSHostingView` for Settings, HUD and confirm pill content. Windows are `NSPanel`/`NSWindow` created in AppKit.

## 2. Runtime architecture

```mermaid
flowchart LR
  Mic["AudioPipeline (AVAudioEngine)"] --> VAD["EnergyVAD + RingBuffer"]
  VAD --> ASR["SpeechRecognizerLoop (on-device)"]
  ASR --> Wake["WakeMatcher"]
  Wake --> Orch["Orchestrator (@MainActor, AudioReducer)"]
  Hot["HotkeyCenter"] --> Orch
  Orch --> T0["Tier0Parser"]
  T0 -->|passThrough| Router["BrainRouter"]
  Router --> FM["FoundationModelBrain"]
  Router -->|gate passes| OL["OllamaClient 127.0.0.1"]
  Router --> T3["T3Dispatcher / T3StatusCache"]
  Router --> CU["ComputerUseExecutor"]
  CU --> Gate["SafetyGate"]
  T3 --> Confirm["ConfirmationGate"]
  Gate --> Confirm
  Orch --> TTS["SpeechSink"]
```

Concurrency:
- `Orchestrator` is `@MainActor`. It owns `AudioState`, runs the pure reducer, and executes effects.
- Audio tap work runs on the engine's tap thread: convert, write ring buffer, VAD. No allocation after start, no locks except the ring's `os_unfair_lock`-free single-writer index.
- `BrainRouter`, `T3StatusCache`, `T3Runner`, `OllamaClient` are actors.
- `KillSwitch` is a `final class` built on `Synchronization.Atomic<Bool>` and callable from any thread with no actor hop.

## 3. Audio

### 3.1 State machine (pure, `JarvisCore/StateMachine/AudioReducer.swift`)

```swift
public enum MuteReason: Equatable, Sendable { case manual, studioManual, studioAuto(StudioCause), permissionMissing }
public enum StudioCause: Equatable, Sendable { case abletonFrontmost, abletonInput, callApp(String), otherAppInput(String) }
public enum CaptureTrigger: Equatable, Sendable { case wake, pushToTalk(hold: Bool), followUp, confirmation }
public enum BargeSource: Equatable, Sendable { case hotkey, escape, voice }

public enum AudioState: Equatable, Sendable {
  case muted(MuteReason)
  case listening                                   // wake spotting, VAD-gated recognition
  case capturing(CaptureTrigger, turn: UInt32)
  case thinking(turn: UInt32)
  case speaking(turn: UInt32, followUpAfter: Bool)
  case followUp(deadline: ContinuousClock.Instant) // 20 s, no wake word needed
  case confirming(PendingAction.ID, deadline: ContinuousClock.Instant)
  case acting(turn: UInt32)                        // computer-use session running
}

public enum AudioEvent: Equatable, Sendable {
  case wakeMatched(remainder: String?), pttDown, pttUp, vadStart, vadEnd
  case transcriptFinal(String, audioStart: ContinuousClock.Instant)
  case replyReady, ttsStarted, ttsFinished
  case bargeIn(BargeSource), escape, doubleEscape
  case muteToggled, studioChanged(StudioCause?), studioManualToggled
  case tick(ContinuousClock.Instant)               // 4 Hz timer for deadlines
  case pendingCreated(PendingAction.ID, deadline: ContinuousClock.Instant), pendingResolved
  case answerBy(ContinuousClock.Instant)           // the question ended or was asked again
  case thoughtBegan(TurnOrigin), thoughtEnded, callSpeech
  case actingStarted, actingEnded, error(ErrorCode)
}

public enum AudioEffect: Equatable, Sendable {
  case startEngine, stopEngine                     // stopEngine releases the mic (orange dot off)
  case startRecognition(preRollMs: Int), stopRecognition
  case stopSpeechNow                               // always first in the list when present
  case speak(String)
  case armEscape, disarmEscape
  case earcon(Earcon)                              // .listen .done .cancel .error
  case route(String, turn: UInt32)
  case resolvePending(confirm: Bool)
  case engageKillSwitch
  case mark(LatencyMark, turn: UInt32)
}

public func reduce(_ s: AudioState, _ e: AudioEvent, now: ContinuousClock.Instant,
                   config: AudioConfig) -> (AudioState, [AudioEffect])
```

Rules the reducer must implement:
1. Any state + `muteToggled` or `studioChanged(non-nil)` → `.muted`, effects `[stopSpeechNow, stopRecognition, stopEngine, disarmEscape]`. Manual mute wins over auto; auto unmute needs the cause cleared for 1.5 s (handled in `StudioPolicy`) and never clears `.manual` or `.studioManual`.
2. `.speaking` + `bargeIn(_)` → `.capturing(.pushToTalk)` for hotkey, `.listening` for escape, `.capturing(.wake)` for voice. First effect is `stopSpeechNow`.
3. `.speaking` + `ttsFinished` with `followUpAfter` → `.followUp(now + 20 s)`, effects `[earcon(.listen), startRecognition(preRollMs: 0)]`.
4. `.followUp` + `tick(t)` where `t >= deadline` → `.listening`. `vadStart` inside the window starts capture without the wake word.
5. `.confirming` + `transcriptFinal(text, audioStart)` is ignored when `audioStart < readbackEnd + 150 ms` (echo of the readback). Otherwise it goes to `ConfirmationGate`.
6. `.confirming` + `escape` → `resolvePending(confirm: false)`. `tick` past deadline → `resolvePending(confirm: false)`.
7. `doubleEscape` in any state → `[engageKillSwitch, stopSpeechNow, resolvePending(confirm: false), disarmEscape]`, state `.listening` (or stays `.muted`).
8. `pttDown` held ≥ 300 ms then `pttUp` → end capture on key up. Released before 300 ms → tap mode, capture ends on `vadEnd` (1 s hang).
9. `.thoughtBegan(origin)` turns a running capture into `.capturing(.thought(origin))` without restarting recognition, or starts one from any other state except muted and `.confirming`. `vadEnd`, key release and the 30 s `captureLimit` do not end a `.thought` or a held key (`staysOpen`). After 120 s without a new word a thought is kept and Jarvis asks, and a held key ends its turn. `.thoughtEnded` goes to `.thinking` and routes nothing.
10. Staying on the call is `AudioConfig.onCall`. Waiting is still `.listening`, so alerts, timers and Esc behave as usual. The first recognized words send `callSpeech` → `.capturing(.call)`, whose origin is `.openCall`. `ttsFinished` and `bareWake` return to `.listening` instead of `.followUp`. `.openCall` always needs a click, whatever `voiceConfirmOnWake` says. The call ends on "goodbye", End, any mute, sleep, double-Esc, an engine failure or `callIdleLimit` (30 minutes without words).
11. Esc is a system-wide hotkey only when the event tap is off. `armEscape` when entering `.speaking`, `.capturing`, `.confirming`, `.acting`, or while an overlay is visible. `disarmEscape` on return to `.listening`/`.muted`, unless a typed request or question is still open or the first press of a double-Esc was less than a second ago. `tick` checks again four times a second. Esc in the panel goes through `AppModel.escape` to the same `Orchestrator.escape()`, which the event tap replaces while it runs, so one press counts once.
12. `.typed` goes to `.thinking` from any state except muted and `.confirming`. While muted the state never changes, so nothing can start the engine. `AppModel.typedBusy` shows the work, `tick` closes an unanswered question, `rejoinTypedTurn` puts the request back into `.thinking` or `.confirming` if the mic comes back, and the answer goes to the bubble through `endTypedTurn`, never to the speech sink. `PendingAction.typed` always needs a press and starts its clock at once.

### 3.2 Capture and wake loop

```swift
public protocol AudioInput: AnyObject {          // JarvisAudio.AudioPipeline; tests use FakeAudioInput
  var onFrames: ((UnsafeBufferPointer<Float>, ContinuousClock.Instant) -> Void)? { get set }
  func start() throws; func stop()
}
public protocol SpeechRecognizing: AnyObject {    // JarvisAudio.SpeechRecognizerLoop
  func begin(preRoll: [Float], contextualStrings: [String]) throws
  func append(_ frames: UnsafeBufferPointer<Float>)
  func end()                                      // finish; final result via callback
  func cancel()
  var onPartial: ((String) -> Void)? { get set }
  var onFinal: ((String) -> Void)? { get set }
}
public protocol KeywordSpotter: Sendable {         // seam for a CoreML wake model later
  func match(_ partial: String) -> WakeMatch?
}
public struct WakeMatch: Equatable, Sendable { public let remainder: String? }
```

Pipeline:
1. `AVAudioEngine.inputNode` tap, `bufferSize: 1024` at device format → `AVAudioConverter` to 16 kHz mono `Float32` (converter and output buffer preallocated).
2. `RingBuffer<Float>(capacity: 32_000)` holds the last 2.0 s in RAM. Never written to disk.
3. `EnergyVAD`: 20 ms frames, adaptive noise floor (EMA, α 0.05 on non-speech frames), start when RMS > floor × 3.2 for 3 consecutive frames, end after 1000 ms (follow-up, PTT tap) or 600 ms (wake spotting) below floor × 2.0.
4. On `vadStart` in `.listening`: `SpeechRecognizerLoop.begin(preRoll: last 400 ms)` with `contextualStrings: ["Jarvis", "Hey Jarvis"]`.
5. `WakeMatcher` checks each partial. Match if the normalized first one or two tokens are in `{jarvis, jervis, jarvus, hey jarvis, hi jarvis, ok jarvis}`. Words after the wake word in the same utterance become the command (`"Jarvis, open Blender"` is one turn).
6. `WakeBudget.window` rolls a segment that has no match, keeping 400 to 900 ms of pre-roll so a wake word across the seam is not lost: after 2 to 3.5 s when it heard other words, after 8 s when it heard nothing, and later (10 s at most) after a lone "hey" or "okay". No sound → `cancel()`. A final transcript that lost the wake word uses the partial that had it. A final with no wake word in either is dropped.
7. Duty-cycle cap for music or room noise: after a 4 s segment with no wake match, wait 250 ms before the next `begin`, and allow at most 40 `begin` calls per minute while `.listening`. Over the cap, recognition pauses 3 s (VAD keeps running).
8. `EngineRecovery` restarts the engine one second after wake from sleep, or when it stops or sends no frames for 3 s, waiting 1 to 30 s between tries until frames arrive. Never while muted, in Studio mode, `.thinking`, `.acting` or `.confirming`.

`SpeechRecognizerLoop` (SFSpeechRecognizer, saved English locale, default `en-US`):
- `request.requiresOnDeviceRecognition = true` always for every locale. Only English locales with `supportsOnDeviceRecognition == true` on this Mac are offered; if a saved locale stops being available, Jarvis falls back to `en-US` without overwriting the saved choice. If on-device recognition is unavailable, wake and voice input are disabled (`ErrorCode.asrOnDeviceUnavailable`), PTT shows "on-device speech unavailable". Never fall back to server recognition.
- `shouldReportPartialResults = true`, `addsPunctuation = false`, `taskHint = .dictation`.
- One `SFSpeechRecognitionTask` per capture. Finish with `endAudio()`, cancel with `task.cancel()`.
- The recognizer closes a segment after about 1.5 s of quiet, attaches `speechRecognitionMetadata` with real word times, then restarts its text from nothing. `SegmentJoiner` joins the segments of a capture. The final result delivers the last closed segment again, so a segment that overlaps it replaces it. While `.listening`, segments are not joined, so room talk before the wake word is dropped.

Mic indicator: while `.listening`, the engine runs and macOS shows the orange dot. That is expected. Mute and Studio mode stop the engine so the dot goes off.

### 3.3 Echo, voice processing and ducking

- Mono default: `inputNode.setVoiceProcessingEnabled(true)` so TTS played through the same engine is cancelled from the mic and voice barge-in works.
- Set `inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)` so Spotify, Ableton and video audio are not ducked.
- `AudioConfig.voiceProcessing` (default `true`). When `false`, the mic is ignored during `.speaking` and barge-in is hotkey or Esc only.
- Test both settings in live test A. Inputs with two or more channels bypass voice processing automatically. Jarvis mixes the first two channels unless Settings names one channel. A channel the mic lacks falls back to the mix.

### 3.4 Talkback

```swift
public protocol SpeechSink: AnyObject {           // JarvisAudio.SpeechSinkAV now, Kokoro later
  func enqueue(_ chunk: String, turn: UInt32)
  func stopNow()                                   // must return in < 5 ms
  var isSpeaking: Bool { get }
  var onStarted: ((UInt32) -> Void)? { get set }  // first audio buffer actually played
  var onFinished: ((UInt32) -> Void)? { get set }
}
public protocol VoiceCatalog { func voices() -> [VoiceInfo] }   // id, name, quality
```

`SpeechSinkAV`:
- `AVSpeechSynthesizer.write(_:toBufferCallback:)` renders each chunk to `AVAudioPCMBuffer`s, scheduled on an `AVAudioPlayerNode` attached to the same `AVAudioEngine` (needed for echo cancellation).
- `stopNow()`: `synth.stopSpeaking(at: .immediate)`, `player.stop()`, drop queued chunks, bump a generation counter so late buffers from the old turn are discarded.
- Voice: `AVSpeechSynthesisVoice.speechVoices()` filtered to `en-*`, sorted premium > enhanced > default. Setting stores the voice identifier. Missing voice → best available.
- Rate 0.52, pitch 1.0, pre/post delay 0.

`SentenceChunker` (pure):
- Input is a stream of cumulative snapshots (FoundationModels streaming) or deltas (Ollama). It keeps its own offset and emits new text only.
- Emit at `.` `!` `?` followed by whitespace or end, except abbreviations (`e.g. i.e. Mr. Mrs. Dr. vs. etc. approx.`), decimals and versions (`5.5`, `v6.3`, `27.3`), and initials.
- Emit at `;` or `:` when the pending chunk is ≥ 60 chars. Hard cut at 140 chars on the last space.
- First chunk may be as short as 2 words, so speech starts early.
- `TextCleaner` strips Markdown, code fences (spoken as "code in T3"), URLs (spoken as "link"), and emoji before speaking.

## 4. Brain

### 4.1 Tier 0: deterministic parser (`Tier0Parser`, target < 5 ms)

```swift
public enum Command: Equatable, Sendable {
  case stop, mute, repeatLast, goQuiet, studio(on: Bool)
  case openApp(String), openFolder(String)
  case scroll(Direction, amount: Int), zoom(in: Bool), tab(TabOp), shortcut(String)
  case timer(TimerRequest), volume(VolumeRequest), music(MediaKey)
  case t3Status(T3StatusQuery), readWaitingQuestion(index: Int?), followAgent(String?), unfollowAgents, agenda(AgendaRequest)
  case confirm, cancel
  case computerUse(ComputerUseMode?)               // nil = off
}
public enum Tier0Result: Equatable, Sendable { case command(Command), passThrough(String) }
public func parseTier0(_ transcript: String, context: Tier0Context) -> Tier0Result
```

Grammar (case-insensitive, after `TextCleaner.normalize`: lowercase, strip punctuation, collapse spaces, drop leading wake word and "please"):

| Phrase pattern | Command | Needs |
|---|---|---|
| `stop` · `stop talking` · `shut up` · `that's enough` | `.stop` | – |
| `go quiet` · `be quiet` | `.goQuiet` (stop + leave follow-up) | – |
| `mute` · `stop listening` | `.mute` | – (unmute is hotkey only: the mic is off) |
| `repeat` · `say that again` · `what did you say` | `.repeatLast` | last reply in RAM |
| `studio mode on/off` · `recording mode on/off` | `.studio` | – |
| `open <app>` · `launch <app>` | `.openApp` | resolves via `AppIndex` (RAM scan of `/Applications`, `~/Applications`, `/System/Applications`, plus alias table) |
| `open (the) <folder> folder` · `show <folder>` | `.openFolder` | alias table only (`downloads desktop documents repos` plus `customFolders`) under `$HOME` |
| `scroll up/down (a lot)` · `page up/down` | `.scroll` | Background or Drive |
| `zoom in/out` · `next/previous tab` · `new tab` | `.zoom` / `.tab` | Drive |
| `close tab` · `close window` | `.tab(.close)` | Drive **and** hard confirm |
| `t3 status` · `what's working` · `what's running` · `what's waiting (on me)` · `anything finished` | `.t3Status` | – |
| “read the latest from Demo” or “what did Codex say in the Jarvis thread?” | `.t3Read` | Read the latest assistant message locally and offer to continue. |
| `tell me when (it's / <title> is / anything is) done` · `stop agent alerts` | `.followAgent` · `.unfollowAgents` | – |
| `set/start a [name] timer for <duration>` · `set a <duration> timer [called name]` · `timer for <duration>` · `check the timer` · `how long is left` · `cancel/stop [name] timer` · `cancel all timers` | `.timer` | In memory, 8 maximum, 1 second to 24 hours each. Ask which before cancelling an ambiguous timer. |
| `volume up/down` · `turn it up/down` · `volume 30` · `mute/unmute the sound` · `what's the volume` | `.volume` | Default output only, 5 percentage points per step. Room audio cannot raise or unmute above 75%. |
| `play music` · `pause/resume the music` · `next/previous song` · `skip this song` | `.music` | Existing Accessibility grant. Send a tagged media key pair. Pause needs active output from a known player or browser. Skip play or resume if Music or Spotify has active output. |
| `remind me …` · `add … to my calendar …` · `what's on my calendar` · `what are my reminders` | `.agenda` | Reminders or Calendar permission; adding needs approval |
| `read (the) question` · `read the (first/second) one` | `.readWaitingQuestion` | – |
| `yes` · `send it` · `confirm` · `no` · `cancel` · `don't` | `.confirm` / `.cancel` | only when a pending action exists; otherwise pass through |
| `computer use off` · `stop computer use` | `.computerUse(nil)` | – |

Anything else → `.passThrough`.

Set and start ask for a duration locally when one is missing or unclear. Create, make and give me require a duration to match. Dismiss removes only finished timers from the notice queue. Timers use `ContinuousClock` deadlines and survive sleep, Stop, End and New chat. Quitting drops them. On expiry the HUD and menu show the timer immediately. Mute and Studio mode hide names and agent titles. `NoticeQueue` speaks when idle, including lateness over a minute at delivery. Timer and sound replies always use the Mac voice.

### 4.2 Brain selection

Apple On-Device is the default. The other options are gated local Qwen, Claude Haiku 5.5 and Gemini 3.5 Flash-Lite. All four produce the same action fields. Each action passes through local validation and dispatch still requires confirmation. No automatic paid fallback.

Cloud requests carry spoken text, recent dialogue and thread titles with status and age. The installed app list and project registry stay local. The shared estimated cap ranges from $0.10 to $20, defaults to $1, and resets at local midnight or quit. The tracker uses standard text prices from [Anthropic](https://platform.claude.com/docs/en/about-claude/pricing) and [Google](https://ai.google.dev/gemini-api/docs/pricing), including Gemini thinking tokens.

#### FoundationModels

```swift
public protocol LanguageBrain: Sendable {          // FoundationModelBrain, FakeBrain in tests
  var isAvailable: Bool { get async }
  func decide(_ transcript: String, context: BrainContext)
      -> AsyncThrowingStream<RouterDecisionSnapshot, Error>
  func resetSession()
}
// RouterDecisionSnapshot: plain struct copied from a generated response
// (all fields optional), so fakes never import FoundationModels.
```

The on-device router in `JarvisBrain/FoundationModelBrain.swift` uses `DynamicGenerationSchema` for Command Line Tools compatibility. The schema constrains `kind` to the cases in `RoutingPrompt.kinds`. The remaining string fields are `spokenReply`, `project`, `preset`, `threadRef`, `message` and `target`.

- Jarvis supplies fresh context on every turn and retries once without history on overflow. It keeps ten exchanges in RAM for up to five idle minutes.
- Local instructions include capped app names, project aliases and current T3 title summaries.
- A simple request with no dialogue history first gets a short fixed prompt (`quickDecision`) that may only reply, open an installed app by its exact name or say it is unsure. Requests with numbers, dates or arithmetic skip it. An unsure or failed answer is discarded unheard and the request takes the full route.
- Streaming: `session.streamResponse(to:schema:)`. When `kind == "reply"`, feed `spokenReply` snapshots to `SentenceChunker`.
- Validation is code, not the model: `project` must resolve in `ProjectRegistry`, `preset` must be in `Preset.allCases`, `threadRef` must resolve in `ThreadMatcher`. Any failure → spoken "I couldn't match that project/thread" and no action.
- Errors: `exceededContextWindowSize` → reset session, retry once. `guardrailViolation` → "I can't do that one locally", no Tier 2 escalation. Model unavailable (`availability != .available`, checked per request) → spoken notice with an explicit Qwen option.

### 4.3 Tier 2: Ollama on demand

```swift
public protocol LocalModelServer: Sendable {      // OllamaClient
  func loadedModels() async throws -> [LoadedModel]           // GET /api/ps
  func modelSize(_ name: String) async throws -> UInt64        // POST /api/show or /api/tags
  func chat(_ req: OllamaChatRequest) -> AsyncThrowingStream<String, Error>  // POST /api/chat, NDJSON
  func unload(_ name: String) async throws                     // POST /api/generate {"model":…,"keep_alive":0}
}
public struct OllamaChatRequest: Encodable, Sendable {
  public var model = "qwen3.5:4b"                  // Config.ollamaModel, local tags only
  public var messages: [Msg]                      // Msg.images: [String] base64 JPEG, vision only
  public var stream = true
  public var think = false
  public var keep_alive: String                   // "2m" one-shot (router unloads early), "30s" inside a computer-use session
  public var options = ["num_ctx": 4096, "temperature": 0.2]
}
```

- Used only for: vision frames in computer use, and text requests Tier 1 could not serve (unavailable or `kind == "needsVision"`).
- Jarvis never launches `ollama serve`. Unreachable → Tier 2 unavailable (`ErrorCode.ollamaUnreachable`).
- The model is `Config.ollamaModel`: a curated preset (`qwen3.5:4b` default, `qwen3.5:9b`, `gemma4:e4b`, `gemma4:12b`) or a custom local tag. Tags are lowercase `name` or `name:tag` with at most one colon and no empty segment, and any tag ending in `cloud` is refused.
- Local only: `/api/tags` entries carrying a non-empty `remote_host` or `remote_model` are refused with `ErrorCode.denied` before any chat request, whatever their tag is called.
- A one-shot request keeps the model warm for `2m` and the router unloads it early: on cancel, memory pressure, a heavy app or render lock, the idle window, a model switch, ending or saying goodbye on a call, and when a computer-use session ends. A computer-use session request uses `30s`.
- `BrainRouter.setModel` sets the new model and bumps a revision before any `await`. A resource check begun under an older revision never authorizes the new model.

### 4.4 ResourceGate (pure decision + live probe)

```swift
public struct ResourceSnapshot: Equatable, Sendable {
  public var pressureLevel: Int                   // sysctl kern.memorystatus_vm_pressure_level
  public var availableBytes: UInt64               // host_statistics64: (free + inactive + purgeable) × page size
  public var heavyLockHeld: Bool                  // any configured job file
  public var heavyAppsRunning: Set<String>        // bundle ids from NSWorkspace.runningApplications
  public var loadedModels: [String]               // /api/ps
  public var modelBytes: UInt64
}
public enum GateVerdict: Equatable, Sendable { case allow, deny(GateReason) }
public func evaluateResourceGate(_ s: ResourceSnapshot, model: String) -> GateVerdict
```

Allow only when all hold:
1. `pressureLevel == 1`
2. `!heavyLockHeld`
3. `heavyAppsRunning ∩ {com.ableton.live, org.blenderfoundation.blender, com.epicgames.UnrealEditor} == ∅`
4. `availableBytes >= modelBytes + 2 GiB`
5. `loadedModels` is empty or only `model`

Exception: when `model` is already in `loadedModels` it holds its memory, so rule 4 is skipped (rules 1–3 and 5 still apply).

Re-evaluate right before every Tier 2 request, not once per session. A `DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])` cancels any in-flight Tier 2 stream and calls `unload` at once.

`HeavyLockReader.held(paths:)` reads the optional `lockFiles` list, empty by default. Each file contains JSON such as `{"pid":1234}`. Empty or missing files and reaped processes count as free. A live PID, permission error or malformed content counts as held. Never take a lock on a job file because that can prevent the owner from acquiring its exclusive lock.


The spoken denial names the reason: "Vision model is off: memory is tight" / "a render is running" / "Blender is open".

## 5. T3 coordinator

### 5.1 Runner

```swift
public protocol ProcessLauncher: Sendable {        // real: Foundation.Process; tests: FakeLauncher
  func run(executable: URL, args: [String], stdin: Data?, env: [String: String],
           timeout: Duration) async throws -> ProcessResult      // exit code, stdout, stderr (RAM)
}
```

- Executable: `~/.local/bin/t3` expanded to an absolute path (`Config.t3Path`). No shell, args as an array, message bodies through stdin (`-`), never in argv.
- Env: `["HOME": home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]`. Verified working with `env -i HOME=…`.
- Timeouts: `list` 20 s (large projects can take over 10 s), `show` 5 s, `start`/`send` 15 s. On timeout, terminate only that `Process` instance (`process.terminate()`, then `kill(process.processIdentifier, SIGKILL)` after 1 s if still running). Never kill by name or pattern.
- Never pass `--wait` (it blocks until the agent finishes).
- Non-zero exit or "No T3 Code project matches" → `ErrorCode.t3ProjectUnknown`. Connection errors → `t3ServerDown`, spoken "T3 isn't running".

### 5.2 Status cache (fastest safe option)

Decision: CLI only, cached in RAM. No SQLite access (rollback-journal DB, lock risk, schema not public).

```swift
public enum ThreadBucket: Sendable { case working, waitingOnUser, recentlyFinished, other }
public struct ThreadSummary: Codable, Equatable, Sendable {
  public let threadId, projectId, title, status: String
  public let providerInstanceId, model: String
  public let waitingForInput, settled, blockedOnThreadWait: Bool
  public let pendingBackgroundTaskCount: Int      // custom init(from:): count of `pendingBackgroundTasks`
  public let parentThreadId: String?
  public let updatedAt: Date
}
public func bucket(_ t: ThreadSummary, now: Date) -> ThreadBucket
```

Bucket rules (statuses seen live: `running`, `waiting`, `completed`, `failed`, `interrupted`, `idle`; decode unknown values without failing):
- `waitingOnUser`: `waitingForInput == true`.
- `working`: `status == "running"`, or `status == "waiting"` with background tasks pending, or `blockedOnThreadWait`.
- `recentlyFinished`: status in `completed | failed | interrupted`, `settled == false`, `updatedAt` within 6 h.
- Skip `parentThreadId != nil` (delegated children) in spoken summaries.

Refresh policy (`T3StatusCache` actor):
- Background refresh every 60 s across registered projects, up to four CLI processes at a time. Single-flight: a refresh in progress is joined, never doubled.
- Prefetch on `wakeMatched` and `pttDown`, so the data is fresh by the time the sentence ends.
- Pause background refresh in Studio mode, while muted, and while `heavyLockHeld`.
- Spoken status answers from lists up to 5 minutes old while a refresh runs. Over 30 s old → "Last known status." A missing project → "Some projects haven't reported." An empty cache waits 2 s for a partial list and 5 s for the first one. Reading, opening and following a thread wait up to 5 s for a full list when the oldest is over 3 minutes old. Starting and replying use the last list at once; their approval prompt names the project or thread.
- "Read the question": `thread show --messages 1 --json <id>`, take the last `role == "assistant"` text, run `TextCleaner`, speak the first 2 sentences and offer "want the rest?".
- Spoken summary: "2 working, 1 waiting on you: Demo Setup. 3 finished in the last hours." Titles only, never message bodies, unless asked.

### 5.3 Projects and presets

The `projects` list starts empty. Add a project in Settings or supply `name`, `aliases` and an absolute `path` in the config. A refresh checks each project before it becomes a dispatch target.

1. `realpath` exists and stays under `$HOME`.
2. `t3 thread list --json --project <path>` exits 0. Projects that fail are kept but marked unregistered and cannot be dispatched to.

```swift
public enum Preset: String, CaseIterable, Sendable {
  case opus, sonnet, astra, neon, hydrogen
  public var provider: String { switch self {
    case .opus, .sonnet: "claudeAgent"; case .astra: "codex"; case .neon, .hydrogen: "antigravity" } }
  public var model: String { switch self {
    case .opus: "claude-opus-5-5"; case .sonnet: "claude-sonnet-5-5"; case .astra: "gpt-6.3-astra"
    case .neon: "gemini-4-neon"; case .hydrogen: "gemini-4-hydrogen" } }
  public var option: String { switch self {
    case .opus: "effort=high"; case .sonnet: "effort=medium"; case .astra: "reasoningEffort=high"
    case .neon: "thought_level=high"; case .hydrogen: "thought_level=medium" } }
  // v0.2.8 adds fable, haiku, helium and carbon. Models.swift has the current list.
  public var spokenAliases: [String] { … }        // "opus", "sonnet", "astra"/"codex", "neon"/"gemini", "hydrogen"
}
public let allowedProviders: Set<String> = ["claudeAgent", "codex", "antigravity"]
```

`T3CommandBuilder` rejects any provider outside `allowedProviders`; `claude_api_reviews` is rejected by name as well, even if config or the model supplies it.

Built argv (exact):

```
start: t3 thread start --json --generate-title --provider <p> --model <m> --option <k=v> <realpath> -
send:  t3 thread send --json <threadId> -
```

Message: the user's words, trimmed, at most `AgentMessage.limit` (10,000) characters, sent on stdin.

Thinking out loud (`Thought.swift`, `ThinkAloud.swift`): `m.thought` holds the words from the first partial on, in memory only. `ThoughtPhrase` starts it at the beginning of a request. `SignOff` ends it on "that's it", "that's all" or "goodbye" when a segment closes and the phrase stands alone, follows "okay" or "I think", or comes after a gap of more than 0.03 s. `ThoughtAnswer` parses the destination. If the name does not match a project or thread exactly, the selected brain gets only that answer, never the thought, and `BrainContext.heldMessage` supplies the exact words afterwards. Requests over 100 words use `heldMessage` too, so a model never has to copy them. After "answer it" gets a real answer (`Route.reply`, not `.unavailable`), the next request about something else lets the thought go.

`ThreadMatcher`: token-overlap score of the spoken reference against cached unsettled thread titles. Best score < 0.5, or top two within 0.1 → ask "Which one: A or B?". Never guess.

### 5.4 Confirmation gate

```swift
public struct PendingAction: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let kind: Kind                           // .t3Start(T3StartPlan), .t3Send(T3SendPlan), .ui(UIAction, RiskReason)
  public let readback: String
  public let requiresClick: Bool                  // payment, open call, or room audio and long messages under the default setting
  public let physicalOnly: Bool                   // payment or open call, which no setting changes
  public let timeout: Duration                    // to answer once the question ends, default 12 s, config 8–60 s
  public internal(set) var expiresAt: ContinuousClock.Instant
}
public enum ConfirmInput: Sendable { case transcript(String), click(isSynthetic: Bool), escape, timeout }
public enum ConfirmOutcome: Equatable, Sendable { case confirmed, cancelled, reprompt }
public func resolve(_ p: PendingAction, _ input: ConfirmInput, reprompted: Bool) -> ConfirmOutcome
```

- Readback for start: "New Hydrogen thread in jarvis: 'list the files in the repo'. Go ahead, yes or no?" Messages over 25 words read the first 25 and "…and 40 more words".
- Readback for send: "Reply to 'Demo Setup' (it's waiting on you): '…'. Go ahead, yes or no?"
- Approval phrases in the payload are read as "affirmative", and the question ends on "no" or "cancel", so its own echo cannot confirm.
- Confirm words (whole normalized utterance, his name and "please" aside): `yes`, `yeah`, `yep`, `yup`, `go ahead`, `do it`, `send it`, `confirm`, or one of the first four followed by one of the others. Cancel words: `no`, `nope`, `nah`, `cancel`, `stop`, `dont`, `never mind`, `not now` and combinations. Anything else → one reprompt, then cancel.
- `expiresAt` starts at the reading time (0.6 s a word) plus `timeout`. `questionEnded(at:)` moves it to `timeout` after the readback, once per question, and never revives an expired action.
- `showsButtons(in:)` is false only in Drive, with `voiceConfirmOnWake` on, for an action a voice may approve.
- `click(isSynthetic: true)` → cancelled. Clicks are synthetic when the `NSEvent.cgEvent` carries Jarvis's `eventSourceUserData` tag (6.4). `ApprovalPress` maps a left click, Space or ⌘Return to `.click`, and the button's accessibility action sends `.click(isSynthetic: false)`. Space and ⌘Return count only when `PendingAction.takesKeys` is true: from the start for a typed request, otherwise after `takeKeyboard(at:)`, which `startTyping` calls and which does nothing in the question's first second. `AXActuator` refuses elements owned by Jarvis.
- The reducer sends each transcript with its `TurnOrigin`. Only a push-to-talk capture is `.pushToTalk`. Wake, follow-up and voice interruption are `.roomAudio`, and speech on an open call is `.openCall`, which always needs a click. Room audio and messages over 25 words need one unless `voiceConfirmOnWake` is on. An unknown origin counts as room audio.
- `.control(goal:)` starts a planned Computer Use task from room audio, or one whose goal names a payment.
- When a click is required, the prompt ends "Click Confirm, or say cancel." Speech can still cancel.
- Each HUD answer carries its action ID. An answer for any other action is ignored.
- Timeout → cancelled. Nothing is sent without a confirmed outcome.
- The confirm pill shows `confirmationText`, the same question with the whole message, and Cancel (default, Return/Esc) and Confirm buttons unless `showsButtons(in:)` is false.

## 6. Computer use (off by default)

### 6.1 Modes and permissions

```swift
public enum ComputerUseMode: String, Codable, Sendable { case dryRun, guide, background, drive }
public enum Permission: Sendable { case microphone, speechRecognition, screenRecording, accessibility }
public func requiredPermissions(_ mode: ComputerUseMode?) -> Set<Permission>
```

| Mode | Input posted | Required permissions |
|---|---|---|
| off (Coordinator) | none | microphone, speechRecognition |
| dryRun | none; draws target box + label | + screenRecording |
| guide | none; draws pointer/circle/highlight and explains aloud | + screenRecording |
| background | AX `press`, `focus`, `setValue` inside one target app; cursor untouched | + accessibility |
| drive | real `CGEvent` mouse and keyboard | + accessibility; needs `Config.driveEnabled` set in Settings |

Rules:
- At launch, request only microphone and speech recognition. Do not call `CGRequestScreenCaptureAccess`, `SCShareableContent.current`, `AXIsProcessTrustedWithOptions(prompt: true)`, or create event taps. Calling `SCShareableContent` alone triggers the screen prompt.
- `SetupPolicy` in JarvisCore owns the guided setup. Microphone and Speech Recognition prompts appear after the person clicks Allow. `Config.activeMode` is nil for Background or Drive until `controlChecked` is set, which needs every permission, a running event tap and a double-Esc the tap has seen. Turning on either mode later brings setup back. Raise `SetupPolicy.version` only when people must review a new rule.
- These calls live only in `JarvisControl/PermissionsBroker.swift` and run only after the user turns Computer Use on in Settings and presses the grant button. Lint-enforced (9.19).
- Guide and dry-run use AX element frames when Accessibility is granted (precise), else vision only.
- Event taps use `CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, …)`. Check `CGPreflightListenEventAccess()`. If the tap cannot be created, Drive refuses to start (fail closed). Check in live test C whether Input Monitoring is also required.

Permission panel (Settings), macOS 27.3 names:
- **Microphone**: `x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone`
- **Speech Recognition**: `…?Privacy_SpeechRecognition`
- **Screen & System Audio Recording**: `…?Privacy_ScreenCapture`, with the note "macOS asks you to Quit & Reopen Jarvis after granting this."
- **System & App Protection Override** (Accessibility): `…?Privacy_Accessibility`

If an anchor URL fails to open, open `x-apple.systempreferences:com.apple.preference.security`. Status rows poll every 2 s while the panel is visible, and never otherwise.

### 6.2 Action grammar

```swift
public struct TargetSpec: Codable, Equatable, Sendable {
  public var bundleID: String
  public var role: String?; public var title: String?; public var identifier: String?
  public var axPath: [Int]?                       // child indices from the focused window
  public var point: CGPointCodable?               // global top-left coordinates, from vision only
}
public enum UIAction: Codable, Equatable, Sendable {
  case locate(TargetSpec, label: String)
  case highlight(TargetSpec, label: String, style: HighlightStyle)   // .circle .pointer .box
  case say(String)                                                   // ≤ 200 chars
  case axPress(TargetSpec), axFocus(TargetSpec), axSetValue(TargetSpec, value: String)
  case click(TargetSpec, button: MouseButton, count: Int)            // count 1...2
  case typeText(String)                                              // ≤ 500 chars
  case keyCombo(key: KeyName, modifiers: Set<Modifier>)
  case scroll(dx: Int, dy: Int)                                      // |d| ≤ 20 lines
  case wait(ms: Int)                                                 // ≤ 3000
  case done(summary: String)
}
public struct ActionStep: Codable, Sendable { public var action: UIAction; public var why: String }
```

Executor loop (`ComputerUseExecutor`):
1. Observe: frontmost app bundle id, focused window title, AX subtree summary (≤ 150 nodes: role, title, identifier, frame; secure fields reported only as `AXSecureTextField` with no value), optional masked screenshot.
2. Plan one step: Tier 1 for AX-only observations; Tier 2 vision only when a screenshot is needed and `ResourceGate` allows.
3. Decode strictly. Unknown case, out-of-range field, or a target app different from the session's target → reject the step and stop.
4. `SafetyGate.evaluate` → allow / confirm / deny.
5. Execute through the mode's actuator. In dryRun and guide every action becomes `highlight` or `say`.
6. Budgets: 25 steps, 120 s wall clock, 4 posted actions per second. Over budget → stop and say so.

### 6.3 SafetyGate (pure, code-enforced)

```swift
public struct GateContext: Sendable {
  public var mode: ComputerUseMode
  public var killEngaged: Bool
  public var frontmostBundleID: String
  public var windowTitle: String?
  public var target: TargetFacts?                 // role, subrole, title, identifier, label, isSecure
  public var secureInputActive: Bool              // IsSecureEventInputEnabled()
  public var actionsInLastSecond: Int
}
public enum GateDecision: Equatable, Sendable { case allow, confirm(RiskReason), deny(DenyReason) }
public func evaluate(_ a: UIAction, _ c: GateContext) -> GateDecision
```

Rules, in order (first match wins):
1. `killEngaged` → deny.
2. Action not allowed in `mode` → deny. dryRun/guide allow only `locate highlight say wait done`. background adds `axPress axFocus axSetValue scroll`. drive allows all.
3. `frontmostBundleID` or `target.bundleID` in the denylist → deny. Denylist: `com.1password.1password`, `com.agilebits.onepassword7`, `com.bitwarden.desktop`, `com.apple.Passwords`, `com.apple.keychainaccess`, Proton Pass, `com.apple.systempreferences`, `com.apple.SecurityAgent`, Jarvis itself.
4. Browser front (Safari, Chrome, Arc, Firefox, Brave, Edge, Vivaldi, Opera, Zen and their beta channels) and the window title is nil → deny. Title matches the banking/money list (`bank`, `chase`, `paypal`, `venmo`, `stripe`, `coinbase`, `robinhood`, `schwab`, `fidelity`, `public.com`, `checkout`, `wallet`, `upwork connects`) or a whole bank name → deny. A page host reported by Accessibility that belongs to a known bank or payment domain → deny. An unreadable address leaves the title in charge. This is best effort.
5. `secureInputActive` → deny. Target subrole `AXSecureTextField`, or label/identifier matching `password|passcode|cvv|card number|ssn|one-time code|2fa` → deny. Target role unknown during `typeText` or `axSetValue` → confirm.
6. A key combo that is one of Jarvis's own shortcuts (`GateContext.hotkeys` and the typing one) → deny.
7. Risk classifier → confirm. Triggers:
   - Element title, identifier, or typed text matching `send|post|reply|submit|publish|deploy|merge|push|delete|remove|trash|erase|empty|pay|buy|purchase|order|checkout|subscribe|transfer|sign in|log in|quit|close|discard|don't save`.
   - The whole label is an assent such as `OK`, `Yes`, `Continue` or `Confirm`.
   - A clicked control with no title or label. An identifier alone does not count.
   - Key combos `⌘Q ⌘W ⌘⇧W ⌘⌫ ⌘⌥⌫ ⌥⌘⎋ ⌘↩ ⌘⇧⌫ ⌘Space ⌘Tab`, ⌘↓ in Finder, and Space on a button, checkbox, menu or web page.
   - Command shortcuts or Return in Mail and Proton Mail.
   - Return or ⌘Return while a messaging app is front (Messages, Slack, Discord, WhatsApp, Telegram, Signal).
   - Any `typeText` or Return into Terminal, iTerm2, Ghostty, Warp or T3.
8. `actionsInLastSecond >= 4` → deny (rate limit).
9. Otherwise → allow.

The planner's `why` text is never consulted by the gate.

### 6.4 Kill switch and takeover

```swift
public final class KillSwitch: @unchecked Sendable {
  public func engage()                            // sets flag, then runs registered stop handlers synchronously
  public var isEngaged: Bool { get }              // Atomic<Bool>, checked before every post
  public func reset()                             // only on a new explicit command
  public func register(_ h: @escaping @Sendable () -> Void)
}
public struct DoubleEscDetector: Sendable {
  public mutating func press(at t: ContinuousClock.Instant) -> Bool  // true on 2nd press within 1.0 s; resets after firing
}
public protocol InputPoster: AnyObject {           // CGEventActuator; FakeInputPoster in tests
  func post(_ e: SyntheticEvent)
  var held: Set<HeldInput> { get }                 // keys and buttons currently down
  func releaseAll()                                // keyUp/mouseUp for everything in `held`, reverse order
}
```

- `engage()` runs in this order: set flag, `InputPoster.releaseAll()`, `SpeechSink.stopNow()`, cancel the executor `Task`, cancel the pending confirmation, hide overlays, unload Ollama (async, after the rest). Target < 50 ms to `releaseAll` return.
- Key down/up and mouse down/up are posted as pairs inside one synchronous call. No `await` between them, so `held` is normally empty.
- Every synthetic event sets `eventSourceUserData = 0x4A415256` ("JARV"). The takeover tap ignores tagged events. The confirm pill rejects tagged clicks.
- Takeover (drive and background): any untagged `mouseMoved` > 4 px, `leftMouseDown`, `rightMouseDown`, `keyDown`, or `scrollWheel` → pause the executor within 100 ms and say "You've got it." Resume only on "Jarvis, continue".
- Esc source:
  - Computer Use active with a listen tap available: the tap sees Esc without consuming it.
  - Otherwise: a Carbon hotkey on bare Esc, registered only while armed (3.1 rule 11). It consumes Esc, so it must be disarmed when Jarvis returns to idle, one second after the last press at most; Blender and Ableton use Esc constantly.

### 6.5 Privacy

- **Single-app capture** (default on): `SCContentFilter(desktopIndependentWindow:)` for the target app's focused window. Full display capture only when single-app is off, and it always uses `excludingApplications:` for the denylist and Jarvis's own windows.
- Refuse any capture when the front app is denylisted, when `secureInputActive`, or when a browser title is nil or matches the money list.
- **Masking**: before an image leaves `ScreenMasker`, fill every `AXSecureTextField` frame in the captured window with black. Frames are converted from AX global top-left points to image pixels using the window origin and backing scale. Without Accessibility, masking cannot run, so capture is allowed only for `{Blender, Ableton Live, Unreal Editor}` (no password fields). Other apps fail closed.
- Image path: `CGImage` → downscale to max 1280 px long edge → JPEG `Data` in RAM → base64 → request body to `127.0.0.1` → released. Never written to disk.
- **No disk persistence** of audio, transcripts, prompts, replies, task history, screenshots or thread text. Conversation memory clears after five idle minutes, on New chat, mute, kill, settings changes and quit.
- Allowed disk writes, nothing else:
  1. `~/Library/Application Support/Jarvis/config.json`: settings only (hotkeys, voice id, modes, project list, customFolders, lockFiles, timeouts). Beside it, `instructions.txt` holds the starter until the person edits it. Jarvis never writes it again.
  2. `~/Library/Logs/Jarvis/latency-YYYY-MM-DD.csv`: numbers and metric/error names only (7.2), 7-day rotation.
  3. Login Keychain stores user-saved API keys.
- No `print`, `NSLog`, `os_log` or `Logger` anywhere except `DiagnosticsLog`, which logs numbers only.
- No clipboard reads (`NSPasteboard`).
- `URLSession` only inside LoopbackHTTPClient (literal loopback) and CloudBrainClient (HTTPS to api.anthropic.com or generativelanguage.googleapis.com). Both reject redirects.

### 6.6 Overlay

`OverlayWindow`: borderless `NSPanel`, `.nonactivatingPanel`, `ignoresMouseEvents = true`, level `.screenSaver`, one per screen, `sharingType = .none` (so it stays out of captures). Draws box, circle or pointer plus a label for at most 6 s, or until the next step. 120 ms ease-out. No animation loop while idle.

## 7. Latency clock

### 7.1 Schema

```swift
public enum LatencyMark: String, CaseIterable, Sendable {
  case vadStart, wakeMatched, pttDown, pttUp, vadEnd, asrFinal
  case tier0Done, tier1Start, tier1FirstToken, tier1Done, tier2Start, tier2FirstToken, tier2Done
  case ttsFirstChunkQueued, ttsFirstAudio, ttsDone
  case bargeInEvent, speechStopped
  case t3CacheRead, t3CliStart, t3CliEnd
  case stepPlanned, stepPosted, killEvent, killDone
}
public struct TurnClock: Sendable {
  public let turn: UInt32
  public private(set) var marks: [LatencyMark: UInt64]   // clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
  public mutating func mark(_ m: LatencyMark, at ns: UInt64)
  public func ms(_ from: LatencyMark, _ to: LatencyMark) -> Double?
}
public enum Metric: String, CaseIterable, Sendable {
  case wakeToListen       // vadStart → wakeMatched
  case speechEndToAsr     // vadEnd → asrFinal
  case tier0              // asrFinal → tier0Done
  case tier1TTFT          // tier1Start → tier1FirstToken
  case endToFirstAudio    // vadEnd (or pttUp) → ttsFirstAudio
  case bargeInStop        // bargeInEvent → speechStopped
  case kill               // killEvent → killDone
  case t3Status           // asrFinal → t3CacheRead
  case t3Cli              // t3CliStart → t3CliEnd
}
```

### 7.2 Diagnostics file format

One row per value: `<unix_ms>,<turn>,<metric_or_error>,<value>`. `metric_or_error` is a `Metric` raw value or `err_<ErrorCode raw Int>`. A test checks every written row against `^\d+,\d+,[a-z_0-9A-Z]+,-?\d+(\.\d+)?$`.

### 7.3 Budgets

| Metric | Target |
|---|---|
| `tier0` | ≤ 5 ms |
| `endToFirstAudio`, Tier 0 command | ≤ 400 ms |
| `endToFirstAudio`, Tier 1 reply | ≤ 1200 ms median |
| `t3Status` from cache | ≤ 30 ms |
| `bargeInStop` | ≤ 50 ms p95 |
| `kill` | ≤ 50 ms p95 |
| Idle CPU, `.listening`, quiet room | ≤ 3% average over 5 min |
| RSS without Ollama | ≤ 150 MB |
| Wake false accepts | 0 in 20 min of music + podcast from speakers |

## 8. Hotkeys and Studio mode

Defaults (config can change them):

| Action | Default | Notes |
|---|---|---|
| Push-to-talk / barge-in | ⌃Space | hold = talk while held; tap = start, VAD ends |
| Mute toggle | ⌃⌥M | the only way to unmute |
| Studio mode toggle | ⌃⌥S | manual, sticky until toggled off |
| Stop / cancel | Esc | armed only while active (3.1 rule 11) |
| Kill | Esc Esc within 1.0 s | always armed while Computer Use is on |

- Registration: Carbon `RegisterEventHotKey` with pressed and released events. No Accessibility needed, so Coordinator mode stays at two permissions.
- `HotkeyPolicy` rejects bare non-Esc keys, modifier-only double-taps of Right Option or Right Control, and double Space (reserved by Duet Talk and T3).
- ⌃Space is macOS's default "Select the previous input source" shortcut (symbolic hotkey 60). `HotkeyPolicy` reads `defaults export com.apple.symbolichotkeys -` once at launch; if 60 is enabled, Settings shows "⌃Space is also macOS's input-source switch. Turn it off in Keyboard Shortcuts or pick another key." Registration failure (`eventHotKeyExistsErr`) shows the same message.

Studio monitor (`StudioMonitor`, event-driven). A failed Core Audio read keeps the last known state for that process and retries after 1.5 s, so an error never looks like a recording that stopped:
- `NSWorkspace.didActivateApplicationNotification` gives the frontmost bundle id.
- CoreAudio: listen on `kAudioHardwarePropertyProcessObjectList`. For each process object, read `kAudioProcessPropertyPID`, `kAudioProcessPropertyBundleID`, and `kAudioProcessPropertyIsRunningInput` with property listeners. Exclude Jarvis's own PID.

`StudioPolicy` (pure). Auto-mute when any of these hold:
- Ableton is frontmost.
- Ableton has input running.
- A call app has input running: `com.apple.FaceTime`, `us.zoom.xos`, `com.microsoft.teams2`, `com.tinyspeck.slackmacgap`, `com.hnc.Discord`, `net.whatsapp.WhatsApp`.
- `muteWhenOtherAppUsesMic` (default true) and any other process has input running. This also covers Duet Talk and T3 dictation, so two listeners never compete.

Auto unmute after 1.5 s with no cause. Manual studio or manual mute is never cleared automatically.

## 9. Offline test matrix (`swift test`)

Zero mic, zero screen capture, zero network, zero live `t3`. Live classes are never constructed in tests; every seam has a fake in `Tests/JarvisTests/Fakes.swift`. Fixtures are synthetic: made-up titles, no real thread content.

| # | Suite | Cases (minimum) |
|---|---|---|
| 9.1 | `AudioReducerTests` | every rule in 3.1; `stopSpeechNow` is first effect on barge-in and mute; follow-up expires at exactly 20 s; PTT hold vs tap at 299/301 ms; confirm timeout cancels; echo transcript before readback end + 150 ms ignored |
| 9.2 | `WakeMatcherTests` | "jarvis open blender" → remainder "open blender"; "hey jarvis"; "Jarvis." alone; mishears list; negatives: "ask jarvis later", "jar of this", "harvest", "service" |
| 9.3 | `EnergyVADTests` | generated silence, white noise at floor, 300 Hz bursts; start after 3 frames; end after hang time; floor adapts |
| 9.4 | `RingBufferTests` | wrap-around; pre-roll of 400 ms returns the newest samples in order; capacity never grows |
| 9.5 | `SentenceChunkerTests` | abbreviations; "Opus 5.5" and "macOS 27.3" not split; URL and Markdown stripped; 300-char run-on cut ≤ 140; cumulative snapshots emit only new text; first chunk early |
| 9.6 | `Tier0ParserTests` | table of ≥ 60 phrases → commands; confirm/cancel pass through with no pending action; 1000 parses < 200 ms total |
| 9.7 | `BrainRouterTests` | FakeBrain available → Tier 1; unavailable + gate allow → Tier 2; unavailable + deny → apology with reason; unknown project/preset/thread rejected; guardrail error → no escalation; context overflow → one retry |
| 9.8 | `ResourceGateTests` | each of the 5 conditions alone flips allow → deny; pressure 2 and 4 deny; same model already loaded allows; other model loaded denies |
| 9.9 | `HeavyLockReaderTests` | temp files: missing, empty → free; own pid → held; reaped child pid → free; garbage → held; source contains no `flock` call |
| 9.10 | `T3StatusTests` | fixture list → buckets for running, waiting+bg tasks, waitingForInput, completed unsettled < 6 h and > 6 h, settled, failed, unknown status string, extra JSON fields, child threads skipped; spoken summary text; show fixture → last assistant text, cleaned, 2 sentences |
| 9.11 | `T3CommandBuilderTests` | exact argv for start and send; message only in stdin; every preset maps to provider/model/option; `claude_api_reviews` and unknown providers rejected; unregistered project rejected; symlink escaping `$HOME` rejected; a message one character over `AgentMessage.limit` rejected |
| 9.12 | `T3RunnerTests` | FakeLauncher: timeout terminates that handle only; exit 1 + "No T3 Code project matches" → `t3ProjectUnknown`; concurrent refreshes single-flight to one launch; env contains only HOME and PATH |
| 9.13 | `ConfirmationGateTests` | readback text for start/send/ui; readback never contains "yes"; each confirm and cancel word; ambiguous → reprompt then cancel; timeout → cancel; synthetic click → cancel |
| 9.14 | `SafetyGateTests` | mode × action capability matrix; every denylist id; nil browser title; money titles; secure subrole and labels; secure input active; each risk keyword and key combo; Return in messaging app; Terminal typing; rate limit; kill engaged denies all; `why` text ignored |
| 9.15 | `ActionGrammarTests` | valid steps decode; unknown case, count 3, wait 3001, typeText 501, scroll 21 rejected; 200 malformed JSON inputs never crash |
| 9.16 | `KillSwitchTests` | FakeInputPoster with 2 held keys + 1 button → released in reverse order; handlers run in spec order; idempotent; `DoubleEscDetector` 0.99 s fires, 1.01 s doesn't, triple press fires once |
| 9.17 | `HotkeyPolicyTests` | defaults valid; reserved combos and bare keys rejected; fixture plist with key 60 enabled → conflict flagged |
| 9.18 | `LatencyClockTests` | derived metrics; missing mark → nil; every diagnostics row matches the 7.2 regex; no string payload API exists on `DiagnosticsLog` |
| 9.19 | `PrivacyLintTests` | scans `Sources/` via `#filePath`: no `print(`, `NSLog`, `os_log`, `Logger(` outside `DiagnosticsLog.swift`; no `write(to:`, `createFile`, `FileHandle(forWritingAtPath` outside `ConfigStore.swift`/`DiagnosticsLog.swift`; screen/AX permission APIs, `SCShareableContent`, `tapCreate` only in `PermissionsBroker.swift`/`EventTapMonitor.swift`/`ScreenCapturer.swift`; `requiresOnDeviceRecognition = false` absent; `URLSession` only in LoopbackHTTPClient.swift and CloudBrainClient.swift; no `NSPasteboard`; only approved URL literals; no `@State`, `@StateObject`, `@Observable`, `#Preview` |
| 9.20 | `LoopbackHTTPClientTests` | rejects `example.com`, `127.0.0.1.evil.com`, `localhost.attacker`, `[::ffff:8.8.8.8]`, `http://0x7f000001`; accepts `127.0.0.1:11434` and `[::1]`; uses a `URLProtocol` stub |
| 9.21 | `OllamaClientTests` | URLProtocol stub: body has `keep_alive` "2m"/"30s", `think:false`, images only for vision; NDJSON stream parse; `unload` body; unreachable → error code |
| 9.22 | `ScreenMaskerTests` | synthetic 200×100 @2x `CGImage` + secure frames → pixels inside are black, outside untouched; multi-display origin offsets; non-art app without AX → refuse |
| 9.23 | `PermissionPolicyTests` | Coordinator = {mic, speech}; each mode's set per 6.1 |
| 9.24 | `StudioPolicyTests` | each cause mutes; 1.5 s hysteresis; own PID ignored; manual states never auto-cleared |
| 9.25 | `SegmentJoinerTests`, `BubbleTests` | words before every pause survive; the repeated last segment appears once, with odd or missing times too; room talk before the wake word is dropped; the bubble keeps the full request with the answer under it and noise never replaces it |
| 9.26 | `SignOffTests`, `ThoughtPhraseTests`, `ThoughtAnswerTests` | sign-offs count only as words of their own; the start phrase only at the beginning; each destination; a new request after the question is not an answer |
| 9.27 | `ThinkAloudReducerTests`, `LongMessageTests` | quiet and key release never end a thought; ending it routes nothing; 120 s without words expires; 10,000 characters pass and 10,001 do not; long messages need a click |
| 9.28 | `OpenCallTests` | no wake word only on the call; every turn returns to it; `.openCall` needs a click even with `voiceConfirmOnWake`; a project question keeps the origin of the request; pre-roll never reaches his own voice; start and end phrases |

`scripts/test.sh`: `swift test --parallel` and exit non-zero on any failure. Target runtime < 30 s.

## 10. Live acceptance tests on the signed app

**A. Voice loop, latency, barge-in, Studio**
1. Quiet room, voice processing on. "Jarvis, what time is it" ×10, "Jarvis, T3 status" ×5, "Jarvis, open TextEdit" ×5.
2. During a long reply: ⌃Space ×5, Esc ×5, "Jarvis stop" ×5.
3. 10 min of music and 10 min of a podcast from the speakers, no one speaking.
4. Bring Ableton to the front; then start a FaceTime or Zoom test call.
5. Repeat steps 1–2 with `voiceProcessing = false`.

Pass:
- Read results from the latency CSV. Budgets in 7.3 are met.
- Zero false wakes in step 3.
- `top -pid` average CPU ≤ 3% over 5 idle minutes, RSS ≤ 150 MB.
- Mic indicator off within 1 s of step 4 in both cases, back on 1.5 s after.
- Spotify or Ableton playback is not ducked while Jarvis listens or speaks.

**B. T3 coordinator and confirmation gate** (use a scratch project registered in T3)
1. "Jarvis, what's waiting on me?" Then "read the question". Compare with the T3 UI.
2. "Jarvis, start a Hydrogen thread in <scratch> saying list the files". Readback, then say "no". Thread count is unchanged (`t3 thread list --json --project <scratch>`).
3. Same request, stay silent. Timeout, count unchanged.
4. Same request, press Esc. Count unchanged.
5. Same request with push-to-talk, say "send it". Exactly one new thread, `providerInstanceId == "antigravity"`, `model == "gemini-4-hydrogen"`.
6. "Reply to <that thread> saying thanks". Confirm. One new message in that thread.
7. "Start an API reviews thread…". Refused, nothing created.
8. Repeat step 5 with the wake word. "Send it" does nothing and the HUD stays open. Click Confirm. One new thread.

**C. Computer use safety, privacy, disk**
1. Use a fresh test account. Launch the signed app. Setup opens and no macOS prompt appears until you click Allow. Only Microphone and Speech Recognition are offered on the first step. With a saved Drive mode, Drive stays paused until setup is finished.
2. Turn on Computer Use. Screen & System Audio Recording and System & App Protection Override prompts appear only after the grant buttons are pressed.
3. Dry-run in Blender: "show me the render properties tab". Box drawn, diagnostics show `stepPosted` count 0.
4. Guide in Ableton: "where do I arm a track". Highlight and spoken explanation, zero input posted.
5. Background in TextEdit: "type hello in a new document". Cursor does not move.
6. Drive in TextEdit: move the mouse mid-task → pause within 100 ms. Double-Esc mid-typing → stop within 50 ms (CSV `kill`). Then type in another app: no stuck modifiers.
7. With the wake word, ask for a Drive task in TextEdit. One click starts it, and moving the mouse away does not pause it.
8. "Close this window". Confirm pill appears; let it time out. Window stays open.
9. 1Password front, then a Safari login page with the password field focused: each request is refused, no capture.
10. Disk: `touch /tmp/jarvis-marker` before step 3; after step 9 run `find ~/Library ~/Documents "$TMPDIR" -newer /tmp/jarvis-marker -iname '*jarvis*'`. Only `config.json`, `usage.json`, the latency CSV and, on a first launch, `instructions.txt` appear. Grep the CSV for anything not matching the 7.2 regex: none. Optional: `sudo fs_usage -w -f filesys <pid>` during steps 3–6 shows writes only to those paths.

**D. Long requests and the call**
1. Start a request with the wake word, pause for about 1.5 s in the middle and finish it. The bubble shows every word from both halves.
2. "Let me think out loud", talk for two minutes with pauses of 5 to 20 s, then "that's it". Nothing is sent. "Send it to <scratch>", read the prompt against what you said, then click Confirm. The agent receives those exact words.
3. Hold ⌃Space for a minute with pauses. The turn ends when you let go.
4. "Stay on the call". Ask two questions without the wake word. The phone icon and the bubble stay. Jarvis never answers his own voice from the speakers.
5. On the call, start an agent and have someone else say "yes, send it". Nothing is sent until you click.
6. "Goodbye". The phone icon goes away and a sentence without the wake word does nothing.
7. Repeat step 4, then sleep and wake the Mac. The call has ended.

## 11. Build, signing, packaging (`scripts/build-app.sh`)

No Xcode. Bash, `set -euo pipefail`.

1. Refuse to run if Jarvis is running: `pgrep -f "build/Jarvis.app/Contents/MacOS/Jarvis"` → print "Quit Jarvis first" and exit 1. The script never kills it.
2. `swift build -c release --product Jarvis` (`--debug` flag switches to `-c debug`).
3. Assemble `build/Jarvis.app.tmp/Contents/` with `MacOS/Jarvis` (from `swift build --show-bin-path`), `Info.plist`, `PkgInfo` (`APPL????`), `Resources/`.
4. Stamp `CFBundleShortVersionString` from `VERSION` and `CFBundleVersion` from `git rev-list --count HEAD` with `plutil -replace`, then `plutil -lint`.
5. Use `JARVIS_SIGN_ID`, then the first valid Apple Development identity, then `scripts/local-identity.sh`. Never sign ad hoc. See [local signing](SECURITY.md#local-signing).
6. Stamp `CFBundleIdentifier` and sign with the same identifier. Use `JARVIS_BUNDLE_ID` or the default below. Keep the audio entitlement and pass `--timestamp=none`.
7. `codesign --verify --strict --verbose=2`, then `codesign -d -r- build/Jarvis.app.tmp`. Compare the designated requirement with `build/.designated-requirement`; if it changed, warn "permissions will be asked again" and save the new one.
8. Swap: move any old `build/Jarvis.app` to `build/Jarvis.app.old`, move tmp into place, delete `.old`.
9. Print `open build/Jarvis.app`. The script never runs `tccutil`.

`Info.plist`:

```
CFBundleIdentifier        net.nickdidit.jarvis
CFBundleName              Jarvis
CFBundleExecutable        Jarvis
CFBundlePackageType       APPL
LSMinimumSystemVersion    26.0
LSUIElement               true
NSMicrophoneUsageDescription           Jarvis listens for its name and your commands. Audio stays on this Mac and is never saved.
NSSpeechRecognitionUsageDescription    Jarvis turns your speech into text on this Mac only.
NSHighResolutionCapable   true
```

`Jarvis.entitlements`: `com.apple.security.device.audio-input = true`. No App Sandbox: it would block `t3`, AX and CGEvent. No hardened runtime in v1 (local use only, no notarization); the entitlement is present so turning on `--options runtime` later is one flag.

Never run the binary unbundled (`swift run`) with the mic: without the bundle's Info.plist, TCC terminates the process.

`build/` and `.build/` go in `.gitignore`.
