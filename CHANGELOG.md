# Changelog

All releases of VoiceBridge. Versions follow semver; each is a git tag and a GitHub release.

## 2.0.2 — 2026-12-06

- The default vocabulary written on first launch no longer includes a personal cluster host name. An existing `~/.config/voicebridge` is untouched.
- README no longer carries personal machine details.

## 2.0.1 — 2026-12-01

- Ordinary sentences are no longer turned into model names: "I met Juan 2 days ago" stays as spoken instead of becoming "Qwen2 days ago".
- Vocabulary terms that are ordinary words or names (CLIP, BERT) are no longer capitalised everywhere they appear, and terms such as C++ and .NET are now recognised.
- If vocabulary boosting cannot start, your words are still typed (without boosting) and the problem is reported once, instead of the transcript being lost.
- If the microphone disconnects mid-recording, VoiceBridge transcribes what it heard instead of freezing on "Listening…", and no temporary recordings are left behind.
- A quick Control tap followed by ⌃C, ⌃B or ⌃-click no longer starts dictation; the double tap now completes when you let go of Control.
- Typing into iTerm2 no longer freezes the hotkey and on-screen status while iTerm2 (or its permission prompt) responds.

## 2.0.0 — 2026-11-13

- Transcribe with Parakeet on the Neural Engine instead of whisper-cli

## 1.2.2 — 2026-09-23

- Delete the staging bundle after installing

## 1.2.1 — 2026-08-05

- Report accessibility status from the process that can actually see it

## 1.2.0 — 2026-08-02

- Prime model names; add vocabulary budget reporting and --transcribe
- Correct README passages made stale by the delivery and signing changes

## 1.1.0 — 2026-07-31

- Deliver to the focused app; sign with a stable identity

## 1.0.0 — 2026-07-30

- Initial commit: VoiceBridge
