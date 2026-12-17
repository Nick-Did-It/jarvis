# Jarvis

Talk to your Mac while your hands are busy. Say **"Jarvis, open TextEdit"** or hold **Control–Space**. Jarvis lives in the menu bar, recognizes speech on your Mac and speaks the answer. Common commands skip the language model.

| | What runs |
|---|---|
| Idle | Zero idle API cost. A voice activity detector listens locally. Mute stops the audio engine. |
| Build | Pure Swift, Apple frameworks, no third-party packages. Xcode Command Line Tools suffice. |
| First launch | Two permissions, Microphone and Speech Recognition. No account or API key required. |
| Reasoning | Apple FoundationModels by default. Optional local Ollama Qwen, Claude Haiku 5.5 or Gemini 3.5 Flash-Lite. |
| Speech | macOS voices by default. Gemini Natural Voice is a separate opt-in. |
| Studio audio | Multi-channel USB inputs bypass voice processing so a mic on channel 2 still works. Studio mode mutes Jarvis during recording. |
| Coding agents | Optional T3 Code status and readbacks. You confirm each new thread or reply. |
| Computer Use | Off by default; persists once enabled in Settings. Start with Dry-run or Guide. Press Esc twice within one second to stop active work. |
| Privacy checks | `PrivacyLintTests` checks source code for unexpected logging, writes, network calls and permission requests. |

## Quick start

Use an Apple Silicon Mac running macOS 26 or later. If you need Command Line Tools, run `xcode-select --install` first. Enable Apple Intelligence for on-device model replies.

```sh
git clone https://github.com/Nick-Did-It/jarvis.git && cd jarvis
make doctor && make app
make open
```

**First run.** Look for Jarvis in the menu bar. Allow Microphone and Speech Recognition when prompted. If you missed a prompt, open System Settings → Privacy & Security and enable Jarvis under each permission. Say "Jarvis, open TextEdit" to test a local command. The orange microphone indicator stays on while Jarvis listens.

**Shortcuts.** Hold Control–Space to talk or tap it and pause when done. If macOS switches input sources, pick Control–J or Option–J in Jarvis Settings. Option–M mutes the mic. Option–S toggles Studio mode. Esc cancels a turn.

**On screen.** Stop cancels the current reply or computer task and keeps the conversation. End clears the conversation and follow-up timer, then hides the HUD. The menu bar has the same End call control. Jarvis stays open and listens for its wake word.

**Speech.** Claude and Gemini stream reply text into the HUD over server-sent events (SSE). Speech starts with the first sentence or long clause. Gemini Natural Voice can prepare up to three chunks at once and plays them in order. Settings → Speech offers speeds from 1.0x to 1.3x.

**Interruptions.** Speak over a reply to take another turn. On inputs without echo cancellation, including multi-channel USB interfaces, Jarvis measures speaker bleed and listens for 160 ms of sustained louder sound. It keeps 400 ms of mic audio in memory to catch the start of your words. If loud speakers trigger interruptions, turn off **Interrupt Jarvis by speaking** and use push-to-talk or Stop.

**Rebuild.** Quit Jarvis before running `make app`. Open the signed bundle with `make open`. Running the executable through `swift run` skips the bundle's privacy declarations.

### Signing without an Apple Developer account

The build uses `JARVIS_SIGN_ID` if set, then the first valid Apple Development identity. Otherwise it creates **Jarvis Local Dev**, a self-signed certificate in a dedicated keychain. Keep the identity and bundle ID stable so macOS can recognize rebuilds. The app is for local use and isn't notarized.

