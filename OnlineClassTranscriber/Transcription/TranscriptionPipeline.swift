import Foundation
import os

/// Thrown when the audio contains no speech. The caller discards the recording
/// silently instead of writing an empty transcript or showing an error.
struct EmptyRecordingError: LocalizedError {
    var errorDescription: String? { "Empty recording — no speech detected." }
}

/// Thrown when a dropped file has no audio track (e.g. a silent video).
struct NoAudioStreamError: LocalizedError {
    var errorDescription: String? { "No audio track found in file." }
}

final class TranscriptionPipeline {
    private let log = Logger(subsystem: "com.onlineclasstranscriber.app", category: "pipeline")

    func run(
        micURL: URL,
        systemURL: URL?,
        micTrimEndSeconds: TimeInterval? = nil,
        whisperModel: WhisperModelChoice,
        speakerLabels: [String],
        includeTimestamps: Bool,
        generateSummary: Bool,
        detectStudentName: Bool,
        outputDirectory: String,
        workDir: URL,
        progress: @escaping (Double) -> Void
    ) throws -> String {
        // Fall back to mic-only (tinydiarize) when no system audio was captured.
        let useStereo = systemURL != nil
        let mode: DiarizationMode = useStereo ? .stereo : .tinydiarize
        let modelPath = useStereo ? whisperModel.modelPath.path : WhisperModelChoice.tinydiarize.modelPath.path
        log.info("pipeline start: useStereo=\(useStereo, privacy: .public) model=\((modelPath as NSString).lastPathComponent, privacy: .public)")

        // 1. Normalize mic to 16 kHz mono (optionally trimmed to student silence).
        let micMono = workDir.appendingPathComponent("mic_mono.wav")
        if let trimEnd = micTrimEndSeconds, trimEnd > 0, useStereo {
            // Keep the last student sound + a short grace period; drop trailing
            // teacher audio that came after the student went quiet.
            try trimAndNormalizeMic(input: micURL, endSeconds: trimEnd + 1.0, output: micMono)
            log.info("pipeline: mic trimmed to \(trimEnd + 1.0, privacy: .public)s")
        } else {
            try normalizeToMono16k(input: micURL, output: micMono)
        }
        log.info("pipeline: mic normalized")

        // 2. Normalize system audio to mono (optional)
        var systemMono: URL?
        if useStereo, let systemURL {
            let url = workDir.appendingPathComponent("system_mono.wav")
            if let trimEnd = micTrimEndSeconds, trimEnd > 0 {
                // Trim the system channel to the same cutoff as the mic so the
                // two channels stay aligned when merged by timestamp.
                try trimAndNormalizeMic(input: systemURL, endSeconds: trimEnd + 1.0, output: url)
            } else {
                try normalizeToMono16k(input: systemURL, output: url)
            }
            systemMono = url
        }

        // 3. Transcribe
        let transcriber = WhisperTranscriber()
        let segments: [WhisperSegment]
        if let systemMono {
            // Transcribe each channel independently. whisper.cpp's `-di` flag
            // transcribes the mono downmix and only guesses the speaker from
            // channel energy, which drops the quieter channel (the student).
            segments = try transcriber.transcribeStereoSplit(
                systemURL: systemMono,
                micURL: micMono,
                modelPath: modelPath,
                language: "en",
                workDir: workDir,
                progress: progress
            )
        } else {
            segments = try transcriber.transcribe(
                audioURL: micMono,
                modelPath: modelPath,
                mode: mode,
                language: "en",
                workDir: workDir,
                progress: progress
            )
        }
        log.info("pipeline: whisper segments=\(segments.count, privacy: .public)")
        guard containsSpeech(segments) else {
            log.info("pipeline: empty recording — no speech, discarding")
            throw EmptyRecordingError()
        }

        // 4. Format, summarize, write
        return try renderAndWrite(
            segments: segments,
            mode: mode,
            speakerLabels: speakerLabels,
            includeTimestamps: includeTimestamps,
            generateSummary: generateSummary,
            detectStudentName: detectStudentName,
            outputDirectory: outputDirectory
        )
    }

