import Foundation
import AVFoundation
import CoreMedia
import ScreenCaptureKit

final class SystemAudioRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var file: AVAudioFile?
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

        // Create the AVAudioFile from the first sample's native format (.caf
        // supports LPCM/Float32 as-is — no passthrough writer needed).
        if file == nil {
            guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
                  let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else { return }
            var asbd = asbdPtr.pointee
            guard let avFormat = AVAudioFormat(streamDescription: &asbd) else { return }
            file = try? AVAudioFile(forWriting: outputURL, settings: avFormat.settings)
        }

        guard let file, let pcm = Self.makePCMBuffer(from: sampleBuffer) else { return }
        try? file.write(from: pcm)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        startError = error
    }

    // MARK: - Conversion

    private static func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else { return nil }
        var asbd = asbdPtr.pointee
        guard let avFormat = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let numSamples = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard numSamples > 0, let pcm = AVAudioPCMBuffer(pcmFormat: avFormat, frameCapacity: numSamples) else {
            return nil
        }
        pcm.frameLength = numSamples
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(numSamples),
            into: pcm.mutableAudioBufferList
        )
        guard status == noErr else { return nil }
        return pcm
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
                semaphore.signal()
            }
            semaphore.wait()

            self.file = nil  // close + finalize header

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
