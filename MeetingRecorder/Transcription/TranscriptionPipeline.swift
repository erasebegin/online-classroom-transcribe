import Foundation

final class TranscriptionPipeline {
    func run(
        micURL: URL,
        systemURL: URL?,
        mode: DiarizationMode,
        modelPath: String,
        speakerLabels: [String],
        includeTimestamps: Bool,
        generateSummary: Bool,
        outputDirectory: String,
        workDir: URL
    ) throws -> String {
        // 1. Prepare whisper input (16 kHz WAV)
        let whisperInput: URL
        if mode == .stereo, let systemURL {
            let stereo = workDir.appendingPathComponent("stereo.wav")
            try mixToStereo(system: systemURL, mic: micURL, to: stereo)
            whisperInput = stereo
        } else {
            whisperInput = micURL
        }

        // 2. Transcribe
        let transcriber = WhisperTranscriber()
        let segments = try transcriber.transcribe(
            audioURL: whisperInput,
            modelPath: modelPath,
            mode: mode,
            language: "en",
            workDir: workDir
        )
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

    private func mixToStereo(system: URL, mic: URL, to output: URL) throws {
        let systemMono = output.deletingLastPathComponent().appendingPathComponent("system_mono.wav")
        // 1. system audio -> 16 kHz mono (downmix + resample)
        try ProcessRunner.run(ToolPaths.ffmpeg, [
            "-y", "-i", system.path,
            "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le",
            systemMono.path
        ])
        // 2. merge: system = left channel, mic = right channel
        try ProcessRunner.run(ToolPaths.ffmpeg, [
            "-y",
            "-i", systemMono.path,
            "-i", mic.path,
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
