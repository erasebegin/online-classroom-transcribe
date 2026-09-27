import Foundation

final class OllamaSummarizer {
    func summarize(transcript: String, model: String = "gemma") -> String? {
        let prompt = "Summarize this class transcript and list action items:\n\n\(transcript)"
        do {
            let result = try ProcessRunner.run(ToolPaths.ollama, ["run", model, prompt])
            let text = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        } catch {
            return nil
        }
    }
}
