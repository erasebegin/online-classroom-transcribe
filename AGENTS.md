# AGENTS.md — Online Class Transcriber

A native macOS menu-bar app that records a meeting/class (system audio + microphone),
transcribes it with speaker diarization, and formats the result into a readable
transcript. Built for an English teacher running online classes.

---

## 1. Project decisions (locked — do not revisit without asking)

| Decision | Choice |
|---|---|
| Language | **Swift** (macOS native) |
| UI | **Menu bar app + floating record widget** |
| Transcription engine | **whisper.cpp** (`whisper-cli` subprocess) |
| System audio capture | **ScreenCaptureKit** (no BlackHole, no virtual audio device) |
| Microphone capture | **AVAudioEngine / CoreAudio** |
| Speaker diarization | **Stereo channel split** (system audio = one channel, mic = other) for online classes; **tinydiarize** fallback for single-mic in-person |
| Post-processing (optional) | **Ollama** (`gemma`) for summary/action items |
| Project location | `~/Code/PERSONAL/meeting-recorder` |

---

## 2. Environment facts (verified on this machine)

- macOS 26.6.2 (Apple Silicon, M-series) — ScreenCaptureKit fully supported.
- **whisper.cpp** installed at `/opt/homebrew/bin/whisper-cli`.
- **ffmpeg** installed at `/opt/homebrew/bin/ffmpeg`.
- **ffprobe** at `/opt/homebrew/bin/ffprobe`.
- **Ollama** installed at `/opt/homebrew/bin/ollama`, with model `gemma:latest`.
- Whisper models (GGML) live in `~/models/whisper/`:
  - `ggml-small.bin`
  - `ggml-medium.bin`
  - `ggml-large-v3-turbo.bin`
  - `ggml-small.en-tdrz.bin` ← **tinydiarize (diarization) model**
- Python 3.14 available at `/opt/homebrew/bin/python3` (not required for the app itself).

---

## 3. What the app does (functional spec)

### 3.1 Core flow
1. User clicks the menu-bar icon (or the floating widget) to **start recording**.
2. The app captures **system audio** (all remote participants) and **microphone**
   simultaneously.
3. During recording, a **floating widget** shows recording state + elapsed time.
4. On stop, the app runs transcription + diarization and produces a formatted transcript.

### 3.2 Floating record widget
- A small always-on-top, draggable window showing:
  - A pulsing/colored **recording indicator**.
  - **Elapsed time** (mm:ss, live-updating).
  - A stop button.
- Should not steal focus; visible while other apps (video-call app) are in use.

### 3.3 Menu bar item
- Shows recording state (icon changes color/state while recording).
- When the widget is **active/highlighted**, clicking the menu-bar item reveals
  the **settings panel** (see below).

### 3.4 Settings panel
Accessed by **right-clicking the floating widget** OR **clicking the menu-bar item
while the widget is active**. Contains at least:
- Microphone device selector.
- System-audio capture toggle (on for online classes, off for in-person).
- Whisper model selector (small / medium / large-v3-turbo).
- Diarization mode: **stereo-split** (default) vs **tinydiarize** (single-mic).
- Output directory for transcripts.
- Speaker labels (default "Teacher" / "Student", editable).
- Optional: "generate summary" toggle (Ollama/gemma).

---

## 4. Audio pipeline (critical)

### 4.1 Online class (system audio + mic) — primary case
Capture **two separate audio streams**:
- **System audio** via `ScreenCaptureKit` (`SCStream` with audio capture enabled).
- **Microphone** via `AVAudioEngine`.

Mix them into a **stereo** 16 kHz WAV for transcription:
- **Left channel = system audio** (remote participants / students).
- **Right channel = microphone** (the teacher).

Rationale: whisper.cpp's `-di` (stereo diarization) then splits left/right channels
as two speakers — deterministic, 100% reliable, no ML diarization needed.

### 4.2 In-person (single mic) — fallback
Record mono from the mic, then transcribe with the tinydiarize model
(`ggml-small.en-tdrz.bin` + `-tdrz` flag). Two-speaker only; accuracy depends on
voice separation and non-overlapping speech.

### 4.3 Permissions (must request at first use, with clear UX)
- **Microphone** (`.audioInput`).
- **Screen & System Audio Recording** (ScreenCaptureKit requires user grant).
  - The app should detect denial and explain how to enable in System Settings.

---

## 5. Transcription + diarization details

### 5.1 Stereo split (online) — per-channel transcription

**Do NOT use whisper.cpp's `-di` flag.** Despite its name, `-di` does NOT
separate the left/right channels. It transcribes the *mono downmix* (both
channels summed) and only labels each segment by which channel is *louder*
(energy). With a quiet remote speaker (the student) that drops or mislabels
their speech into the teacher section.

Instead, transcribe each channel independently, then merge by timestamp:

