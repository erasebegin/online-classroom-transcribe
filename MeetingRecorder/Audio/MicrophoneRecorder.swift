import Foundation
import AVFoundation

final class MicrophoneRecorder {
    private let engine = AVAudioEngine()
    private var file: AVAudioFile?
    private var startDate = Date()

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
            guard let file = self?.file else { return }
            try? file.write(from: buffer)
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
}
