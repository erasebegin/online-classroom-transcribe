import Foundation
import AVFoundation
import ScreenCaptureKit

final class SystemAudioRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private let queue = DispatchQueue(label: "com.meetingrecorder.systemaudio")
    private var outputURL: URL?
    private var stopped = false
    private var startError: Error?

    func start(to url: URL) throws {
        var capturedError: Error?
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            do {
                try await startAsync(to: url)
            } catch {
                capturedError = error
            }
            semaphore.signal()
        }
        semaphore.wait()
        if let capturedError {
            throw capturedError
        }
    }

    private func startAsync(to url: URL) async throws {
        outputURL = url

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw NSError(domain: "MeetingRecorder", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "No display available for system audio capture."
            ])
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.showsCursor = false
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        self.stream = stream

        try await stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await stream.startCapture()
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, !stopped, let outputURL else { return }

        // Defer writer creation until the first audio sample so we can provide
        // the source format hint (required for passthrough to .caf).
        if writer == nil {
            guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
            do {
                let writer = try AVAssetWriter(outputURL: outputURL, fileType: .caf)
                let input = AVAssetWriterInput(
                    mediaType: .audio,
                    outputSettings: nil,
                    sourceFormatHint: formatDesc
                )
                input.expectsMediaDataInRealTime = true
                try writer.add(input)
                writer.startWriting()
                writer.startSession(atSourceTime: sampleBuffer.presentationTimeStamp)
                self.writer = writer
                self.writerInput = input
            } catch {
                self.startError = error
                return
            }
        }

        guard let input = writerInput, input.isReadyForMoreMediaData else { return }
        input.append(sampleBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        startError = error
    }

    // MARK: - Stop

    func stop(completion: @escaping (Error?) -> Void) {
        queue.async { [weak self] in
            guard let self, !self.stopped else {
                completion(nil)
                return
            }
            self.stopped = true

            let semaphore = DispatchSemaphore(value: 0)
            Task {
                if let stream = self.stream {
                    try? await stream.stopCapture()
                }
                self.writerInput?.markAsFinished()
                if let writer = self.writer {
                    await writer.finishWriting()
                }
                semaphore.signal()
            }
            semaphore.wait()

            if let startError = self.startError {
                completion(startError)
                return
            }
            guard let url = self.outputURL else {
                completion(NSError(domain: "MeetingRecorder", code: 3, userInfo: [NSLocalizedDescriptionKey: "System audio output not configured."]))
                return
            }
            let fileExists = FileManager.default.fileExists(atPath: url.path)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? Int) ?? 0
            if !fileExists || size == 0 {
                completion(NSError(domain: "MeetingRecorder", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "No system audio captured. Enable Screen & System Audio Recording in System Settings → Privacy & Security, then try again."
                ]))
            } else {
                completion(nil)
            }
        }
    }
}