```
# system audio (remote participants) → "Student" side
/opt/homebrew/bin/whisper-cli \
  -m ~/models/whisper/ggml-medium.bin \
  -f /path/to/system_mono.wav \
  -l en \
  -ojf \
  -of /path/to/system_out

# mic (teacher) → "Teacher" side
/opt/homebrew/bin/whisper-cli \
  -m ~/models/whisper/ggml-medium.bin \
  -f /path/to/mic_mono.wav \
  -l en \
  -ojf \
  -of /path/to/mic_out
```
- Tag system-channel segments `speaker = "0"` (→ Student), mic segments
  `speaker = "1"` (→ Teacher), merge both lists, sort by `offsets.from`.
- `-ojf` produces full JSON with per-segment timestamps; parse `transcription[]`.
- Cost: two whisper passes instead of one (≈2× transcription time), but it is
  the only correct way to split two speakers across stereo channels.

> Note: media the teacher plays (videos, audio files) also comes through system
> audio, so it will appear in the Student section. This is inherent to the
> channel-split design (student side = everything on the system channel).

### 5.2 Tinydiarize (in-person)
```
/opt/homebrew/bin/whisper-cli \
  -m ~/models/whisper/ggml-small.en-tdrz.bin \
  -tdrz \
  -f /path/to/mono.wav \
  -l en \
  -ojf \
  -of /path/to/output_base
```
- Speaker turns are detected by the model; in the full JSON (`-ojf`), each segment
  carries a `[_TT_nnn]` token in its `tokens[]` array. A `_TT_` token at the end
  of a segment means the **next** segment is the other speaker (2-speaker model).
- Do **not** rely on the `speaker_turn_next` boolean field — it is unreliable in
  this whisper.cpp build. Parse the `_TT_` tokens directly.

### 5.3 Input format requirement
`whisper-cli` needs 16 kHz WAV. Convert any captured audio via ffmpeg first:
```
ffmpeg -y -i input.m4a -ar 16000 -ac 2 output.wav
```

---

## 6. Output format

Produce a **Markdown transcript** like:

```
# Meeting transcript — 2026-09-26 12:30

**Teacher** (right channel / mic)
[00:00:00] Good morning class, today we'll talk about relationships.
[00:00:06] It means the connection between two people.

**Student** (left channel / system audio)
[00:00:03] What does relationship mean exactly?
[00:00:08] Oh I see, thank you.
```

- Group consecutive segments per speaker into paragraphs.
- Timestamps optional (setting toggle).
- Save as `.md` in the configured output directory, named by date/time.

### Optional summary (Ollama/gemma)
If enabled, pipe the transcript to Ollama and append a short summary + action items:
```
ollama run gemma "Summarize this class transcript and list action items: <transcript>"
```

---

## 7. Architecture guidance

- **SwiftUI** for the floating widget and settings panel is fine; **AppKit** may be
  needed for the menu-bar item (`NSStatusItem`) and always-on-top floating window
  (`NSWindow` with `.floating` level).
- Keep the audio-capture layer separate from the UI; it must survive app focus changes.
- Whisper/ffmpeg/Ollama are invoked as **subprocesses** (they are the installed
  binaries — do not reimplement or bundle them).
- Prefer a single app target. No third-party package dependencies unless strictly
  necessary; if needed, prefer SPM over CocoaPods.
- Handle long recordings: run transcription **off the main thread**, show progress.

---

## 8. Build order (suggested milestones)

1. Menu-bar app skeleton + `NSStatusItem` + recording-state icon.
2. Microphone capture (AVAudioEngine) → 16 kHz mono WAV.
3. System-audio capture (ScreenCaptureKit) + stereo mixing with mic.
4. Floating record widget (state + elapsed time).
5. whisper.cpp integration: per-channel stereo transcription → Markdown output.
6. Settings panel + persistence (UserDefaults).
7. Tinydiarize fallback for single-mic mode.
8. (Optional) Ollama summary step.
9. Permissions UX and error handling.

---

## 9. Reference: prototype

A working Python prototype exists at
`~/.openclaw/workspace/scripts/class-transcribe.py`. It demonstrates the
whisper-cli invocation, the `_TT_`-token parsing for tinydiarize, and the Markdown
formatting logic. **Port its logic to Swift; do not shell out to this script.**

---

## 10. Notes / gotchas

- **`whisper-cli -di` is misleading** — it does NOT split stereo channels. It
  transcribes the mono downmix and labels segments by channel *energy*, which
  drops/mislabels the quieter channel. Use per-channel transcription instead
  (see §5.1).
- whisper.cpp's `speaker_turn_next` JSON field is unreliable in the installed
  build — parse `_TT_` tokens instead (see §5.2).
- `whisper-cli` only reads WAV; always convert via ffmpeg first.
- ScreenCaptureKit system-audio capture requires the "Screen & System Audio
  Recording" permission and does NOT require capturing video frames.
- The stereo-split approach assumes **exactly two** logical speakers
  (teacher vs. everyone-else). If a future requirement needs >2 speakers, that
  requires a different diarization strategy — flag it rather than silently
  degrading.
