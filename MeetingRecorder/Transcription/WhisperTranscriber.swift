import Foundation

final class WhisperTranscriber {
    func transcribe(audioURL: URL, modelPath: String, mode: DiarizationMode, language: String, workDir: URL) throws -> [WhisperSegment] {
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

        try ProcessRunner.run(ToolPaths.whisperCli, args)

        let jsonURL = URL(fileURLWithPath: base + ".json")
        let data = try Data(contentsOf: jsonURL)
        let output = try JSONDecoder().decode(WhisperOutput.self, from: data)
        return output.transcription
    }
}
