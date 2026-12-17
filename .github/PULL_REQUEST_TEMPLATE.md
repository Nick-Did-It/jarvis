## What changed

<!-- One or two concrete sentences describing the change and why it is needed. -->

## Tests

<!-- List the offline tests added or updated and what they verify. -->

## Checklist

- [ ] Read `AGENTS.md` and `SECURITY.md`
- [ ] No third-party dependencies added
- [ ] Privacy boundaries intact (`PrivacyLintTests`, local speech recognition, confirmations, `KillSwitch`, `strictLocalOnly`)
- [ ] `./scripts/check-public.sh --strict` passes with zero matches
- [ ] `make test` passes offline
- [ ] Disclosed AI assistance if used, and reviewed every changed line
