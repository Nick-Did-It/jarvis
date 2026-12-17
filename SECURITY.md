# Security

Jarvis is a local macOS voice coordinator with optional screen and input control. The offline suite checks source boundaries, request construction and confirmation logic.

## Guarantees

- **Local by default.** Apple and Ollama run locally. Voice output has its own opt-in setting. Ollama uses literal loopback addresses only. No telemetry.
- **Local-only mode** overrides saved choices for reasoning, speech, vision and tool summaries. Jarvis only uses Apple on-device and the system voice. It blocks Qwen, cloud key tests and writes through every coding harness. It cannot recall requests already sent or control network activity inside independent apps or scripts.
- **Local-first routing** requires a selected cloud brain. A short request may still reach that provider if Apple fails or reports uncertainty. Complex requests and dictated agent instructions can go directly to the provider. Only explicit selection or a direct request can use Qwen, including for screenshots. The resource checks still apply.
- **Cloud text is opt-in.** The selected cloud brain receives conversation text, the active project alias and coding session titles with status and age. The client uses ephemeral HTTPS sessions with redirects, cookies, caches and stored URL credentials disabled. It connects only to api.anthropic.com or generativelanguage.googleapis.com. The routing request excludes agent message bodies, app inventory, project paths, screenshots and audio. SSE previews show only spoken reply text. Actions wait for the complete, validated response. Provider retention policies apply to submitted data.
- **Cloud Vision requires separate consent.** With Computer Use enabled and a cloud brain selected, the vision toggle allows the provider to receive the goal, previous step, control summaries, app identifier and a masked JPEG for each visual step. Screenshots may contain messages, filenames and other private content. Jarvis withholds screenshots and control summaries of the T3 Code app. Cloud Vision requires Accessibility even in Guide and Dry-run. It bypasses the local model resource checks. Replies, vision and speech share one estimated daily cap. Cancelling a request cannot recall data already sent or prevent provider charges.
- **Credentials.** Keys pasted in Settings go to the macOS login keychain under the running bundle ID (default `net.nickdidit.jarvis`). If no matching item exists, Jarvis checks `ANTHROPIC_API_KEY` or `GEMINI_API_KEY` in its process environment. Keys travel in provider headers only.
- **Optional Gemini speech.** Google receives the text to speak, including replies from other brains. Agent message readbacks, Computer Use results and confirmations use the system voice. Key tests fetch model lists without sending conversation text. Up to three speech chunks can be in flight. Stop cancels pending work and discards unplayed chunks. End also clears conversation memory and the follow-up timer. Neither mutes the microphone.
- **Speech controls.** Playback speed changes locally. Without echo cancellation, the interruption detector estimates speaker bleed locally and keeps 400 ms of microphone pre-roll in RAM. Voice interruption is disabled during confirmation readbacks.
- **On-device speech recognition.** `SpeechRecognizerLoop` forces `requiresOnDeviceRecognition = true`. If Apple's on-device model is unavailable, voice input turns off instead of falling back to remote servers.
- **Zero disk history.** Audio buffers, transcripts, prompts, task history, and screenshots stay in memory only. Jarvis stores settings in `~/Library/Application Support/Jarvis/config.json` and numeric latency metrics in `~/Library/Logs/Jarvis/latency-YYYY-MM-DD.csv`. Follow-up references live in RAM and clear on End, New chat or five idle minutes. `DiagnosticsLog` has no public API accepting string payloads.
- **Daily usage.** The HUD and spoken usage summary share one estimate. Jarvis atomically replaces `~/Library/Application Support/Jarvis/usage.json` with the local calendar date, local and cloud turn counts and estimated USD. It stores no per-turn records, titles or text. Restarting preserves the estimate. Local midnight resets it. Reservations with unknown final usage can overestimate cost. The cap is a local safeguard and cannot enforce provider billing limits.
- **Least-privilege launch.** Starting Jarvis asks only for Microphone and Speech Recognition. Screen Recording and Accessibility are never requested until you explicitly turn on Computer Use in Settings.
- **Code-enforced safety gate.**
  - Double-Esc (`Esc` twice within 1.0 s) immediately engages `KillSwitch`, cancels running tasks, releases held keys and mouse buttons in reverse order, and stops speech.
  - Every coding agent start or reply and every risky UI action (send, reply, forward, delete, purchase, pay, quit, close, terminal typing, mail shortcuts) requires spoken or clicked confirmation. Timeout or ambiguity cancels.
  - Dictation must contain at most 2,000 characters. At least 60% of the proposed message words must appear in the normalized request. This tolerates punctuation and contraction changes but cannot guarantee an exact transcription. Review the full message on the HUD before confirming. The CLI and its provider may retain the message after dispatch.
  - Confirmation readbacks strip the word "yes" so Jarvis's own speaker output cannot confirm itself.
  - Synthetic mouse and keyboard events carry a custom user-data tag (`0x4A415256`); the confirmation button rejects tagged clicks and the user-takeover monitor ignores Jarvis's own events.
  - Password managers, Keychain Access, System Settings, SecurityAgent, Jarvis itself, banking browser tabs, and secure password fields are hard-denied. Jarvis masks detected password fields in black before encoding. It summarizes up to 150 controls and checks up to 1,200 for masking. Incomplete inspection blocks upload. The local-only capture exception for Blender, Ableton Live and Unreal Editor never applies to Cloud Vision.
  - Drive can follow an app launch or click to a new frontmost app after checking its identity and the input monitor. It checks coordinate clicks against the captured area and the live Accessibility element. Unknown buttons require confirmation. Display capture includes only the inspected window or overlay surfaces.

