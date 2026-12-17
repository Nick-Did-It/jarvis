# Working on Jarvis

Start with `git status --short` and `make doctor`. Preserve local changes. The doctor checks hardware, toolchain, model availability and signing without recording audio or contacting a provider. A warning about an optional service need not block a local build.

1. Find the owning module below. Read [SECURITY.md](SECURITY.md) before changing permissions, input, storage, network access or dispatch. [SPEC.md](SPEC.md) describes design goals and live acceptance checks. Use the current Swift package and tests for exact APIs.
2. Add a focused offline test. Use synthetic input, fake launchers and temporary files. Keep user settings, Keychain items and TCC grants intact.
3. Run `make test` and `make check-public`. Stage new files before the scan so Git lists them. Use `./scripts/check-public.sh --strict` on a release checkout.
4. Quit the app before `make app`. Tell the user if the build needs to create a local signing keychain. Preserve the existing bundle ID and signer on rebuild. Never reset TCC, use ad-hoc signing or run `make forget-signing` as a repair step.
5. Report tests, signing results and any untested hardware behavior. Leave launch and permissions to the user unless requested. Use `make open` for the signed bundle. Never run a mic session through `swift run`.

## Seven Swift targets

| Target | Start here |
|---|---|
| JarvisCore | `AudioReducer.swift` handles state transitions. `Parsing.swift`, `Safety.swift` and `Policies.swift` decide what a command may do. |
| JarvisAudio | `AudioPipeline.swift` captures and mixes audio. `SpeechRecognizerLoop.swift` requires on-device recognition. `StudioMonitor.swift` detects competing inputs. |
| JarvisBrain | `BrainRouter.swift` selects a model and checks resources. `RoutingPrompt.swift` defines actions. `FoundationModelBrain.swift` builds a runtime schema. |
| JarvisT3 | `Status.swift` caches thread summaries. `T3Runner.swift` validates projects, builds arguments and dispatches once per confirmation. |
| JarvisControl | `ComputerUseExecutor.swift` coordinates capture, masking and actions. `EventTapMonitor.swift` detects takeover and cancellation. |
| JarvisApp | `Orchestrator.swift` connects the modules. `Commands.swift` resolves apps and commands. `Windows.swift` owns the menu and Settings. |
| JarvisTests | Swift Testing suites, fakes and synthetic fixtures in `Tests/JarvisTests`. |

Use Swift 6 and the macOS 26 SDK or newer. Keep the language modes in [Package.swift](Package.swift). Command Line Tools must build without Xcode. Use AppKit hosting, `ObservableObject`, `@Published` and `@ObservedObject`. Avoid `@State`, `@StateObject`, `@Observable`, `@Bindable`, `@Entry`, `#Preview` and FoundationModels plug-in macros.

## Common changes

- **Wake phrases** go in `WakeMatcher` and the recognizer's `contextualStrings` in Orchestrator. Test the phrase alone, a command on the same breath and an unrelated sentence in `AudioTests.swift`.
- **Apps and folders** use `AppIndex` for installed apps and `customFolders` for local aliases. Keep project lists empty by default. Resolve symlinks before opening a folder or dispatching to a project.
- **Hotkeys** use `HotkeyPolicy`, `HotkeyCenter` and the Settings picker. Test duplicate and reserved combinations. Keep old configs readable with `decodeIfPresent`. Changing a default leaves saved shortcuts in place.
- **Local tools** use `LocalTool` in JarvisCore and `ToolRunner` in JarvisT3. Keep configuration empty by default. Route by name and description only. Test stdin, output limits, cancellation and both privacy paths offline. Local answers must stay out of cloud speech and conversation history, including on repeat. Use a separate confirmed command for writes.
- **CLI coordinators** use the T3 adapter as a reference. For Claude Code, Codex CLI or a custom script, first inspect the installed CLI's help for noninteractive input, output and session semantics. Implement a typed adapter behind `ProcessLauncher`. Changing `t3Path` alone requires a T3-compatible executable. Use absolute executables, fixed arguments, minimal environment and message text on stdin. Never interpolate speech into shell commands. Keep read operations separate from writes. Validate targets and require a fresh confirmation for every write. Test timeout, cancellation, malformed output and replay with a fake launcher in `T3Tests.swift`. Disclose any remote processing or history the CLI adds.

## Privacy boundaries

Keep [PrivacyLintTests](Tests/JarvisTests/PrivacyTests.swift) enabled. Test behavior separately from source lint.

- Keep speech recognition on-device. No clipboard access or string logging. Only `ConfigStore` and `DiagnosticsLog` write app files. Store provider keys through `KeychainStore`.
- Keep URL sessions in `LoopbackHTTPClient` and `CloudBrainClient`. Restrict destinations to literal loopback or the approved HTTPS hosts. Keep screen data and T3 message bodies out of cloud requests.
- Keep permission APIs in `PermissionsBroker`, `EventTapMonitor` and `ScreenCapturer`. Computer Use starts off. Preserve double-Esc, secure-field masking, denied apps, single-use confirmation and cancellation on timeout.
- Inspect job files without taking locks. Do not add `flock` calls.
