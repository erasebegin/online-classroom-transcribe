import Foundation

final class AudioCaptureSession {
    let workDir: URL
    private let settings: SettingsStore
    private let mic = MicrophoneRecorder()
    private var system: SystemAudioRecorder?
    private let startDate = Date()

    init(settings: SettingsStore) throws {
        self.settings = settings
        self.workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingRecorder-\(UUID().uuidString)", isDirectory: true)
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
