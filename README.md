# VoiceBridge

Double-tap **Control**, speak, double-tap again. The transcript is typed into the
current iTerm2 session — which, over SSH, lands in the remote tmux pane running
Claude Code.

Built 2026-07-30. No menu bar icon, no Dock tile; it behaves like Dictation.

## The problem it solves

Claude Code runs on `della-pli`, which has no microphone, so voice input has to happen
locally and only *text* crosses the wire. macOS Dictation can do that — it types into
the focused terminal — but it mangles technical vocabulary, most notably rendering
`tmux` as `TX`.

Measured, on *"open a new tmux pane and run sbatch on della-pli"*:

| | Output |
|---|---|
| macOS Dictation | `TX` ✗ |
| whisper alone | `Open a new Tmux pane and run Spatch on Dellaplee.` |
| \+ vocabulary priming | `open a new tmux pane and run spatch on della-pli` |
| \+ fix-up rules | `open a new tmux pane and run sbatch on della-pli` ✓ |

Hence three layers, all of which are load-bearing.

## Build & install

```sh
brew install whisper-cpp     # provides whisper-cli
./build.sh                   # downloads the model if absent, installs, launches
```

The model (`ggml-small.en.bin`, 465 MB) lives in
`~/Library/Application Support/VoiceBridge/`, never in the repo.

## ⚠️ Rebuilding breaks the Accessibility grant — read this first

The app is **ad-hoc signed**, so its designated requirement is a bare
`cdhash H"…"` of the binary. Every rebuild produces a new hash, TCC stops matching,
and the app silently stops receiving key events — while the row in
System Settings still shows as **enabled**. Ticking it does nothing. This wasted
considerable time on 2026-07-30.

**The ritual, every single time you rebuild:**

```sh
tccutil reset Accessibility local.voicebridge   # purge the stale row
./build.sh
open /Applications/VoiceBridge.app             # grant when prompted
```

To end this permanently, re-sign with a stable self-signed code-signing identity
instead of ad-hoc. The requirement becomes identity-based rather than hash-based and
grants survive rebuilds. Not done yet — it needs keychain trust settings and a
password prompt.

## Files

| File | Role |
|---|---|
| `DoubleTapMonitor.swift` | double-tap detection; `process(flags:at:)` is deliberately free of `NSEvent` so it can be unit-tested |
| `Recorder.swift` | `AVAudioRecorder` straight to 16 kHz mono PCM — what whisper wants, no resampling |
| `Transcriber.swift` | `whisper-cli` invocation, `--prompt` priming, fix-up rules, and iTerm2 delivery |
| `HUD.swift` | the floating indicator; non-activating so it never steals focus |
| `VoiceStore.swift` | coordinator |
| `Config.swift` | paths and the on-disk defaults |

## Configuration

Plain text, re-read on **every** transcription — edit and the next utterance uses it,
no rebuild:

- `~/.config/voicebridge/vocabulary.txt` — terms fed to whisper as context. This is
  what turns `dellaplee` into `della-pli`. Add project jargon here first.
- `~/.config/voicebridge/replacements.txt` — literal `wrong => right` fix-ups,
  case-insensitive and whole-word, for whatever priming still misses.

Fix a recurring mis-transcription by adding it to `vocabulary.txt`; if it persists,
add a rule to `replacements.txt`.

## Commands

With no menu bar item, these replace what would have been menu commands:

```sh
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --status
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --selftest
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --enable-login-item
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --disable-login-item
pkill -x VoiceBridge
```

**Known wart:** the `accessibility trusted:` line printed by `--status` is unreliable.
Run from a shell, macOS attributes the TCC check to the responsible process — iTerm2 —
not to VoiceBridge, so it reports `false` regardless of what is actually granted.
**Trust the HUD instead**: "Ready — double-tap Control" on launch means the monitor is
running. Fixing this properly means having the GUI process write its own status file;
deliberately deferred, because deploying it costs an Accessibility re-grant.

## Maintenance notes

**The built-in Dictation shortcut must stay off** (System Settings › Keyboard ›
Dictation › Shortcut → Off). If both are bound to double-tap Control, Dictation grabs
the microphone first and VoiceBridge records silence.

**Delivery is iTerm2-specific.** It uses iTerm2's scripting command — documented as
"send text as though it was typed" — which needs no Accessibility permission and works
even when iTerm2 is not frontmost. Switching terminals means rewriting
`Delivery.send`; Terminal.app has no equivalent, so the fallback there would be
`tmux send-keys` over a multiplexed SSH connection, or CGEvent keystroke injection
(which *would* need Accessibility).

**Chord rejection matters.** Typing `⌃C` must never start a recording.
`DoubleTapMonitor` tracks a `wasChord` flag set by a `keyDown` monitor. Covered by
`--selftest`; run it after touching that state machine.

**Never lose a transcript.** If delivery fails, the text goes to the clipboard and the
HUD says so. Preserve that.

Permissions required: **Accessibility** (bare-modifier double-taps cannot use the
permission-free Carbon hotkey API), **Microphone**, and **Automation → iTerm2**.
