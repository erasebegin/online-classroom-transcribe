import Foundation
import os

final class WhisperTranscriber {
    private let log = Logger(subsystem: "com.onlineclasstranscriber.app", category: "whisper")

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
        var lastError: Error = NSError(domain: "OnlineClassTranscriber", code: 0, userInfo: [NSLocalizedDescriptionKey: "Whisper produced no output."])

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
                    let flags: [String]
                    switch mode {
                    case .stereo: flags = ["-di"]
                    case .tinydiarize: flags = ["-tdrz"]
                    }
                    try runOnce(audioURL: audioURL, modelPath: model, diarizeFlags: flags, language: language, base: base, progress: progress)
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

    /// Transcribes the system (left) and mic (right) channels independently and
    /// merges the results by timestamp.
    ///
    /// whisper.cpp's `-di` flag does NOT transcribe each channel separately — it
    /// transcribes the mono downmix (both channels summed) and only labels each
    /// segment by which channel is louder (energy). With a quiet remote speaker
    /// (the student) that drops or mislabels their speech, so we run each channel
    /// through whisper on its own and tag it explicitly.
    func transcribeStereoSplit(
        systemURL: URL,
        micURL: URL,
        modelPath: String,
        language: String,
        workDir: URL,
        progress: @escaping (Double) -> Void
    ) throws -> [WhisperSegment] {
        let systemSegs = try transcribeMonoChannel(
            audioURL: systemURL,
            modelPath: modelPath,
            language: language,
            base: workDir.appendingPathComponent("transcript_system").path,
            speaker: "0",
            progress: { p in progress(p * 0.5) }
        )
        let micSegs = try transcribeMonoChannel(
            audioURL: micURL,
            modelPath: modelPath,
            language: language,
            base: workDir.appendingPathComponent("transcript_mic").path,
            speaker: "1",
            progress: { p in progress(0.5 + p * 0.5) }
        )
        var merged = systemSegs + micSegs
        merged.sort { ($0.offsets?.from ?? Int.max) < ($1.offsets?.from ?? Int.max) }
        return merged
    }

    /// Transcribes a single mono channel with no diarization flags. Used for
    /// student clips, where the speaker is already known and we just want the
    /// words. Every segment is tagged speaker "0" (unused by clip formatting).
    func transcribeMono(
        audioURL: URL,
        modelPath: String,
        language: String,
        workDir: URL,
        progress: @escaping (Double) -> Void
    ) throws -> [WhisperSegment] {
        try transcribeMonoChannel(
            audioURL: audioURL,
            modelPath: modelPath,
            language: language,
            base: workDir.appendingPathComponent("transcript_clip").path,
            speaker: "0",
            progress: progress
        )
    }

    /// Runs whisper on a single mono channel (no diarization flags) with the same
    /// retry + model-fallback strategy as `transcribe`, tagging every segment
    /// with the given speaker id ("0" = left/system, "1" = right/mic).
    private func transcribeMonoChannel(
        audioURL: URL,
        modelPath: String,
        language: String,
        base: String,
        speaker: String,
        progress: @escaping (Double) -> Void
    ) throws -> [WhisperSegment] {
        var lastError: Error = NSError(domain: "OnlineClassTranscriber", code: 0, userInfo: [NSLocalizedDescriptionKey: "Whisper produced no output."])

        var candidates: [String] = [modelPath]
        if let fallback = Self.fallbackModelPath(for: modelPath) {
            candidates.append(fallback)
        }

        for model in candidates {
            for attempt in 0..<2 {
                do {
                    try runOnce(audioURL: audioURL, modelPath: model, diarizeFlags: [], language: language, base: base, progress: progress)
                    let decoded = try decodeJSON(at: URL(fileURLWithPath: base + ".json"))
                    return decoded.map { seg in
                        var s = seg
                        s.speaker = speaker
                        return s
                    }
                } catch let e as ProcessError {
                    lastError = e
                    log.error("whisper mono run failed (model=\((model as NSString).lastPathComponent, privacy: .public), attempt=\(attempt)): \(e.localizedDescription, privacy: .public)")
                } catch let e where Self.isDecodeFailure(e) {
                    lastError = e
                    log.error("whisper mono decode failed (model=\((model as NSString).lastPathComponent, privacy: .public), attempt=\(attempt)): \(e.localizedDescription, privacy: .public)")
                } catch {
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
        diarizeFlags: [String],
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
        args.append(contentsOf: diarizeFlags)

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
                domain: "OnlineClassTranscriber", code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Whisper produced no output — the recording may be empty or silent. Try recording again."]
            )
        }
        _ = data
    }

    // MARK: - Decoding

    private func decodeJSON(at url: URL) throws -> [WhisperSegment] {
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else {
            throw NSError(domain: "OnlineClassTranscriber", code: 5, userInfo: [NSLocalizedDescriptionKey: "Whisper produced an empty JSON file."])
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
        if e.domain == "OnlineClassTranscriber" && e.code == 5 { return true }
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