    /// Transcribes a user-dropped audio file (mp3/m4a/wav/…).
    /// Stereo files use channel-split diarization; mono files use tinydiarize.
    func runDropped(
        audioURL: URL,
        whisperModel: WhisperModelChoice,
        speakerLabels: [String],
        includeTimestamps: Bool,
        generateSummary: Bool,
        detectStudentName: Bool,
        outputDirectory: String,
        progress: @escaping (Double) -> Void
    ) throws -> String {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OnlineClassTranscriber-drop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let channels = try detectChannels(audioURL)
        let stereo = channels >= 2
        let mode: DiarizationMode = stereo ? .stereo : .tinydiarize
        let modelPath = stereo ? whisperModel.modelPath.path : WhisperModelChoice.tinydiarize.modelPath.path
        log.info("drop pipeline: stereo=\(stereo, privacy: .public) model=\((modelPath as NSString).lastPathComponent, privacy: .public)")

        // Convert to 16 kHz WAV; stereo files get each channel transcribed
        // independently, mono files use tinydiarize.
        let transcriber = WhisperTranscriber()
        let segments: [WhisperSegment]
        if stereo {
            let left = workDir.appendingPathComponent("left.wav")
            let right = workDir.appendingPathComponent("right.wav")
            try splitChannels(input: audioURL, left: left, right: right)
            segments = try transcriber.transcribeStereoSplit(
                systemURL: left,
                micURL: right,
                modelPath: modelPath,
                language: "en",
                workDir: workDir,
                progress: progress
            )
        } else {
            let input = workDir.appendingPathComponent("input.wav")
            try normalizeToMono16k(input: audioURL, output: input)
            segments = try transcriber.transcribe(
                audioURL: input,
                modelPath: modelPath,
                mode: mode,
                language: "en",
                workDir: workDir,
                progress: progress
            )
        }
        log.info("drop pipeline: whisper segments=\(segments.count, privacy: .public)")
        guard containsSpeech(segments) else {
            log.info("drop pipeline: empty recording — no speech, discarding")
            throw EmptyRecordingError()
        }

        return try renderAndWrite(
            segments: segments,
            mode: mode,
            speakerLabels: speakerLabels,
            includeTimestamps: includeTimestamps,
            generateSummary: generateSummary,
            detectStudentName: detectStudentName,
            outputDirectory: outputDirectory
        )
    }

    /// Transcribes a student clip already extracted to a native-rate WAV.
    /// No diarization — the clip is a single speaker (the student side).
    func transcribeClip(
        rawClipURL: URL,
        startSeconds: TimeInterval,
        endSeconds: TimeInterval,
        whisperModel: WhisperModelChoice,
        outputDirectory: String,
        progress: @escaping (Double) -> Void
    ) throws -> StudentClip {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OnlineClassTranscriber-clip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let mono = workDir.appendingPathComponent("clip_mono.wav")
        try normalizeToMono16k(input: rawClipURL, output: mono)

        let transcriber = WhisperTranscriber()
        let segments = try transcriber.transcribeMono(
            audioURL: mono,
            modelPath: whisperModel.modelPath.path,
            language: "en",
            workDir: workDir,
            progress: progress
        )

        let text = segments
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !text.isEmpty else { throw EmptyRecordingError() }

        let outputPath = try writeClip(
            text: text,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            toDirectory: outputDirectory
        )
        return StudentClip(
            text: text,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            outputPath: outputPath
        )
    }

    // MARK: - Formatting

