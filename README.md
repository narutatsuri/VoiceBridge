# VoiceBridge

Double-tap **Control**, speak, double-tap again. The transcript is typed into
whatever holds keyboard focus — so in an SSH terminal it lands in the remote tmux
pane running Claude Code, and in an editor it lands at the cursor.

Built 2026-07-30. No menu bar icon, no Dock tile; it behaves like Dictation.

## The problem it solves

When Claude Code runs on a remote server, which has no microphone, voice input has
to happen locally and only *text* crosses the wire. macOS Dictation can do that — it types into
the focused terminal — but it mangles technical vocabulary, most notably rendering
`tmux` as `TX`.

The current backend is **Parakeet Ultra**, running locally through FluidAudio
0.18.3 and Core ML on the Apple Neural Engine. The recognition models stay loaded
between utterances. Technical vocabulary uses a separate Parakeet CTC 110M
acoustic rescorer; existing literal fix-ups are the final pass.

## Build & install

```sh
./build.sh   # compiles, prepares models, installs, launches
```

Requires Command Line Tools with Swift 6.2+; the app keeps Swift 5 language mode.
There is no Python runtime or external transcription CLI. The package opts out of
FluidAudio's text-to-speech, diarization, and NeMo normalization subsystems.

Models live under `~/Library/Application Support/VoiceBridge/Models/`, outside the
repo. `--prepare-models` installs and warms Parakeet Ultra, Silero VAD, and the CTC
vocabulary model. The first installation needs network access; dictation runs locally.

### Silence and non-speech audio

Unavailable or suspended microphones are rejected before recording. A microphone
that remains visible but produces digital silence (for example with the laptop lid
closed) is rejected before recognition. Native Silero VAD checks for speech, using
padding to preserve word boundaries and short replies. Gaps within an utterance
remain intact so acoustic rescoring uses the correct audio timestamps.

Sound-effect captions such as `[typing]`, `[Keyboard clicking]`, `[BLANK_AUDIO]`,
and parenthetical `(typing)` are discarded before delivery. All square-bracket
annotations are treated as captions; ordinary parenthetical speech is preserved.
Empty results show “No speech detected” and insert nothing.

## Signing — why it is not ad-hoc

Ad-hoc signing (`codesign --sign -`) gives a designated requirement of a bare
`cdhash H"…"` of the binary, so **every rebuild invalidated the Accessibility
grant** — and the row in System Settings kept displaying as *enabled* while the app
silently received no key events, which made it look like a permissions bug rather
than a signing one. That cost a long detour on 2026-07-30.

The app is now signed with a fixed self-signed certificate, so the requirement is

```
identifier "local.voicebridge" and certificate root = H"76253e91…"
```

The hash is the *certificate*, not the binary. Verified by building twice: the
cdhash changed (`5533…` → `9355…`) while the requirement stayed identical.
**Rebuilds no longer require re-granting.**

```sh
./Tools/make-signing-identity.sh    # once per machine; build.sh picks it up
```

The certificate deliberately is **not** added to the trust store — `codesign`
accepts an untrusted self-signed identity, and skipping trust settings avoids
a password prompt. `CSSMERR_TP_NOT_TRUSTED` beside it in
`security find-identity` is expected. macOS will ask once for permission to let
`codesign` use the key; choose *Always Allow*.

`build.sh` falls back to ad-hoc with a warning if the identity is missing. If you
ever do land back in the stale-row state, the escape is
`tccutil reset Accessibility local.voicebridge`, then re-grant.

## Files

| File | Role |
|---|---|
| `DoubleTapMonitor.swift` | double-tap detection; `process(flags:at:)` is deliberately free of `NSEvent` so it can be unit-tested |
| `Recorder.swift` | `AVAudioRecorder` straight to 16 kHz mono PCM — what whisper wants, no resampling |
| `Transcriber.swift` | silence guard, caption filtering, final literal fix-ups |
| `ModelNames.swift` | contextual aliases and spoken model/version/parameter identifiers |
| `SpeechEngine.swift` | resident Parakeet Ultra, native Silero VAD, acoustic vocabulary boosting |
| `Delivery.swift` | keystroke synthesis into the focused app, plus the iTerm2 fallback |
| `HUD.swift` | the floating indicator; non-activating so it never steals focus |
| `VoiceStore.swift` | coordinator |
| `Config.swift` | paths and the on-disk defaults |