For a fork, run `JARVIS_BUNDLE_ID=org.example.jarvis make app` on every build. The bundle ID selects the Keychain service. Forks still share the same settings file. Changing identity or bundle ID can prompt for permissions again. See [signing and removal](SECURITY.md#local-signing) before using `make forget-signing`.

## Install and customize with your AI coding agent

Open the clone in Claude Code, Codex, Cursor or Gemini CLI. Paste this prompt and replace the last line with your change.

```text
Read AGENTS.md. Run make doctor and explain any [FIX] lines.
Keep my existing settings, signing identity and permissions. Tell me if
make app would create a signing keychain. Never ask me for API keys.
Implement my change with an offline regression test. Keep confirmation,
local speech recognition and double-Esc intact. Run make test,
make check-public and make app. Report the results and one manual test.
Leave the app closed so I can grant permissions myself.
My change: also recognize "Atlas" and "Hey Atlas" as wake phrases.
```

You can also ask for an app nickname, a different shortcut or a CLI bridge. T3 is the included bridge. Adapting another CLI takes code and tests. You handle macOS permission prompts and enter optional keys directly in Settings.

## Connect only what you need

- **Better local macOS voice (recommended)**. Default compact macOS voices sound robotic. For a natural, instant, free local voice (and cleaner confirmations and fallback speech), download **Lee (Premium)** or **Zoe (Premium)** on macOS 26+: open **System Settings → Accessibility → Read & Speak** (Voice), click the **ⓘ** button next to the voice styles, search **Premium** (or **Lee** / **Zoe**), and download it. Then restart Jarvis and pick it under **Settings → Speech**.
- **T3 Code**. Start T3 Code and install its CLI at `~/.local/bin/t3`, or set `t3Path` to its absolute path. Under Settings → T3 projects, add an alias and the absolute path of a project already registered in T3 under your home directory. Say "Jarvis, what's waiting on me?" A fresh installation has no projects.
- **Ollama**. Install Ollama, run `ollama pull qwen3.5:9b` and start the local service on `127.0.0.1:11434`. Say "ask Qwen" followed by your question. Jarvis checks memory, loaded models, job locks and running creative apps before loading Qwen.
- **Cloud replies**. In Settings → Brain, save a provider key and select a model. Test checks the model list. The selected provider receives the request text, recent dialogue and T3 title summaries. Enabling Gemini Natural Voice also sends reply text to Google, even with a local brain. The estimated $1 daily cap covers replies, speech and vision and resets at local midnight or on quit. Check provider billing for actual charges.
- **Computer Use**. Off by default; once enabled in Settings it persists across restarts until you turn it off. Dry-run and Guide use Screen Recording. Background and Drive also need Accessibility and a working input monitor. Drive requires a separate toggle and posts real mouse and keyboard events. Test in a scratch document first. “Open Chrome” launches the app directly. “Open Launchpad and click Atlas” asks Computer Use to plan steps. Drive can switch apps and click visible controls, with confirmation for risky steps.
- **Cloud Vision** is off by default. Select Claude or Gemini, enable Computer Use, grant Screen Recording and Accessibility, then turn on **Allow cloud vision**. Each visual step sends a JPEG of the controlled app, control labels and your goal to that provider. Jarvis blacks out detected password fields. Other visible text, images and account details may be included. Close sensitive windows first. With Cloud Vision off, visual planning stays local and uses the Ollama resource checks.

### Folder aliases and job locks

Quit Jarvis before editing `~/Library/Application Support/Jarvis/config.json`. Merge these optional fields into the existing object, keeping all other keys. Reopen Jarvis and say "show mixes".

```json
{
  "customFolders": { "mixes": "Music/Mixes" },
  "lockFiles": ["Jobs/render.lock"]
}
```

Folders must exist under your home directory, including after resolving symlinks. Use a home-relative path, a path starting with `~/`, or an absolute path. Downloads, Documents, Desktop and Repos are reserved. A job can write its live process ID as `{"pid":1234}` and empty or remove the file on exit. A held lock blocks heavy Ollama loads and pauses background T3 refreshes. Both settings default to empty.

## Architecture and safety

The app routes audio through a local command parser before consulting the selected model. Swift code validates actions and handles confirmation. A timeout cancels a pending action. Voice recordings, screenshots and chat history stay out of the app's logs.

[Agent guide](AGENTS.md) · [Design and acceptance tests](SPEC.md) · [Security and data flow](SECURITY.md) · [Contributing](CONTRIBUTING.md) · [MIT license](LICENSE)
