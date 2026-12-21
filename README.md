# Jarvis

Say **"Hey Jarvis"** — or hold **Control–Space** — to start working hands-free from anywhere on your Mac. Jarvis lives in the menu bar, listens on-device, and connects your voice to local tools, your coding agents, and your screen once you turn them on. Common commands skip the language model.

| | What runs |
|---|---|
| Idle | Zero idle API cost. A voice activity detector listens locally. Mute stops the audio engine. |
| Build | Pure Swift, Apple frameworks, no third-party packages. Xcode Command Line Tools suffice. |
| First launch | A short setup explains and tests each permission. Voice needs Microphone and Speech Recognition. No account or API key required. |
| Reasoning | Apple FoundationModels by default. Optional local Ollama model (Qwen 3.5 4B by default), Claude Haiku 5.5 or Gemini 3.5 Flash-Lite. |
| Speech | macOS voices by default. Gemini Natural Voice is a separate opt-in. |
| Studio audio | Multi-channel USB inputs bypass voice processing so a mic on channel 2 still works. You can also pick one input channel. Studio mode mutes Jarvis during recording. |
| **Coding agents (pluggable)** | T3 Code, Claude Code, Codex CLI and Antigravity. Connect Hermes, Cursor, OpenCode or any CLI through the Custom JSON Harness. You confirm every start and reply. |
| Computer Use | Off by default; persists once enabled in Settings. Start with Dry-run or Guide. Press Esc twice within one second to stop active work. |
| Privacy checks | `PrivacyLintTests` checks source code for unexpected logging, writes, network calls and permission requests. |

## Quick start

You need an Apple Silicon Mac running macOS 26 or later. Turn on Apple Intelligence for on-device replies.

### Let your coding agent install it

Paste this into Claude Code, Codex, Cursor, Gemini CLI or any agent that can run commands on your Mac.

```text
Install Jarvis on this Mac from https://github.com/Nick-Did-It/jarvis

1. If xcode-select -p fails, run xcode-select --install and wait until I say it
   finished.
2. Clone the repo to ~/jarvis. If it is already there, run git pull --ff-only in it.
3. In ~/jarvis, run make doctor. Explain any [FIX] line in plain words, help me
   fix it and run it again. [WARN] lines are optional.
4. If Jarvis is running, ask me to quit it. Tell me if make doctor said it will
   create a local signing identity. Then run make install.
5. Run open /Applications/Jarvis.app and stop. I will finish setup and allow
   permissions myself.

Use only the commands in this repo. Do not use sudo, change security settings
or ask me for passwords or API keys. If a step fails, show me the error and stop.
```

### Install it yourself

If you need Command Line Tools, run `xcode-select --install` first.

```sh
git clone https://github.com/Nick-Did-It/jarvis.git && cd jarvis
make doctor && make install
open /Applications/Jarvis.app
```

`make install` builds and signs `/Applications/Jarvis.app`. You can find Jarvis in Spotlight or open it from Applications. To choose another folder, run `JARVIS_INSTALL_DIR="$HOME/Applications" make install`.

## Approving requests

| You started with | Approve by | Why |
|---|---|---|
| Push-to-talk or **Talk now** | Saying “yes”, or the **Confirm** button | A key or click shows you are at the Mac. |
| Typing | ⌘Return, or the **Confirm** button | Your hands are already on the keyboard, and nothing is read aloud. |
| “Hey Jarvis”, a follow-up or an interruption | **Confirm**, or “yes” with the setting below | A video or someone else in the room could say it. |
| A message over 25 words | **Confirm**, or “yes” with the setting below | Read it on screen first. |
| Anything said while he stays on the call | Always **Confirm** | Nobody has to say his name, so anyone in the room can be heard. |
| Anything that looks like a payment | Always **Confirm** | Money keeps a physical step. |

