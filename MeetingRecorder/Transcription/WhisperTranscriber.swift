import Foundation

final class WhisperTranscriber {
    func transcribe(
        audioURL: URL,
        modelPath: String,
        mode: DiarizationMode,
        language: String,
        workDir: URL,
        progress: @escaping (Double) -> Void
    ) throws -> [WhisperSegment] {
        let base = workDir.appendingPathComponent("transcript").path
        var args = [
            "-m", modelPath,
            "-f", audioURL.path,
            "-l", language,
            "-ojf",
            "-of", base
        ]
        switch mode {
        case .stereo:
            args.append("-di")
        case .tinydiarize:
            args.append("-tdrz")
        }

        let duration = (try? audioDuration(audioURL)) ?? 0

        try ProcessRunner.runStreaming(ToolPaths.whisperCli, args) { line in
            guard duration > 0, let end = Self.parseEndTimestamp(line) else { return }
            progress(min(max(end / duration, 0), 1))
        }

        let jsonURL = URL(fileURLWithPath: base + ".json")
        let data = try Data(contentsOf: jsonURL)
        let output = try JSONDecoder().decode(WhisperOutput.self, from: data)
        return output.transcription
    }

    private func audioDuration(_ url: URL) throws -> Double {
        let result = try ProcessRunner.run(ToolPaths.ffprobe, [
            "-v", "error",
            "-show_entries", "format=duration",
            "-of", "default=noprint_wrappers=1:nokey=1",
            url.path
        ])
        return Double(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// Parses the end timestamp from a whisper progress line like
    /// `[00:00:00.000 --> 00:00:02.560]  text`. Returns seconds.
    static func parseEndTimestamp(_ line: String) -> Double? {
        guard let arrow = line.range(of: "-->") else { return nil }
        let tail = String(line[arrow.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard let bracket = tail.firstIndex(of: "]") else { return nil }
        let ts = String(tail[..<bracket])
        let parts = ts.split(separator: ":")
        guard parts.count == 3 else { return nil }
        let h = Double(parts[0]) ?? 0
        let m = Double(parts[1]) ?? 0
        let s = Double(parts[2]) ?? 0
        return h * 3600 + m * 60 + s
    }
}
