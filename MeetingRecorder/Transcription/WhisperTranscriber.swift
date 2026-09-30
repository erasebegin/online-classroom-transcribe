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
            "-pp",          // stream decode progress (progress = N%) to stderr
            "-ojf",
            "-of", base
        ]
        switch mode {
        case .stereo:
            args.append("-di")
        case .tinydiarize:
            args.append("-tdrz")
        }

        try ProcessRunner.runStreaming(ToolPaths.whisperCli, args) { line in
            if let p = Self.parseProgressPercent(line) {
                progress(p)
            }
        }

        let jsonURL = URL(fileURLWithPath: base + ".json")
        let data = try Data(contentsOf: jsonURL)
        let output = try JSONDecoder().decode(WhisperOutput.self, from: data)
        return output.transcription
    }

    /// Parses `whisper_print_progress_callback: progress = 42%` → 0.42.
    static func parseProgressPercent(_ line: String) -> Double? {
        guard let eq = line.range(of: "progress =") else { return nil }
        let tail = line[eq.upperBound...]
        var digits = ""
        var sawDigit = false
        for ch in tail {
            if ch.isNumber {
                digits.append(ch)
                sawDigit = true
            } else if ch == "%" {
                break
            } else if ch == " " || ch == "\t" {
                continue
            } else {
                return nil
            }
        }
        guard sawDigit, let p = Double(digits) else { return nil }
        return min(max(p / 100.0, 0), 1)
    }
}