**Approve by voice.** Turn on **Let a spoken yes approve requests** in Settings → Speech. It starts off. Jarvis asks “Go ahead, yes or no?” and then “yes”, “yeah”, “go ahead”, “do it”, “send it” or “confirm” approves. It has to be your whole answer, so “yes, but change the title” only makes him ask once more. In Drive mode the question then shows as words with no buttons. Guide, Dry-run and Background keep them. Anyone in the room can say yes too, so leave it off if that worries you.

**Without a mouse or a voice.** VoiceOver, Switch Control and Voice Control can press **Confirm** and **Cancel**. To answer with the keyboard, press push-to-talk with Shift while the question is open, then ⌘Return. Without that step ⌘Return does nothing, so keys meant for something else cannot approve a question that just appeared. A request you typed needs only ⌘Return. Computer Use cannot press any of these. The time to answer starts when the question ends. It is 12 seconds unless you change it in Settings → Speech, up to 60, and at least 30 for a message over 25 words or a request you typed.

Saying “cancel” or pressing Esc works every time, from any app. Questions, status, reading threads or your calendar, opening apps you name, scrolling, tabs and zoom need no approval. Adding a reminder or event does.

## What you can say

| Goal | Examples | How it runs |
|---|---|---|
| Open apps & DAWs | "Open Ableton", "Open Logic", "Open Chrome" | Instant local launch, no version or edition needed |
| Open websites | "Go to gmail.com", "Open Chrome and go to my Gmail" | Local `https://` open, zero screenshot upload |
| Run coding agents | "Start a task in Demo to check the build", "What's working?", "Read the latest reply" | T3 Code, Claude Code, Codex CLI, Antigravity or Custom JSON CLI; confirms every start and reply |
| Get a long thought out | "Let me think out loud", then pause as long as you like and finish with "That's it" | Keeps every word, then asks which project or thread gets it. Say "answer it" to ask Jarvis instead. |
| Keep talking without the wake word | "Stay on the call", then just talk, and finish with "Goodbye" | Answers everything he hears until you hang up. Alerts and timers still come through. |
| Hear when an agent is done | "Tell me when it's done", "Let me know when the Demo thread is finished", "Stop agent alerts" | Local check about once a minute; says the thread title in the Mac voice |
| Set or check timers | "Set a pasta timer for 12 minutes", "How long is left?", "What timers do I have?", "Cancel the pasta timer", "Cancel all timers" | Up to 8 timers, each from 1 second to 24 hours. Quitting Jarvis cancels them. |
| Adjust sound | "Volume up", "Set the volume to 30 percent", "Mute the sound", "Unmute the sound", "What's the volume?" | Uses the default output if it has a volume control. Use push-to-talk to raise or unmute above 75%. “Mute” alone pauses the mic. |
| Control music | "Pause the music", "Play music", "Next song", "Previous song" | Needs Accessibility. Jarvis sends Pause only if it detects audio from a supported player or browser. It skips Play if Music or Spotify already has audio running. |
| Reminders & calendar | "Remind me to call Sam tomorrow at 3 pm", "What's on my calendar?", "Add lunch to my calendar Friday at noon" | Handled on this Mac with no model; adding anything needs your approval |
| Switch sessions | "Open the Demo thread", "Pull up the session we just started" | Local T3 sidebar click (needs Computer Use in Background or Drive); other harnesses read the latest reply aloud |
| Control the screen | "Start recording a new voice memo", "Scroll down", "Click the next page link" | Opt-in Computer Use; a wake-word task starts after one approval, single-step actions finish quietly, double-Esc stops immediately |
| Studio & local tools | "Studio mode on", "Git status", "What's my spend?" | Local mic/DAW gating and spend summary; Git status after [local tool setup](#local-tools) |

**First run.** Setup opens on first launch. It explains Microphone and Speech Recognition before macOS asks, then checks your mic, the wake word and push-to-talk. Computer Use, Drive and Cloud Vision stay off unless you choose them. Choose **Finish setup…** in the menu bar to come back later, or **Run setup again…** in Settings → General. If you update from an earlier version with Background or Drive turned on, that mode pauses until you finish setup once. Your saved settings stay. Say **"Hey Jarvis"** and tell him what you want to start working on — or ask what time it is for an instant local test. The orange microphone indicator stays on while Jarvis listens.

**Open at login.** This starts off. Enable it in Jarvis Settings → General. If macOS asks for approval, click **Open Login Items…** and allow Jarvis. To request registration on launch, quit Jarvis and run `open /Applications/Jarvis.app --args --enable-login-item` once.

**Longer requests.** A normal request ends after about two seconds of quiet. When you need longer, use either of these:

- **Hold Control–Space** for as long as you talk. Pauses and long requests are fine until you let go.
- Say **“Let me think out loud”** or choose **Think out loud** in the menu. Pause as often as you like. Finish with “that's it”, “that's all” or “goodbye”, click **Done**, or press Control–Space. Jarvis then asks where it goes. Say “send it to Demo”, “a new Codex thread in Demo”, “the header thread”, “answer it” or “keep going”. After two quiet minutes he stops listening, keeps your words and asks.

**Type instead of talking.** Press push-to-talk with Shift (Control–Shift–Space unless you changed it) or choose **Type to Jarvis** in the menu. Return sends and Esc closes the box. It takes the same requests as your voice, including “send it to Demo”. Jarvis answers on screen without a sound, and VoiceOver reads the answer. It works while the mic is paused, in Studio mode, during a recording and without microphone permission, and answering never turns a paused mic back on. Computer Use still needs its usual permissions, and opening the box stops a computer task that is running. When Jarvis asks for approval, press ⌘Return to confirm or Esc to cancel. Pressing the same shortcut during any question gives its buttons the keyboard.

**Stay on the call.** Say “stay on the call” or choose it in the menu to leave Jarvis open while you work, with no wake word between requests. The bubble and a phone icon in the menu bar show that he is listening. End it with “goodbye”, “that's it”, “that's all” or **End call**. Muting, Studio mode, sleep, a settings change and 30 minutes without a word end it too. Esc only stops the current reply. Jarvis answers anyone he hears, including a TV, and with a cloud brain selected those words go to that provider and count toward the daily cap. Sending, saving and paying need the Confirm button on a call, even if you let a spoken yes approve requests. Inside a call, “let me think out loud” works the same way, and its “that's it” ends only the thought.

Nothing goes to an agent until you approve it. Your words stay in the bubble until you send or discard them. Once Jarvis has answered them, your next request clears them, unless it says where to send them. A message to an agent can hold 10,000 characters, about twelve minutes of talking. Esc stops listening and keeps the words.

**Shortcuts & DAWs.** Hold Control–Space to talk or tap it and pause when done. If macOS switches input sources, pick Control–J or Option–J in Jarvis Settings. Option–M pauses or resumes listening. Pausing stops the mic and keeps the menu bar icon visible. Option–S toggles Studio mode while recording or tracking. Adding Shift to push-to-talk opens the [typing box](#what-you-can-say). You can keep using voice commands with a DAW in front (Ableton Live, Logic Pro, GarageBand, Pro Tools, FL Studio, REAPER, Cubase, Studio One, Bitwig Studio or Reason). Jarvis auto-mutes for a DAW only while that DAW actively uses audio input and **Mute while another app uses the mic** is on, and keeps heavy local Qwen loads paused while a DAW, Blender, Unreal Editor or DaVinci Resolve is open. You do not need the full edition or version number to launch an app (“Open up Ableton”, “Open Logic”, “Open FL Studio”, “Open Pro Tools”, “Open GarageBand”). Esc cancels a turn.

**On screen.** The bubble shows everything Jarvis heard, with his answer under it. Scroll if it is long. It stays after he finishes so you can check for missed words, until you click **Close**, start another request, or leave Jarvis idle for five minutes. Stop cancels the current reply or computer task and keeps the conversation. End clears the conversation and follow-up timer. End, New chat, muting and Esc during a turn also clear the bubble. The HUD stays visible for finished timers. The menu bar has the same End call control. Jarvis stays open and listens for its wake word. Reopen Jarvis from Applications or Spotlight to see the current turn or confirmation. When idle, Jarvis opens Settings instead.

**Speech.** Claude and Gemini stream replies over server-sent events (SSE) so speech starts with the first sentence or long clause while captions print word by word in sync with playback. Gemini Natural Voice can prepare up to three chunks at once and plays them in order. Settings → Speech offers speeds from 1.0x to 1.3x. Settings → Speech and Setup also let you pick any on-device English accent installed in System Settings → Keyboard → Dictation (default US English); Jarvis never falls back to server recognition.

**Interruptions.** Speak over a reply to take another turn. On inputs without echo cancellation, including multi-channel USB interfaces, Jarvis measures speaker bleed and listens for 360 ms of sustained louder sound so brief phone beeps do not cut him off. It keeps 400 ms of mic audio in memory to catch the start of your words. If loud speakers trigger interruptions, turn off **Interrupt Jarvis by speaking** and use push-to-talk or Stop.

**Rebuild.** Quit Jarvis, run `make install` again and reopen it from Applications. To try a build without installing it, run `make app` and then `make open`. Running the executable through `swift run` skips the bundle's privacy declarations.

**Disk image.** Run `make dmg` to create and verify `build/Jarvis.dmg` for local installation or sharing. Open the image and drag Jarvis onto Applications. The app is signed locally and has no Apple notarization. Gatekeeper may block it on another Mac.

### Updates

In **Settings → General**, click **Check for updates** to check once. **Check for updates weekly** starts off. Local-only mode blocks both checks. Jarvis reads the latest release tag from `https://api.github.com/repos/Nick-Did-It/jarvis/releases/latest`. If a newer version is available, choose **Open Releases…** in Settings or the menu bar to read the release notes. Jarvis never downloads an update or runs code from a release.

To update from source, quit Jarvis and commit or stash any local changes. Run `make update` in your Jarvis checkout, then reopen Jarvis from Applications. This fast-forwards your current branch from its configured upstream, which can include changes since the release. It rebuilds and installs the app with your local signing certificate. Keep the same bundle ID and signing identity to preserve macOS permissions. If you chose a custom install folder, pass the same `JARVIS_INSTALL_DIR` again.

### Signing without an Apple Developer account

The build uses `JARVIS_SIGN_ID` if set, then the first valid Apple Development identity. Otherwise it creates **Jarvis Local Dev**, a self-signed certificate in a dedicated keychain. Keep the identity and bundle ID stable so macOS can recognize rebuilds. The app is for local use and isn't notarized.

For a fork, run `JARVIS_BUNDLE_ID=org.example.jarvis make app` on every build. The bundle ID selects the Keychain service. Forks still share the same settings file. Changing identity or bundle ID can prompt for permissions again. See [signing and removal](SECURITY.md#local-signing) before using `make forget-signing`.

## Customize with your AI coding agent

Open the clone in Claude Code, Codex, Cursor, Antigravity, Hermes or Gemini CLI. Paste this prompt and replace the last line with your change.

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

You can also ask for an app nickname, a different shortcut or a CLI bridge. Use a [coding agent](#coding-agents) for tasks and a local tool for simple read-only queries. You handle macOS permission prompts and enter optional keys directly in Settings.

## Tell Jarvis how to talk and who you are

Open **Settings → Your instructions → Edit instructions…**. A short text file opens in TextEdit. Write plain sentences, one idea per line, such as “Call me Sam” or “When I say the site, I mean my Demo project.” Save it and your next request uses it, with every brain.

- Everyone starts with two lines about short, honest answers. Change or delete them. Lines that start with `#` are notes for you, and Jarvis skips them.
- Jarvis uses the first 2,000 characters, up to the last whole line that fits. Settings shows how much is in use.
- The file can change tone, names and what Jarvis knows about you. It cannot change what needs your approval, what he may open or control, or where your words go. Those rules are in the code.
- It stays on this Mac unless you pick a cloud brain. Then it goes to that provider with each request, so leave out passwords and private details.
- Computer Use steps and local tool answers do not use it. An empty file turns it off. If you delete the file, Jarvis writes the starter again the next time he opens.

The file is `~/Library/Application Support/Jarvis/instructions.txt`.

## Connect only what you need

- **Better local macOS voice (recommended)**. Default compact macOS voices sound robotic. For a natural, instant, free local voice (and cleaner confirmations and fallback speech), download **Lee (Premium)** or **Zoe (Premium)** on macOS 26+: open **System Settings → Accessibility → Read & Speak** (Voice), click the **ⓘ** button next to the voice styles, search **Premium** (or **Lee** / **Zoe**), and download it. Then restart Jarvis and pick it under **Settings → Speech**.
- **Coding agents**. Choose one under Settings → Coding agents and add a project alias and path. See [setup and follow-ups](#coding-agents).
- **Reminders and Calendar**. Optional. Click **Allow…** during setup or under **Settings → Permissions**. Say a day and time, or “in 20 minutes”. Jarvis reads the resolved date back so you can catch a mistake, then saves to your default list or calendar after you approve. An unclear time such as “at 5” gets a question instead of a guess. Jarvis never edits, deletes or sends invitations. Titles and times stay out of cloud requests, but Jarvis says them aloud. New items sync through your Apple account like any you add yourself.
- **Ollama (official install only)**. Install [Ollama](https://ollama.com/download) directly from its official download page, [GitHub Releases](https://github.com/ollama/ollama/releases), or Homebrew (`brew install ollama`, official formula at [formulae.brew.sh/formula/ollama](https://formulae.brew.sh/formula/ollama)). Start the local loopback service on `127.0.0.1:11434` (`brew services start ollama` or `ollama serve`) and pull the fast default directly through Ollama: `ollama pull qwen3.5:4b` (4.0 GB, vision and tools, suited to 16 GB Macs; [Qwen 3.5 on Ollama](https://ollama.com/library/qwen3.5), upstream model card and licence at [github.com/QwenLM/Qwen3.5](https://github.com/QwenLM/Qwen3.5)). Settings → Brain → **Local model (Ollama)** also offers `qwen3.5:9b` (7.6 GB, higher quality), `gemma4:e4b` and `gemma4:12b` (Gemma 4, multimodal, non-Qwen; the 12B model suits Macs with 24 GB or more). Pull the tag you pick the same way. Jarvis only accepts local tags and rejects `-cloud` tags. Never use unofficial forks or third-party model mirrors. Say "ask Qwen" or "ask Gemma" followed by your question; both phrases use the model you selected, as do "ask Ollama" and "ask local model". Jarvis checks memory, loaded models, job locks and running creative apps before loading the model. After a reply the model stays loaded for 2 minutes, so the next turn skips the 4 to 7 second cold load. Jarvis unloads it sooner when memory pressure rises, a render lock is held, or a DAW, Blender, Unreal Editor or DaVinci Resolve opens, and when you end the call, quit or switch models. Computer Use steps keep the model loaded for 30 seconds and unload when the task ends.
- **Cloud replies**. In Settings → Brain, save a provider key and select a model. Test checks the model list. The selected provider receives the request text, recent dialogue and coding session titles and status. Enabling Gemini Natural Voice also sends reply text to Google, even with a local brain. The estimated $1 daily cap covers replies, speech and vision and survives a restart and resets at local midnight. Check provider billing for actual charges.
- **Computer Use**. Off by default; once enabled in Settings it persists across restarts until you turn it off. Dry-run and Guide use Screen Recording. Background and Drive also need Accessibility and Input Monitoring. Grant both under **Settings → Permissions**. macOS may ask you to quit and reopen Jarvis. Drive requires a separate toggle and posts real mouse and keyboard events. Test in a scratch document first. “Open Chrome” launches the app directly. “Open Launchpad and click Atlas” asks Computer Use to plan steps. Drive asks before opening an app you did not name, right-clicking, double-clicking or taking other risky steps. Use the app name or a configured alias. The prompt identifies the active app, the live control when available and the reason for confirmation. See [Approving requests](#approving-requests).
- **Cloud Vision** is off by default. Select Claude or Gemini, enable Computer Use, grant Screen Recording and Accessibility, then turn on **Allow cloud vision**. Each visual step sends a JPEG of the controlled app, control labels and your goal to that provider. Jarvis blacks out detected password fields and blocks uploads if Accessibility inspection fails or reaches its traversal limit before finishing. Other visible text, images and account details may be included. Close sensitive windows first. With Cloud Vision off, screenshot planning requires you to select Qwen or explicitly ask for it. Jarvis can still use Apple for text-only Accessibility steps.

### Your accounts and their terms

Jarvis starts the coding tools you installed and signed in to yourself. He never sees, stores or reuses those sign-ins. A provider key you paste in Settings is different: it stays in your Keychain and goes only to that provider. Each provider's terms apply to what you do through Jarvis. This is our reading of their pages on December 20, 2026, not legal advice.

- **Gemini API key.** Google offers it to adults for professional or business use. On the free tier Google may use what you send to improve its products, and people may read it. Use a paid key for anything private. [Gemini API terms](https://aistudio.google.com/docs/terms)
- **Antigravity.** Jarvis runs the unmodified `agy` tool you installed, and Google's terms allow another program to call it. They do not allow using the Antigravity sign-in inside another program, or sharing one plan between people. [Antigravity terms](https://antigravity.google/terms)
- **Codex.** `codex exec` is OpenAI's own way to run Codex from a script, and it uses the sign-in you already have. OpenAI recommends an API key for automation. [Codex sign-in](https://learn.chatgpt.com/docs/auth)
- **Claude Code.** You sign in to the unmodified Claude Code yourself. An app may not offer that sign-in or pass on your plan. [Claude Code terms](https://code.claude.com/docs/en/legal-and-compliance)

### Choose how Jarvis routes a turn

Both switches in Settings → Brain start off. **Local-only mode** uses Apple on-device and the Mac voice. It disables provider key tests, cloud tool summaries, Cloud Vision and Qwen, even if you ask for Qwen by name. You can still read agent status and replies. Turn local-only off to send work to an agent. Your previous brain and voice choices stay saved.

With Claude or Gemini selected, **Local-first routing** tries Apple for simple requests of up to 14 words when the conversation history is empty. With earlier turns in memory, follow-up questions go to the selected provider. If Apple is unavailable, fails or sounds unsure, Jarvis tries the selected provider. Longer questions, complex tasks, tool follow-ups and agent dictation can go directly to that provider. Use local-only if the question must stay on your Mac.

The HUD shows **Local**, **Qwen** or **Cloud** beside today's estimated spend. The label identifies the route used for the turn. Gemini speech is a separate setting and can add cost even when a command runs locally. Say “Jarvis, what's my spend?” to hear the counts and estimate in the Mac voice. Qwen counts as local. A turn counts once, regardless of how many speech chunks or vision steps it uses. The estimate covers Jarvis API calls and excludes work billed separately by coding agents.

## Coding agents

Install and sign in to your chosen CLI first. Run `make doctor` to check which CLIs Jarvis can find. In **Settings → Coding agents**, pick a harness and add a unique project alias such as Demo and the absolute path of an existing directory under your home folder. Jarvis checks the resolved path. A fresh installation has no projects.

| Harness | Setup and session behavior |
|---|---|
| T3 Code | The default for existing settings. Start T3 Code and register the project there. Jarvis uses `t3Path`, initially `~/.local/bin/t3`, and lists T3 threads. |
| Claude Code | Runs `claude` in the project and resumes by session ID. |
| Codex CLI | Runs `codex exec` in the project. Without a session ID, Jarvis can only resume the latest session there with `--last`. A newer session opened outside Jarvis can change that target. |
| Antigravity | Runs `agy` in the project and resumes by conversation ID. |
| Custom JSON CLI | Connect an executable adapter using the [four operations below](#custom-json-harness). |

For `claude`, `codex` and `agy`, Jarvis checks `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin` in order. Enter an absolute **CLI path** to override discovery. Changing the picker clears this override. These three adapters show only sessions started in this chat. Jarvis keeps their latest replies and handles in memory until End, New chat, a settings change or five idle minutes. A plain-text Claude or Antigravity reply can be read aloud, but resuming requires an ID. Each CLI may keep its own history, use remote services or bill your account.

Say “Start a task in Demo to check the build.” If you omit the project, Jarvis checks the active project, then the most recently updated unsettled top-level thread that matches a configured project, then the only configured project. If it still needs a name, Jarvis asks and keeps your task for one retry. Say “most recent” to use the latest matching project or the first configured project if none matches. Naming an agent by voice leaves the picker unchanged. T3 also accepts “Spin up a new T3 thread in Demo with Codex to check the build.” T3 maps Codex to Astra, Claude to Opus and Gemini to Neon, the default. You can also name Sonnet, Fable, Haiku, Hydrogen, Helium or Carbon.

Check the target and full message on the HUD, then click Confirm to dispatch once. If you used push-to-talk, you can say “yes” instead. If the message exceeds 25 words, Jarvis reads only the first 25 aloud and the rest stays on screen. See [Approving requests](#approving-requests). Cancel or let the request expire to send nothing. Local-only mode blocks every start and reply.

Say “Open T3 Code” to bring T3 Code forward. With **T3 Code** (open source) in Background or Drive, say “Open the Demo thread” or “Pull up the thread we just started” to select a visible sidebar entry locally with Accessibility (no screenshot). With **Claude Code**, **Codex CLI**, **Antigravity** or a **Custom JSON CLI** (such as Cursor, Hermes or OpenCode), saying “Pull up the session we just started” or “Open the Demo session” reads that session's latest reply aloud locally (and brings Antigravity forward when installed). Jarvis matches titles or configured project aliases only inside projects you added under **Settings → Coding agents**.

Ask “Agent status” or “What's working?” and then “Read the second one.” Jarvis uses the order you heard. Say “Read the latest reply” or “What did the agent say?” for the active session or the most recent one. “Reply to that session, run the tests” asks for a new confirmation. Agent replies use the Mac voice. Conversation history records successful starts and replies by project or thread title and leaves out the message bodies.

**Music.** Play and pause share one system key. Jarvis checks for audio from Music, Podcasts, TV, Spotify, TIDAL, VLC, Chrome, Safari or WebKit, Firefox, Arc, Brave and Edge. Browser audio can be a video or a call, and macOS chooses which app gets the key. The result can differ from what you asked for.

**Timers.** Try “Start a timer for 5 minutes”, “Set a 10 minute timer called pasta” or “Check the timer”. If you leave out the length, repeat the command with a duration. Stop, End and New chat leave timers running. Timers keep counting while your Mac sleeps. Jarvis shows finished timers in the HUD and menu, then speaks when listening and idle. While muted or in Studio mode it shows only “Timer done”. Select **Dismiss** to hide finished timers and skip their queued announcements. Running timers and agent alerts stay in place. Jarvis tells you if an alert is over a minute late. For a reminder that survives quitting Jarvis, say “Remind me to check the pasta in 12 minutes”.

**Agent alerts.** Say “Tell me when it's done” after starting, reading or naming a thread, or “Tell me when anything finishes” for every agent working right now. Jarvis says the title when the thread finishes, fails, stops or needs an answer, usually within a minute. Then say “Hey Jarvis, read it.” To hear about every top-level thread in your projects, turn on **Tell me when any agent finishes or needs an answer** in Settings → Coding agents. It starts off. Jarvis waits until you are not talking to him, and says nothing while muted, in Studio mode or on a call that uses your mic. He catches up after you resume. Alerts work with T3 Code and with a custom harness that reports `running`. The other three CLIs finish inside the request, so there is nothing to wait for. While a [job lock](#folder-aliases-and-job-locks) is held, Jarvis only checks projects with a thread you asked about.

### Custom JSON Harness

For Hermes, Cursor, OpenCode or another CLI, write a small executable that translates the following JSON into that CLI's calls. Quit Jarvis and merge these fields into `~/Library/Application Support/Jarvis/config.json`. Replace the example path with the adapter's absolute path. Keep your existing `projects` and other settings.

```json
{
  "harnessKind": "custom",
  "customHarness": { "executable": "/opt/local/bin/agent-bridge", "args": [] }
}
```

Jarvis starts the executable directly with fixed `args` in the project directory. Read one UTF-8 JSON object from stdin through EOF. Unused fields are empty strings. A start request looks like this.

```json
{"op":"start","project":"Demo","path":"/absolute/path/to/Demo","preset":"astra","threadId":"","message":"Check the build"}
```

Write one JSON object to stdout and exit zero on success. Send diagnostics to stderr and exit nonzero on failure. Use stable IDs unique within each project and include new sessions in subsequent lists.

| Operation | Input beyond project and path | Example stdout |
|---|---|---|
| `list` | None | `{"threads":[{"threadId":"a1","title":"Build","status":"completed","updatedAt":"2026-01-01T12:00:00Z"}]}` |
| `read` | `threadId` | `{"text":"Tests passed."}` or `{"messages":[{"role":"assistant","text":"Tests passed."}]}` |
| `start` | `message`, `preset` hint | `{"threadId":"a1","title":"Build","reply":"Started."}` |
| `reply` | `threadId`, `message` | `{"threadId":"a1","reply":"Done."}` |

Use `running` for work in progress or `waitingForInput: true` for a question. Keep titles free of sensitive text. Jarvis can call `list` in the background and `read` without confirmation, including in local-only mode. Both must be read-only. Only install trusted adapters. They run with your account's permissions. Pass messages as data and preserve the CLI's permission checks.

### Folder aliases and job locks

Quit Jarvis before editing `~/Library/Application Support/Jarvis/config.json`. Merge these optional fields into the existing object, keeping all other keys. Reopen Jarvis and say "show mixes".

```json
{
  "customFolders": { "mixes": "Music/Mixes" },
  "lockFiles": ["Jobs/render.lock"]
}
```

Folders must exist under your home directory, including after resolving symlinks. Use a home-relative path, a path starting with `~/`, or an absolute path. Downloads, Documents, Desktop and Repos are reserved. A job can write its live process ID as `{"pid":1234}` and empty or remove the file on exit. A held lock blocks heavy Ollama loads and pauses background agent refreshes. Both settings default to empty.

### Local tools

With Jarvis closed, merge this example into the same config file. Replace the example directory with the absolute path to a trusted Git checkout. Reopen Jarvis and say "git status".

```json
{
  "tools": [{
    "name": "git",
    "description": "Show the current branch and uncommitted changes",
    "executable": "/usr/bin/git",
    "args": ["--no-optional-locks", "-C", "/path/to/repo", "status", "--short", "--branch"],
    "allowCloud": false,
    "timeoutSeconds": 5
  }]
}
```

Tools default to an empty list. Use unique names of up to 32 lowercase letters, digits, underscores or hyphens, starting with a letter or digit. Keep descriptions short and free of paths or secrets. A malformed entry or duplicate name disables the list.

Use only trusted read-only programs. A tool can read a short query from standard input and should print a plain-text answer. The shortcuts "git status", "morning brief" and "recent handoffs" call `git`, `todos` and `handoffs` with empty input. For other questions the selected brain can choose a tool by name and description. Only enable `allowCloud` if the provider may receive the tool's output. See [Security](SECURITY.md#local-tools).

## Architecture and safety

The app routes audio through a local command parser before consulting the selected model. Swift code validates actions and handles confirmation. A timeout cancels a pending action. Voice recordings, screenshots and chat history stay out of the app's logs.

[Agent guide](AGENTS.md) · [Design and acceptance tests](SPEC.md) · [Security and data flow](SECURITY.md) · [Releases](https://github.com/Nick-Did-It/jarvis/releases) · [Contributing](CONTRIBUTING.md) · [MIT license](LICENSE)
