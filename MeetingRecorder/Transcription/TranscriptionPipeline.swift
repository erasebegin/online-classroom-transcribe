import Foundation
import os

final class TranscriptionPipeline {
    private let log = Logger(subsystem: "com.meetingrecorder.app", category: "pipeline")

    func run(
        micURL: URL,
        systemURL: URL?,
        whisperModel: WhisperModelChoice,
        speakerLabels: [String],
        includeTimestamps: Bool,
        generateSummary: Bool,
        outputDirectory: String,
        workDir: URL,
        progress: @escaping (Double) -> Void
    ) throws -> String {
        // Fall back to mic-only (tinydiarize) when no system audio was captured.
        let useStereo = systemURL != nil
        let mode: DiarizationMode = useStereo ? .stereo : .tinydiarize
        let modelPath = useStereo ? whisperModel.modelPath.path : WhisperModelChoice.tinydiarize.modelPath.path
        log.info("pipeline start: useStereo=\(useStereo, privacy: .public) model=\((modelPath as NSString).lastPathComponent, privacy: .public)")

        // 1. Normalize mic to 16 kHz mono
        let micMono = workDir.appendingPathComponent("mic_mono.wav")
        try normalizeToMono16k(input: micURL, output: micMono)
        log.info("pipeline: mic normalized")

        // 2. Prepare whisper input
        let whisperInput: URL
        if useStereo, let systemURL {
            let systemMono = workDir.appendingPathComponent("system_mono.wav")
            try normalizeToMono16k(input: systemURL, output: systemMono)
            let stereo = workDir.appendingPathComponent("stereo.wav")
            try merge(left: systemMono, right: micMono, to: stereo)
            whisperInput = stereo
        } else {
            whisperInput = micMono
        }

        // 2. Transcribe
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

        // 3. Format markdown
        let formatter = TranscriptFormatter()
        var markdown = formatter.format(
            segments: segments,
            options: .init(speakerLabels: speakerLabels, includeTimestamps: includeTimestamps, mode: mode)
        )

        // 4. Optional summary
        if generateSummary {
            if let summary = OllamaSummarizer().summarize(transcript: markdown) {
                markdown += "\n\n## Summary\n\n\(summary)\n"
            }
        }

        // 5. Write file
        return try write(markdown: markdown, toDirectory: outputDirectory)
    }

    private func normalizeToMono16k(input: URL, output: URL) throws {
        try ProcessRunner.run(ToolPaths.ffmpeg, [
            "-y", "-i", input.path,
            "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le",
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

    private func write(markdown: String, toDirectory directory: String) throws -> String {
        let dir = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        let name = "Transcript \(formatter.string(from: Date())).md"
        let url = dir.appendingPathComponent(name)
        try markdown.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }
}
