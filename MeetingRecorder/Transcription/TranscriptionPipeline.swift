import Foundation
import os

final class TranscriptionPipeline {
    private let log = Logger(subsystem: "com.meetingrecorder.app", category: "pipeline")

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

        // 2. Prepare whisper input
        let whisperInput: URL
        if useStereo, let systemURL {
            let systemMono = workDir.appendingPathComponent("system_mono.wav")
            if let trimEnd = micTrimEndSeconds, trimEnd > 0 {
                // Trim the system channel to the same cutoff as the mic so the
                // stereo merge stays aligned.
                try trimAndNormalizeMic(input: systemURL, endSeconds: trimEnd + 1.0, output: systemMono)
            } else {
                try normalizeToMono16k(input: systemURL, output: systemMono)
            }
            let stereo = workDir.appendingPathComponent("stereo.wav")
            try merge(left: systemMono, right: micMono, to: stereo)
            whisperInput = stereo
        } else {
            whisperInput = micMono
        }

        // 3. Transcribe
        let transcriber = WhisperTranscriber()
        let segments = try transcriber.transcribe(
            audioURL: whisperInput,
            modelPath: modelPath,
            mode: mode,
            language: "en",
            workDir: workDir,
            progress: progress
        )
        log.info("pipeline: whisper segments=\(segments.count, privacy: .public)")
        guard !segments.isEmpty else {
            throw NSError(domain: "MeetingRecorder", code: 4, userInfo: [NSLocalizedDescriptionKey: "No transcription produced."])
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
            .appendingPathComponent("MeetingRecorder-drop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let channels = try detectChannels(audioURL)
        let stereo = channels >= 2
        let mode: DiarizationMode = stereo ? .stereo : .tinydiarize
        let modelPath = stereo ? whisperModel.modelPath.path : WhisperModelChoice.tinydiarize.modelPath.path
        log.info("drop pipeline: stereo=\(stereo, privacy: .public) model=\((modelPath as NSString).lastPathComponent, privacy: .public)")

        // Convert to 16 kHz WAV, preserving channel layout.
        let input = workDir.appendingPathComponent("input.wav")
        if stereo {
            try normalizeToStereo16k(input: audioURL, output: input)
        } else {
            try normalizeToMono16k(input: audioURL, output: input)
        }

        let transcriber = WhisperTranscriber()
        let segments = try transcriber.transcribe(
            audioURL: input,
            modelPath: modelPath,
            mode: mode,
            language: "en",
            workDir: workDir,
            progress: progress
        )
        log.info("drop pipeline: whisper segments=\(segments.count, privacy: .public)")
        guard !segments.isEmpty else {
            throw NSError(domain: "MeetingRecorder", code: 4, userInfo: [NSLocalizedDescriptionKey: "No transcription produced."])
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

    // MARK: - Formatting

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

    private func normalizeToStereo16k(input: URL, output: URL) throws {
        try ProcessRunner.run(ToolPaths.ffmpeg, [
            "-y", "-i", input.path,
            "-ar", "16000", "-ac", "2", "-c:a", "pcm_s16le",
            output.path
        ])
    }

    private func merge(left: URL, right: URL, to output: URL) throws {
        try ProcessRunner.run(ToolPaths.ffmpeg, [
            "-y",
            "-i", left.path,
            "-i", right.path,
            "-filter_complex", "[0:a][1:a]amerge=inputs=2[a]",
            "-map", "[a]",
            "-ar", "16000", "-ac", "2", "-c:a", "pcm_s16le",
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
        return Int(stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
    }

    private func write(markdown: String, toDirectory directory: String, studentName: String?) throws -> String {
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
