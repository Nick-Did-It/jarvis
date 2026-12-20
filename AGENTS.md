# Working on Jarvis

Start with `git status --short` and `make doctor`. Preserve local changes. The doctor checks hardware, toolchain, model availability and signing without recording audio or contacting a provider. A warning about an optional service need not block a local build.

1. Find the owning module below. Read [SECURITY.md](SECURITY.md) before changing permissions, input, storage, network access or dispatch. [SPEC.md](SPEC.md) describes design goals and live acceptance checks. Use the current Swift package and tests for exact APIs.
2. Add a focused offline test. Use synthetic input, fake launchers and temporary files. Keep user settings, Keychain items and TCC grants intact.
3. Run `make test` and `make check-public`. Stage new files before the scan so Git lists them. Use `./scripts/check-public.sh --strict` on a release checkout. Keep your own private names in `~/.config/jarvis/private-names`, one per line, so the scan can catch them. Never commit that file.
4. Quit the app before `make app`. Tell the user if the build needs to create a local signing keychain. Preserve the existing bundle ID and signer on rebuild. Never reset TCC, use ad-hoc signing or run `make forget-signing` as a repair step.
5. Report tests, signing results and any untested hardware behavior. Leave launch and permissions to the user unless requested. Use `make open` for the signed bundle. Never run a mic session through `swift run`.

## Seven Swift targets

| Target | Start here |
|---|---|
| JarvisCore | `AudioReducer.swift` handles state transitions. `Parsing.swift`, `Safety.swift` and `Policies.swift` decide what a command may do. |
| JarvisAudio | `AudioPipeline.swift` captures and mixes audio. `SpeechRecognizerLoop.swift` requires on-device recognition. `StudioMonitor.swift` detects competing inputs. |
| JarvisBrain | `BrainRouter.swift` selects a model and checks resources. `RoutingPrompt.swift` defines actions. `FoundationModelBrain.swift` builds a runtime schema. |
| JarvisT3 | `Status.swift` caches thread summaries. `AgentHarness.swift` handles standalone and custom CLIs. `T3Runner.swift` owns T3 commands and the process launcher. |
| JarvisControl | `ComputerUseExecutor.swift` coordinates capture, masking and actions. `EventTapMonitor.swift` detects takeover and cancellation. |
| JarvisApp | `Orchestrator.swift` connects the modules. `Commands.swift` resolves apps and commands. `Windows.swift` owns the menu and Settings. |
| JarvisTests | Swift Testing suites, fakes and synthetic fixtures in `Tests/JarvisTests`. |

Use Swift 6 and the macOS 26 SDK or newer. Keep the language modes in [Package.swift](Package.swift). Command Line Tools must build without Xcode. Use AppKit hosting, `ObservableObject`, `@Published` and `@ObservedObject`. Avoid `@State`, `@StateObject`, `@Observable`, `@Bindable`, `@Entry`, `#Preview` and FoundationModels plug-in macros.

## Common changes

- **Wake phrases** go in `WakeMatcher` and the recognizer's `contextualStrings` in Orchestrator. Test the phrase alone, a command on the same breath and an unrelated sentence in `AudioTests.swift`.
- **Apps and folders** use `AppIndex` for installed apps and `customFolders` for local aliases. Keep project lists empty by default. Resolve symlinks before opening a folder or dispatching to a project.
- **Setup** rules live in `Setup.swift` (JarvisCore) and the window in `SetupView.swift`. Nothing may ask for a permission before the person clicks Allow. Keep saved Background and Drive modes paused until `SetupPolicy` is satisfied. Test new steps in `SetupTests.swift`.
- **Hotkeys** use `HotkeyPolicy`, `HotkeyCenter` and the Settings picker. Test duplicate and reserved combinations. Keep old configs readable with `decodeIfPresent`. Changing a default leaves saved shortcuts in place.
- **The instructions file** is parsed by `PersonalInstructions` in JarvisCore, read by `ConfigStore` and added in `RoutingPrompt.personal`. Keep it out of approvals, permissions, Computer Use steps and tool summaries. With an empty file the prompt must stay exactly as it was.
- **Local tools** use `LocalTool` in JarvisCore and `ToolRunner` in JarvisT3. Keep configuration empty by default. Route by name and description only. Test stdin, output limits, cancellation and both privacy paths offline. Local answers must stay out of cloud speech and conversation history, including on repeat. Use a separate confirmed command for writes.
- **Coding agents** implement `AgentHarness` behind `ProcessLauncher`. Check the installed CLI help and the [custom contract](README.md#custom-json-harness). Preserve `t3Path` and the T3 default for older configs. Validate the project and executable, use fixed arguments and send messages on stdin. Never launch a shell or `env` as a harness or pass permission-bypass flags. Keep `list` and `read` read-only. Every start and reply must pass confirmation for its `TurnOrigin`, `DispatchGate` and `KillSwitch`. Block all harness writes under `strictLocalOnly`. Keep agent replies out of cloud speech and dialogue history. Test with fake launchers in `HarnessTests.swift` and `T3Tests.swift`.

## Privacy boundaries

Keep [PrivacyLintTests](Tests/JarvisTests/PrivacyTests.swift) enabled. Test behavior separately from source lint.

- Keep speech recognition on-device. No clipboard access or string logging. Only `ConfigStore` and `DiagnosticsLog` write app files. Store provider keys through `KeychainStore`.
- Keep URL sessions in `LoopbackHTTPClient` and `CloudBrainClient`. Restrict destinations to literal loopback or the approved HTTPS hosts. Keep screen data local unless the user turns on Cloud Vision. Keep coding agent message bodies out of cloud requests.
- **Check for updates** and the weekly option use a read-only GET to `https://api.github.com/repos/Nick-Did-It/jarvis/releases/latest`. Weekly checks default to off. Local-only mode blocks both. Test with a stub. Never download or run an update from the app. The user runs `make update` after quitting Jarvis to fast-forward a clean checkout, rebuild and install with the same local signing certificate and bundle ID to preserve macOS permissions.
- Keep timers in memory on `ContinuousClock` and deliver through `NoticeQueue`. Test expiry with synthetic instants. Test output changes and tagged media keys with fakes. Keep the room-audio volume limit and never prompt for Accessibility from a music command.
- Keep EventKit in `PermissionsBroker` and `AgendaStore`. The store may read and add, never edit or delete. Reminder and calendar text stays out of cloud requests, conversation history and logs.
- Keep permission APIs in `PermissionsBroker`, `EventTapMonitor` and `ScreenCapturer`. Computer Use starts off. Preserve double-Esc, secure-field masking, denied apps, single-use confirmation and cancellation on timeout.
- Inspect job files without taking locks. Do not add `flock` calls.
