# Online Class Transcriber

Native macOS menu-bar app for recording online classes (system audio + microphone),
transcribing with speaker diarization, and formatting a readable Markdown transcript.

## Build

Requires Xcode + [xcodegen](https://github.com/yonaskolb/XcodeGen) (both present on this machine).

```bash
xcodegen generate
xcodebuild -project OnlineClassTranscriber.xcodeproj -scheme OnlineClassTranscriber \
  -configuration Debug -derivedDataPath DerivedData build

# run
open DerivedData/Build/Products/Debug/OnlineClassTranscriber.app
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
- **Drag & drop**: drop an audio or video file (mp3, m4a, wav, mp4, mov, …) onto the
  widget to transcribe it without recording. The audio track is extracted via ffmpeg.
- **Student clips**: while recording, tap the flag button in the widget to mark a
  clip start, tap again to mark the end. The student side of that window is
  transcribed live (while recording continues) and shown in a popup; it is also
  saved as `Clip <date>.md` directly in the output directory. Clips are deleted
  automatically after the retention period set in Settings (default 7 days; 0 keeps
  them forever). In single-mic mode the mic window is transcribed instead.
- Menu-bar icon turns red while recording.
- **Auto-stop**: recording stops and transcription begins when the student (system-audio)
  side is silent for 5 minutes (configurable in Settings).
- **Safety backups**: the raw mic/system audio of the last 5 recordings is kept in
  `~/Library/Application Support/OnlineClassTranscriber/Recordings/` in case transcription fails.
- **Student-name filenames**: with "Detect student name" enabled (default on), the app
  runs the transcript through Ollama `gemma` to determine the student's name and names
  the file `Transcript <date> <time> - <Name>.md`. If local detection fails, it falls
  back to the DeepSeek chat API.

### DeepSeek fallback key

The app reads `DEEPSEEK_API_KEY` from the environment first. GUI apps launched from
Finder/Dock don't inherit shell env vars, so a plaintext key file is also supported:

```
~/.config/online-class-transcriber/deepseek_key   # one line: the key only
```

Create that file (no trailing newline) if you want the fallback to work when the app
is launched outside a shell.
