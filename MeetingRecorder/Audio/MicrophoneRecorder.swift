import Foundation
import AVFoundation

final class MicrophoneRecorder {
    private let engine = AVAudioEngine()
    private var writer: Float32WAVWriter?
    private var startDate = Date()
    private let levelLock = NSLock()
    private var _level: Float = 0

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
                self.writer?.append(samples: samples)
            }
            self.updateLevel(buffer)
        }

        engine.prepare()
        try engine.start()
    }

    func elapsed() -> TimeInterval {
        Date().timeIntervalSince(startDate)
    }

    func stop() {
        if engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        writer?.close()
        writer = nil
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