## Configuration

Plain text, re-read on **every** transcription — edit and the next utterance uses it,
no rebuild:

- `~/.config/voicebridge/vocabulary.txt` — canonical technical terms for acoustic boosting. Comma-separated
  entries and category labels such as `Models:` are supported. Add jargon here first.
- `~/.config/voicebridge/replacements.txt` — literal `wrong => right` fix-ups,
  case-insensitive and whole-word. Rules also provide pronunciation aliases
  to acoustic boosting when the right-hand side is in the vocabulary.

Fix a recurring mis-transcription by adding it to `vocabulary.txt`; if it persists,
add a rule to `replacements.txt`.

### Technical terms and pronunciation aliases

The term list is re-read for every utterance, with no Whisper prompt token limit.
Keep it focused: names such as `Qwen`, `Olmo`, `tmux`, `sbatch`, and your own
host names belong here. Category labels are ignored, duplicates are removed, and canonical
spelling is retained.

For a recurring pronunciation error, add a fix-up such as `Quinn => Qwen`.
If `Qwen` is in the vocabulary, `Quinn` also becomes an alias for the acoustic
rescorer. The final whole-word replacement remains as a safety net.

Acoustic rescoring uses conservative dictation thresholds (`cbw: 0`, similarity
`0.7`): a technical term should win on sound, rather than replace a correctly
recognized ordinary word simply because it is on the list.

Final spelling normalization preserves the vocabulary's case (`TMUX` → `tmux`,
`qwen3` → `Qwen3`). Aliases observed with Parakeet, including `quin` / `quint` for
`Qwen`, are in the normal replacement file and remain editable.

### Ambiguous names and full model identifiers

Put ambiguous mishearings in `vocabulary.txt` with `<-`, rather than making them
unconditional replacements:

```text
Qwen <- Juan, Cuban, Bueno, Coin
```

These aliases apply to standalone name dictation, names followed by a model
version, and clear technical uses such as “load Juan” or “the Coin tokenizer.”
Ordinary sentences such as “I met Juan yesterday” and “Cuban food is good” are
preserved. A standalone “Juan” is intentionally biased toward `Qwen`; remove the
alias if that tradeoff gets in the way. Contextual aliases stay separate from
the acoustic rescorer's unconditional pronunciation aliases.

List complete identifiers you use, such as `Qwen3.5-9B` and `Qwen3-6B`, alongside
the family name. The normalizer then handles spoken numbers and “billion” as `B`:
the reported “Coin 3.5i billion” becomes `Qwen3.5-9B`, and “Coin three, six billion”
becomes `Qwen3-6B`. It uses listed identifiers rather than guessing an unknown
parameter count. Existing technical replacement rules also work immediately
before digits, so an alias such as `Quinn3.5` no longer misses a word boundary.

`VOICEBRIDGE_CONFIG_DIR` can select an isolated configuration directory for CLI
regression tests. Normal application launches use `~/.config/voicebridge`.

### Testing a vocabulary change without speaking

```sh
VoiceBridge --transcribe /path/to/clip.wav
```

Runs a `.wav` through the real pipeline — speech detection, acoustic boosting,
and replacement rules included — and
prints the result. To make a clip without a microphone:

```sh
say -v Samantha -o /tmp/t.aiff "compare olmo two and kwen three"
afconvert -f WAVE -d LEI16@16000 -c 1 /tmp/t.aiff /tmp/t.wav
VoiceBridge --transcribe /tmp/t.wav
```

Synthesised speech is not a substitute for your own voice, but it is a fast way to
check recognition and the vocabulary configuration.

## Commands

With no menu bar item, these replace what would have been menu commands:

```sh
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --status
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --selftest
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --target focused
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --target iterm
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --transcribe clip.wav
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --transcribe clip1.wav clip2.wav --timing
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --transcribe clip.wav --raw
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --prepare-models
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --enable-login-item
/Applications/VoiceBridge.app/Contents/MacOS/VoiceBridge --disable-login-item
pkill -x VoiceBridge
```

`--timing` warms the resident models once, then prints one JSON result per file
with elapsed transcription time. `--raw` skips acoustic boosting and literal
fix-ups for comparison. Both still reject silence and use speech detection.
`--selftest` checks hotkey detection, caption filtering, and vocabulary parsing
without recording audio or sending keystrokes.

