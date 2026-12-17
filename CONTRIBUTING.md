# Contributing

Use an Apple Silicon Mac, macOS 26+ and Swift 6+ with the macOS 26 SDK or newer. Install Command Line Tools with `xcode-select --install`. The package has no external dependencies.

1. Run `make doctor` and read the [module map](AGENTS.md#seven-swift-targets). Pick one behavior to change.
2. Add a regression test using synthetic fixtures. Run `make test` offline. The suite needs no microphone, screen access, paid key or running agent.
3. Keep `PrivacyLintTests` green. Preserve on-device recognition, the network allowlist, numeric diagnostics, permission boundaries and confirmation before dispatch. Read [SECURITY.md](SECURITY.md) for the data flow.
4. Stage your changes and run `make check-public`. Inspect the staged diff for personal data and secrets. The scanner covers tracked files in the working tree. It cannot audit history or identify every secret.
5. Quit Jarvis and run `make app`. For changes to audio or controls, describe a manual check with `make open` and report what you could verify. Keep signing material, generated bundles and real conversations out of the diff.

In the pull request, describe the user-visible change, checks run, permission or data-flow changes and remaining risks. Report vulnerabilities [privately](SECURITY.md#reporting-a-vulnerability).