## Caveats

- Computer Use Drive mode posts real macOS keyboard and mouse events. It requires a separate Settings toggle and an active listen-only event tap for double-Esc and user takeover; if the event tap stops, Background and Drive stop immediately.
- Password-field masking relies on macOS Accessibility (`AXUIElement`). Apps that do not expose password controls to Accessibility are not covered.

## Coding agents

T3 Code, Claude Code, Codex CLI, Antigravity and the Custom JSON Harness share a single-use confirmation gate. Every start and reply requires spoken or HUD confirmation, checks the kill switch and respects `strictLocalOnly`. A timeout, cancellation or unreadable receipt never triggers an automatic retry. Stopping Jarvis cannot undo work already accepted by a CLI.

Jarvis launches absolute executables directly. It rejects shell and `env` targets, checks symlinks and supplies no permission-bypass flags. It sends messages on stdin. Standalone and custom CLIs run in a validated project directory under the user's home. Standalone replies and resume handles stay in Jarvis memory. Codex may use the most recent session in that directory when its banner omits the ID. Check for other Codex activity before confirming.

Install only trusted CLIs and adapters. They can use the network, write files, retain messages or spend money independently of Jarvis. Custom `list` and `read` run without confirmation even in local-only mode. The adapter must keep those operations read-only. Jarvis does not sandbox third-party executables. Keep sensitive data out of session titles, which may enter cloud routing.

## Local tools

Tools run without confirmation. Install only programs you trust to read local data, treat stdin as data and avoid writes, network calls and background jobs. They run with your account's permissions. Jarvis does not sandbox them or enforce their internal behavior.

Jarvis resolves each absolute executable path and checks for an executable regular file. Its `ProcessLauncher` runs the program directly without shell interpolation, with fixed arguments and only `PATH`, `HOME` and `LANG`. Queries go to stdin after control-character removal, up to 500 characters. Jarvis discards stderr and keeps at most 8,192 bytes of stdout. The timeout defaults to 5 seconds and is limited to 1 through 15 seconds.

Cloud routing can see tool names and descriptions. Keep sensitive details out of both. With the default `allowCloud: false` or a local brain, output stays out of cloud requests, Gemini speech and conversation history. Long answers use Apple on-device summarization when available, with a local fallback. With `allowCloud: true` and a cloud brain, the provider receives the cleaned output and question. The answer enters recent dialogue and may go to Gemini speech. The shared daily cap applies.

## Local signing

The build prefers an explicit `JARVIS_SIGN_ID`, then a valid Apple Development identity. The fallback creates a self-signed code-signing certificate in `~/Library/Keychains/jarvis-signing.keychain-db`. A random password in the adjacent owner-only `.jarvis-signing-password` file allows unattended rebuilds. Treat both files as private. Anyone with access to both can use the signing identity. The helper does not install a trusted root.

Run `make forget-signing` only to permanently remove this local signing keychain and its password. This leaves Apple Development identities and provider keys alone. The next local identity will be different and macOS may ask for permissions again. A fork's bundle ID separates provider Keychain entries but still uses the same settings and logs.

## Reporting a vulnerability

Use the repository's Security tab to report privately if available. Otherwise contact the maintainer privately through the contact listed on their GitHub profile. Include the affected commit, macOS version and minimal reproduction steps. Omit keys, private messages, recordings and screenshots of personal data.