    /// True when at least one segment carries non-whitespace text.
    private func containsSpeech(_ segments: [WhisperSegment]) -> Bool {
        segments.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func renderAndWrite(
        segments: [WhisperSegment],
        mode: DiarizationMode,
        speakerLabels: [String],
        includeTimestamps: Bool,
        generateSummary: Bool,
        detectStudentName: Bool,
        outputDirectory: String
    ) throws -> String {
        let formatter = TranscriptFormatter()
        var markdown = formatter.format(
            segments: segments,
            options: .init(speakerLabels: speakerLabels, includeTimestamps: includeTimestamps, mode: mode)
        )

        if generateSummary {
            if let summary = OllamaSummarizer().summarize(transcript: markdown) {
                markdown += "\n\n## Summary\n\n\(summary)\n"
            }
        }

        let studentName = detectStudentName ? StudentNameExtractor().extractName(from: markdown) : nil
        return try write(markdown: markdown, toDirectory: outputDirectory, studentName: studentName)
    }

    // MARK: - ffmpeg helpers

    private func normalizeToMono16k(input: URL, output: URL) throws {
        try ProcessRunner.run(ToolPaths.ffmpeg, [
            "-y", "-i", input.path,
            "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le",
            output.path
        ])
    }

    /// Splits a stereo file into two mono 16 kHz channels (left, right).
    private func splitChannels(input: URL, left: URL, right: URL) throws {
        try ProcessRunner.run(ToolPaths.ffmpeg, [
            "-y", "-i", input.path,
            "-af", "pan=mono|c0=c0",
            "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le",
            left.path
        ])
        try ProcessRunner.run(ToolPaths.ffmpeg, [
            "-y", "-i", input.path,
            "-af", "pan=mono|c0=c1",
            "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le",
            right.path
        ])
    }

    /// Trims the mic to `endSeconds` then normalizes to 16 kHz mono. Used when the
    /// recording was cut off by student silence: trailing teacher audio is dropped.
    private func trimAndNormalizeMic(input: URL, endSeconds: TimeInterval, output: URL) throws {
        try ProcessRunner.run(ToolPaths.ffmpeg, [
            "-y", "-i", input.path,
            "-t", String(format: "%.3f", endSeconds),
            "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le",
            output.path
        ])
    }

    private func detectChannels(_ url: URL) throws -> Int {
        let (stdout, _) = try ProcessRunner.run(ToolPaths.ffprobe, [
            "-v", "error",
            "-select_streams", "a:0",
            "-show_entries", "stream=channels",
            "-of", "default=noprint_wrappers=1:nokey=1",
            url.path
        ])
        let value = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let channels = Int(value) else {
            throw NoAudioStreamError()
        }
        return channels
    }

    private func write(
        markdown: String,
        toDirectory directory: String,
        studentName: String?
    ) throws -> String {
        let dir = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        let stamp = formatter.string(from: Date())
        let name: String
        if let student = studentName.map(sanitize), !student.isEmpty {
            name = "Transcript \(stamp) - \(student).md"
        } else {
            name = "Transcript \(stamp).md"
        }
        let url = dir.appendingPathComponent(name)
        try markdown.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    /// Writes a short clip transcript as a Markdown file and returns its path.
    private func writeClip(
        text: String,
        startSeconds: TimeInterval,
        endSeconds: TimeInterval,
        toDirectory directory: String
    ) throws -> String {
        let dir = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        let stamp = formatter.string(from: Date())
        let start = TranscriptFormatter.formatTimestamp(ms: Int(startSeconds * 1000))
        let end = TranscriptFormatter.formatTimestamp(ms: Int(endSeconds * 1000))

        let markdown = "# Student clip \(stamp)\n\n**[\\(start) – \\(end)]**\n\n\(text)\n"
        let url = dir.appendingPathComponent("Clip \(stamp).md")
        try markdown.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    /// Makes a name safe for a macOS filename.
    private func sanitize(_ name: String) -> String {
        let forbidden: Set<Character> = ["/", ":", "\0"]
        var s = String(name.filter { !forbidden.contains($0) })
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if s.count > 60 { s = String(s.prefix(60)) }
        return s
    }
}
