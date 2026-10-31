import Foundation
import os

final class WhisperTranscriber {
    private let log = Logger(subsystem: "com.meetingrecorder.app", category: "whisper")

    /// Transcribe an already-prepared 16 kHz WAV into structured segments.
    ///
    /// Resilience strategy (applied in order until one works):
    /// 1. Run the requested model with a capped thread count to reduce peak memory.
    /// 2. If the JSON output is empty or malformed, retry the same model once (a
    ///    crash mid-write can leave a truncated file even when the audio is fine).
    /// 3. If that still fails, fall back to a smaller model (medium → small for the
    ///    split modes; tinydiarize uses its own fixed model, so no smaller fallback
    ///    exists and the original error is rethrown).
    func transcribe(
        audioURL: URL,
        modelPath: String,
        mode: DiarizationMode,
        language: String,
        workDir: URL,
        progress: @escaping (Double) -> Void
    ) throws -> [WhisperSegment] {
        var lastError: Error = NSError(domain: "MeetingRecorder", code: 0, userInfo: [NSLocalizedDescriptionKey: "Whisper produced no output."])

        let base = workDir.appendingPathComponent("transcript").path

        // modelPath candidates, biggest first. Fallback only applies to swap
        // medium/large for small — tinydiarize has no smaller sibling.
        let primary = modelPath
        var candidates: [String] = [primary]
        if let fallback = Self.fallbackModelPath(for: primary) {
            candidates.append(fallback)
        }

        for model in candidates {
            // Retry the same model once before moving to a smaller one.
            for attempt in 0..<2 {
                do {
                    try runOnce(audioURL: audioURL, modelPath: model, mode: mode, language: language, base: base, progress: progress)
                    return try decodeJSON(at: URL(fileURLWithPath: base + ".json"))
                } catch let e as ProcessError {
                    lastError = e
                    log.error("whisper run failed (model=\((model as NSString).lastPathComponent, privacy: .public), attempt=\(attempt)): \(e.localizedDescription, privacy: .public)")
                } catch let e where Self.isDecodeFailure(e) {
                    lastError = e
                    log.error("whisper decode failed (model=\((model as NSString).lastPathComponent, privacy: .public), attempt=\(attempt)): \(e.localizedDescription, privacy: .public)")
                    // Fall through to retry with a fresh output file next attempt.
                } catch {
                    // Some other error — don't mask by retrying.
                    throw error
                }
            }
        }
        throw lastError
    }

    // MARK: - Single run

    private func runOnce(
        audioURL: URL,
        modelPath: String,
        mode: DiarizationMode,
        language: String,
        base: String,
        progress: @escaping (Double) -> Void
    ) throws {
        var args = [
            "-m", modelPath,
            "-f", audioURL.path,
            "-l", language,
            "-t", "\(Self.threadCount)",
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

        let result = try ProcessRunner.runStreaming(ToolPaths.whisperCli, args) { line in
            if let p = Self.parseProgressPercent(line) {
                progress(p)
            }
        }

        // whisper exits 0 but can still write an empty/truncated JSON if it was
        // killed or ran out of memory near the end. Surface stderr in that case.
        let jsonURL = URL(fileURLWithPath: base + ".json")
        guard let data = try? Data(contentsOf: jsonURL), !data.isEmpty else {
            let tail = String(result.stderr.suffix(800))
            log.error("whisper wrote an empty JSON file. stderr tail: \(tail, privacy: .public)")
            throw NSError(
                domain: "MeetingRecorder", code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Whisper produced no output — the recording may be empty or silent. Try recording again."]
            )
        }
        _ = data
    }

    // MARK: - Decoding

    private func decodeJSON(at url: URL) throws -> [WhisperSegment] {
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else {
            throw NSError(domain: "MeetingRecorder", code: 5, userInfo: [NSLocalizedDescriptionKey: "Whisper produced an empty JSON file."])
        }
        do {
            let output = try JSONDecoder().decode(WhisperOutput.self, from: data)
            return output.transcription
        } catch {
            let preview = String(data: Data(data.prefix(500)), encoding: .utf8) ?? "<non-utf8>"
            log.error("whisper JSON decode failed: \(error.localizedDescription, privacy: .public). json preview: \(preview, privacy: .public)")
            throw error
        }
    }

    // MARK: - Helpers

    /// Number of threads to pass to whisper via `-t`. Capping below the full CPU
    /// count keeps peak memory in check on long recordings, which is what caused
    /// the truncated-JSON failures.
    static var threadCount: Int {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        return max(2, cores > 4 ? cores / 2 : cores)
    }

    /// Returns the smaller sibling model path when a fallback makes sense.
    static func fallbackModelPath(for modelPath: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let name = (modelPath as NSString).lastPathComponent
        switch name {
        case "ggml-large-v3-turbo.bin":
            return home.appendingPathComponent("models/whisper/ggml-medium.bin").path
        case "ggml-medium.bin":
            return home.appendingPathComponent("models/whisper/ggml-small.bin").path
        default:
            // small and tinydiarize have no smaller sibling.
            return nil
        }
    }

    private static func isDecodeFailure(_ error: Error) -> Bool {
        if error is DecodingError { return true }
        let e = error as NSError
        if e.domain == "MeetingRecorder" && e.code == 5 { return true }
        // CocoaError wrap of a decode failure
        if e.domain == NSCocoaErrorDomain && e.code == 3840 { return true }
        return false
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
