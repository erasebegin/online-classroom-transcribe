import Foundation

enum ClipSource {
    case system
    case mic
}

final class AudioCaptureSession {
    let workDir: URL
    private let settings: SettingsStore
    private let mic = MicrophoneRecorder()
    private var system: SystemAudioRecorder?
    private let startDate = Date()

    init(settings: SettingsStore) throws {
        self.settings = settings
        self.workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OnlineClassTranscriber-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    var elapsed: TimeInterval {
        Date().timeIntervalSince(startDate)
    }

    var micLevel: Float {
        mic.level
    }

    /// Seconds of continuous silence on the student (system-audio) side, or nil
    /// when system-audio capture is disabled.
    var studentSilenceDuration: TimeInterval? {
        system?.silenceDuration
    }

    /// Seconds since capture start of the last student (system-audio) sound, or nil
    /// when system capture is disabled or no sound has been captured yet.
    var studentLastSoundSeconds: TimeInterval? {
        system?.lastNonSilentSeconds
    }

    // MARK: - Student clips

    /// Which recorder a student clip is extracted from. System audio when
    /// available (online classes); otherwise the microphone (in-person fallback).
    private var clipSource: ClipSource {
        system != nil ? .system : .mic
    }

    /// Elapsed seconds on the clip source's own timeline (used to map clip
    /// start/end marks to sample offsets in that file).
    func clipElapsed() -> TimeInterval {
        switch clipSource {
        case .system: return system?.clipElapsed() ?? 0
        case .mic: return mic.clipElapsed()
        }
    }

    /// Extracts `[startSeconds, endSeconds)` of the clip source into `url`.
    func extractClip(startSeconds: Double, endSeconds: Double, to url: URL) throws {
        switch clipSource {
        case .system:
            guard let system else {
                throw NSError(domain: "OnlineClassTranscriber", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "No system audio captured yet."
                ])
            }
            try system.extract(startSeconds: startSeconds, endSeconds: endSeconds, to: url)
        case .mic:
            try mic.extract(startSeconds: startSeconds, endSeconds: endSeconds, to: url)
        }
    }

    func start() throws {
        if let uid = settings.micDeviceUID {
            AudioDeviceManager.setDefaultInput(uid: uid)
        }
        try mic.start(to: workDir.appendingPathComponent("mic.wav"))
        if settings.captureSystemAudio {
            let recorder = SystemAudioRecorder()
            system = recorder
            try recorder.start(to: workDir.appendingPathComponent("system.wav"))
        }
    }

    func stop(completion: @escaping (Result<(micURL: URL, systemURL: URL?), Error>) -> Void) {
        let micURL = workDir.appendingPathComponent("mic.wav")

        mic.stop()

        if let system {
            system.stop { result in
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success(let systemURL):
                    completion(.success((micURL, systemURL)))
                }
            }
        } else {
            completion(.success((micURL, nil)))
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: workDir)
    }
}
