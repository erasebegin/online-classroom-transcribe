import Foundation
import AVFoundation

final class MicrophoneRecorder {
    private let engine = AVAudioEngine()
    private var file: AVAudioFile?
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

        // Write raw input audio directly (no in-process conversion — ffmpeg
        // normalizes to 16 kHz mono later). .caf supports the native
        // Float32/non-interleaved format as-is.
        file = try AVAudioFile(forWriting: url, settings: inputFormat.settings)

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            if let file = self.file {
                try? file.write(from: buffer)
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
        file = nil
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
