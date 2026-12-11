import Foundation
import os

/// Determines the student's name from a class transcript for use in the output
/// filename. Tries the local Ollama `gemma` model first (private, offline), and
/// falls back to the DeepSeek chat API only when local extraction fails.
final class StudentNameExtractor {
    private let log = Logger(subsystem: "com.onlineclasstranscriber.app", category: "name-extract")
    private let ollamaModel = "gemma"
    private let deepseekModel = "deepseek-chat"
    private let deepseekEndpoint = URL(string: "https://api.deepseek.com/chat/completions")!
    /// Only the head of the transcript is needed — names surface in greetings.
    private let maxTranscriptChars = 4000

    func extractName(from transcript: String) -> String? {
        let text = String(transcript.prefix(maxTranscriptChars))
        if let name = runOllama(text: text) {
            return name
        }
        log.info("local extraction produced no name; falling back to DeepSeek")
        return runDeepSeek(text: text)
    }

    // MARK: - Local (Ollama)

    private func runOllama(text: String) -> String? {
        do {
            let result = try ProcessRunner.run(ToolPaths.ollama, ["run", ollamaModel, prompt(for: text)])
            return parseName(result.stdout)
        } catch {
            log.info("ollama name extraction failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - Fallback (DeepSeek)

    private func runDeepSeek(text: String) -> String? {
        guard let key = deepSeekKey() else {
            log.info("DeepSeek key unavailable; skipping name fallback")
            return nil
        }

        var request = URLRequest(url: deepseekEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let body: [String: Any] = [
            "model": deepseekModel,
            "messages": [["role": "user", "content": prompt(for: text)]],
            "temperature": 0,
            "max_tokens": 32,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        request.httpBody = data

        let semaphore = DispatchSemaphore(value: 0)
        var name: String?
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }
            guard error == nil, let data,
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                return
            }
            name = self.parseName(content)
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + 35)
        return name
    }

    private func deepSeekKey() -> String? {
        if let key = ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"], !key.isEmpty {
            return key
        }
        // GUI apps launched from Finder/Dock don't inherit shell env vars, so
        // allow a plaintext key file as a fallback.
        let keyFile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/online-class-transcriber/deepseek_key")
        if let key = try? String(contentsOf: keyFile, encoding: .utf8) {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    // MARK: - Prompt / parsing

    private func prompt(for text: String) -> String {
        """
        You are helping an English teacher file a class recording. Below is a transcript of a one-on-one English class between a teacher and a student. Determine the STUDENT's name (the learner being taught, NOT the teacher). Reply with only the name and nothing else — no punctuation, no explanation. If you cannot determine the student's name, reply with exactly: Unknown

        Transcript:
        \(text)
        """
    }

    private func parseName(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let firstLine = s.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first {
            s = String(firstLine)
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’"))
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)

        let lower = s.lowercased()
        if lower.isEmpty { return nil }
        let unknownAnswers = ["unknown", "n/a", "none", "no name", "unknown student", "cannot determine", "not mentioned", "not stated"]
        if unknownAnswers.contains(lower) { return nil }
        // Reject sentence-shaped answers (model ignored instructions).
        let phraseRejects = ["the student", "student's name", "name is", "student is", "is the student", "the learner", "i think", "i believe"]
        if phraseRejects.contains(where: { lower.contains($0) }) { return nil }
        if s.split(separator: " ").count > 5 { return nil }

        s = s.trimmingCharacters(in: .punctuationCharacters)
        return s.isEmpty ? nil : s
    }
}