`--status` reads the GUI process's own Accessibility/hotkey report. A direct TCC
check from the CLI would measure the responsible terminal rather than VoiceBridge.

## Maintenance notes

**The built-in Dictation shortcut must stay off** (System Settings › Keyboard ›
Dictation › Shortcut → Off). If both are bound to double-tap Control, Dictation grabs
the microphone first and VoiceBridge records silence.

**Delivery has two modes**, in `Delivery.swift`:

| `--target` | Behaviour |
|---|---|
| `focused` *(default)* | synthesises keystrokes into whatever holds keyboard focus, wherever the cursor is — the same model as Dictation |
| `iterm` | always the current iTerm2 session, regardless of what is frontmost |

`iterm` was the original default and it was wrong: dictating while typing in VS Code
on another display silently delivered the text into a terminal instead. Focus-following
is what people actually expect. `iterm` survives as an opt-in for the genuine case it
serves — dictating into a terminal while reading something else — but it will happily
type into a window you are not looking at.

`focused` posts `CGEvent`s with `keyboardSetUnicodeString`, which needs Accessibility —
already required for the hotkey, so no extra permission. Two details that matter:
event flags are cleared explicitly (a still-held Control would otherwise turn the text
into control codes), and long transcripts are chunked, because a single event carries
only a short run of UTF-16 units reliably. Chunking iterates `Character`s so surrogate
pairs are never split.

The HUD confirmation names the destination — "→ Visual Studio Code · <text>" — which is
the quickest way to notice text going somewhere unexpected.

**Chord rejection matters.** Typing `⌃C` must never start a recording.
`DoubleTapMonitor` fires on the second Control *release*, not the second press, and
only if no key or mouse button was pressed in between: a `keyDown`/`mouseDown`
monitor sets a `wasChord` flag while Control is held and cancels a pending first tap
otherwise. So a quick tap followed by ⌃C, ⌃B or ⌃-click is a chord, not a trigger.
Covered by `--selftest`; run it after touching that state machine.

**Never lose a transcript.** If delivery fails, the text goes to the clipboard and the
HUD says so. Preserve that.

Permissions required: **Accessibility** (bare-modifier double-taps cannot use the
permission-free Carbon hotkey API), **Microphone**, and **Automation → iTerm2**.

## Backend validation — 2026-11-13

Checked the real Parakeet Ultra + CTC + VAD pipeline on 14 file cases: technical
phrases, ordinary speech, a short reply, a longer paragraph, quiet/padded/resampled
speech, silence, noise, and simulated typing. Qwen (including 2.5/3), Olmo,
DeepSeek, PyTorch, CUDA, HuggingFace, tmux, sbatch, and a cluster host name were preserved
after boosting and the editable fix-ups. “Queen” was not changed into “Qwen.”

Warm per-utterance time on an Apple silicon Mac was about 0.04–0.22 s for
speech clips up to 17 s, including VAD, rescoring, and final cleanup; model loading
is excluded. Twenty-one self-checks cover hotkeys, cleanup, and vocabulary parsing.
The speech fixtures used system TTS, so these checks do not establish accuracy
for a real voice. One ordinary homophone remained wrong: “queue the next job”
became “cue the next job.” No global cue/queue replacement was added.

### Qwen recognition follow-up

Real dictation feedback included “Juan”, “Cuban”, “Bueno”, “Coin 3.5i billion”
for `Qwen3.5-9B`, and “Coin three, six billion” for `Qwen3-6B`. These reported
transcripts are now regression cases for contextual correction and identifier
formatting. The self-test suite has 50 checks, including ordinary names, food,
coins, possessives, unknown parameter sizes, and aliases attached to digits.

Fourteen synthesized audio fixtures exercised the real recognition pipeline
with an isolated config. The two complete identifiers came through correctly;
spoken sentences about Juan, Cuban food, and coins were preserved, and silence /
typing stayed empty. Synthetic bare “Juan” and “Bueno” were heard as “One” and
“We know”, illustrating why a system voice does not validate a real speaker's
pronunciation. No broad one/when/we-know replacement was added. The fix corrects
the observed output forms; live voice feedback remains the final check.
