import Foundation
import AVFoundation
import CoreMedia
import ScreenCaptureKit

final class SystemAudioRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var writer: Float32WAVWriter?
    private let queue = DispatchQueue(label: "com.onlineclasstranscriber.systemaudio")
    private var outputURL: URL?
    private var stopped = false
    private var startError: Error?

    /// Seconds since the first system-audio sample (or 0 if none yet). Unlike
    /// `captureStartDate` (set before async setup), this aligns clip marks with
    /// sample offsets in the live file.
    func clipElapsed() -> TimeInterval {
        silenceLock.lock()
        defer { silenceLock.unlock() }
        guard let first = firstSampleDate else { return 0 }
        return Date().timeIntervalSince(first)
    }

    /// Seconds since the last non-silent system-audio sample (from capture start if never).
    var silenceDuration: TimeInterval {
        silenceLock.lock()
        defer { silenceLock.unlock() }
        let reference = lastNonSilentDate ?? captureStartDate ?? Date()
        return max(0, Date().timeIntervalSince(reference))
    }

    /// Seconds since capture start at which the last non-silent sample occurred,
    /// or nil if no sound was captured yet (or capture is disabled).
    var lastNonSilentSeconds: TimeInterval? {
        silenceLock.lock()
        defer { silenceLock.unlock() }
        guard let last = lastNonSilentDate, let startDate = captureStartDate else { return nil }
        return last.timeIntervalSince(startDate)
    }
    private var captureStartDate: Date?
    private var lastNonSilentDate: Date?
    private var firstSampleDate: Date?
    private let silenceLock = NSLock()
    /// RMS amplitude below which a system-audio buffer counts as silence.
    private let silenceThreshold: Float = 0.004

    func start(to url: URL) throws {
        silenceLock.lock()
        captureStartDate = Date()
        lastNonSilentDate = nil
        silenceLock.unlock()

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
            throw NSError(domain: "OnlineClassTranscriber", code: 1, userInfo: [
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

        // Create the WAV writer from the first sample's native rate + channels.
        if writer == nil {
            guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
                  let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else { return }
            let asbd = asbdPtr.pointee
            writer = try? Float32WAVWriter(
                url: outputURL,
                sampleRate: asbd.mSampleRate,
                channels: Int(asbd.mChannelsPerFrame)
            )
            silenceLock.lock()
            if firstSampleDate == nil {
                firstSampleDate = Date()
            }
            silenceLock.unlock()
        }

        guard let writer,
              let pcm = Self.makePCMBuffer(from: sampleBuffer),
              let samples = pcm.interleavedFloatArray() else { return }
        writer.append(samples: samples)

        if Self.rms(samples) >= silenceThreshold {
            silenceLock.lock()
            lastNonSilentDate = Date()
            silenceLock.unlock()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        startError = error
    }

    /// Extracts a time window `[startSeconds, endSeconds)` of the live system
    /// audio into a standalone WAV. Serialized with sample writes on the sample
    /// queue so the read sees a consistent prefix.
    func extract(startSeconds: Double, endSeconds: Double, to url: URL) throws {
        var capturedError: Error?
        queue.sync {
            guard let writer = self.writer else {
                capturedError = NSError(domain: "OnlineClassTranscriber", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "No system audio captured yet."
                ])
                return
            }
            do {
                try writer.extract(startSeconds: startSeconds, endSeconds: endSeconds, to: url)
            } catch {
                capturedError = error
            }
        }
        if let capturedError { throw capturedError }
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

    /// RMS amplitude of interleaved Float32 samples across all channels.
    private static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Double = 0
        for s in samples { sum += Double(s) * Double(s) }
        return Float((sum / Double(samples.count)).squareRoot())
    }

    // MARK: - Stop

    func stop(completion: @escaping (Result<URL?, Error>) -> Void) {
        guard !stopped else {
            completion(.success(nil))
            return
        }
        stopped = true

        let captureStream = stream
        let url = outputURL
        let err = startError

        Task {
            if let captureStream {
                try? await captureStream.stopCapture()
            }
            // Serialize file close with any in-flight sample write on the sample queue.
            queue.sync {
                self.writer?.close()
                self.writer = nil
            }

            // A stream may report didStopWithError (e.g. "Failed to find any
            // displays or windows to capture") even when audio was captured and
            // the WAV is complete. Prefer a usable file over a spurious stop
            // error so a whole recording isn't thrown away at the last moment.
            var finalError: Error? = err
            if let url {
                let fileExists = FileManager.default.fileExists(atPath: url.path)
                let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
                let size = (attrs?[.size] as? Int) ?? 0
                if fileExists && size > 0 {
                    completion(.success(url))
                    return
                }
            } else {
                finalError = NSError(domain: "OnlineClassTranscriber", code: 3, userInfo: [NSLocalizedDescriptionKey: "System audio output not configured."])
            }

            if let finalError {
                completion(.failure(finalError))
                return
            }
            // No system audio captured (nothing playing, or permission absent).
            // Not an error — caller falls back to mic-only transcription.
            completion(.success(nil))
        }
    }
}
