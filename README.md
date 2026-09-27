# Meeting Recorder

Native macOS menu-bar app for recording online classes (system audio + microphone),
transcribing with speaker diarization, and formatting a readable Markdown transcript.

## Build

Requires Xcode + [xcodegen](https://github.com/yonaskolb/XcodeGen) (both present on this machine).

```bash
xcodegen generate
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder \
  -configuration Debug -derivedDataPath DerivedData build

# run
open DerivedData/Build/Products/Debug/MeetingRecorder.app
```

## Dependencies (installed, see AGENTS.md)

- `whisper-cli` (whisper.cpp 1.8.4) — `/opt/homebrew/bin/whisper-cli`
- `ffmpeg` — `/opt/homebrew/bin/ffmpeg`
- `ollama` (optional summary) — `/opt/homebrew/bin/ollama`, model `gemma`
- Whisper GGML models in `~/models/whisper/`

## First use — grant permissions

1. Start recording from the menu-bar icon.
2. Grant **Microphone** access when prompted.
3. For online classes (system audio on), grant **Screen & System Audio Recording**
   (System Settings → Privacy & Security → Screen & System Audio Recording).

## How it works

- **Online class (default)**: system audio (students) captured via ScreenCaptureKit,
  microphone (teacher) via AVAudioEngine. Mixed into a stereo 16 kHz WAV —
  left = system, right = mic — then `whisper-cli -di` splits speakers deterministically.
- **In-person (single mic)**: mono mic → `whisper-cli -tdrz` with the tinydiarize model.
  Speaker turns parsed from `[_TT_]` tokens (the `speaker_turn_next` JSON field is
  unreliable in this build).

## Notes

- Output transcripts land in `~/Documents/MeetingTranscripts` by default (configurable).
- The floating widget is draggable and non-focus-stealing; right-click it for settings.
- Menu-bar icon turns red while recording.
