import Foundation
import AVFoundation

final class MicrophoneRecorder {
    private let engine = AVAudioEngine()
    private var writer: Float32WAVWriter?
    private var startDate = Date()
    private let levelLock = NSLock()
    private var _level: Float = 0
    /// Serializes `append` (audio tap thread) with `extract`/`stop`.
    private let writerLock = NSLock()
    /// Set when the first sample is written, so clip marks map to sample offsets.
    private var firstSampleDate: Date?

    /// Peak amplitude (0...1) of the most recent input buffer.
    var level: Float {
        get {
            levelLock.lock()
            defer { levelLock.unlock() }
            return _level
        }
    }

    var isRunning: Bool { engine.isRunning }

    func start(to url: URL) throws {
        startDate = Date()
        writerLock.lock()
        firstSampleDate = nil
        writerLock.unlock()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)

        // Write raw interleaved Float32 to a WAV; ffmpeg resamples to 16 kHz mono later.
        writer = try Float32WAVWriter(
            url: url,
            sampleRate: inputFormat.sampleRate,
            channels: Int(inputFormat.channelCount)
        )

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            if let samples = buffer.interleavedFloatArray() {
                self.writerLock.lock()
                if self.firstSampleDate == nil {
                    self.firstSampleDate = Date()
                }
                self.writer?.append(samples: samples)
                self.writerLock.unlock()
            }
            self.updateLevel(buffer)
        }

        engine.prepare()
        try engine.start()
    }

    func elapsed() -> TimeInterval {
        Date().timeIntervalSince(startDate)
    }

    /// Seconds since the first mic sample (0 if none yet). Aligns clip marks
    /// with sample offsets in the live file.
    func clipElapsed() -> TimeInterval {
        writerLock.lock()
        defer { writerLock.unlock() }
        guard let first = firstSampleDate else { return 0 }
        return Date().timeIntervalSince(first)
    }

    func stop() {
        if engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        writerLock.lock()
        writer?.close()
        writer = nil
        writerLock.unlock()
    }

    /// Extracts a time window `[startSeconds, endSeconds)` of the live mic audio
    /// into a standalone WAV. Serialized with sample writes so the read is safe.
    func extract(startSeconds: Double, endSeconds: Double, to url: URL) throws {
        writerLock.lock()
        defer { writerLock.unlock() }
        guard let writer else {
            throw NSError(domain: "OnlineClassTranscriber", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "No microphone audio captured yet."
            ])
        }
        try writer.extract(startSeconds: startSeconds, endSeconds: endSeconds, to: url)
    }

    private func updateLevel(_ buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData else { return }
        let frameLength = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frameLength > 0, channels > 0 else { return }
        var peak: Float = 0
        for ch in 0..<channels {
            let data = channelData[ch]
            for i in 0..<frameLength {
                let v = data[i]
                if v > peak {
                    peak = v
                } else if -v > peak {
                    peak = -v
                }
            }
        }
        levelLock.lock()
        _level = peak
        levelLock.unlock()
    }
}
