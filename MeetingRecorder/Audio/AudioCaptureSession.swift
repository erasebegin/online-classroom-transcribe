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

    func start() throws {
        if let uid = settings.micDeviceUID {
            AudioDeviceManager.setDefaultInput(uid: uid)
        }
        try mic.start(to: workDir.appendingPathComponent("mic.wav"))
        if settings.captureSystemAudio {
            let recorder = SystemAudioRecorder()
            system = recorder
            try recorder.start(to: workDir.appendingPathComponent("system.caf"))
        }
    }

    func stop(completion: @escaping (Result<(micURL: URL, systemURL: URL?), Error>) -> Void) {
        let micURL = workDir.appendingPathComponent("mic.wav")
        let systemURL = settings.captureSystemAudio ? workDir.appendingPathComponent("system.caf") : nil

        mic.stop()

        if let system {
            system.stop { error in
                if let error {
                    completion(.failure(error))
                } else {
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
