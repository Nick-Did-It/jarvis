# Contributing to Jarvis

Pull requests are welcome, and every change is reviewed before merge. Read [AGENTS.md](AGENTS.md) and [SECURITY.md](SECURITY.md) before opening a PR.

## Ground rules

- **Pure Swift, zero third-party packages.** Do not add SwiftPM dependencies or external binaries.
- **Small, focused PRs.** One clear fix or feature per PR. Unsolicited broad refactors, style sweeps, or unrequested feature rewrites will be closed.
- **Keep privacy and safety boundaries intact.** Never weaken `PrivacyLintTests`, local speech recognition, single-use confirmation, `KillSwitch`, double-Esc, `strictLocalOnly`, or `deniedApps`.
- **Offline tests required.** Add regression tests using fake launchers, stub `URLProtocol`, or synthetic input. Never call live APIs, launch Ollama, or trigger real clicks/keystrokes in tests.
- **macOS 26 SDK compatible.** CI runs on `macos-latest` (macOS 26 SDK). Do not introduce symbols only available on newer SDKs.
- **AI-assisted PRs.** Disclose AI assistance plainly and verify every change yourself before opening a PR.

## Before you open a PR

Run both checks from the repo root:

```sh
./scripts/check-public.sh --strict
make test
```

If you changed build, install, or update scripts, also check syntax (`bash -n scripts/*.sh`) and verify the signed app bundle locally.
