import Foundation
import Combine
import AppKit

final class RecordingController: ObservableObject {
    enum State {
        case idle
        case starting
        case recording
        case processing
    }

    @Published var state: State = .idle
    @Published var elapsed: TimeInterval = 0
    @Published var statusMessage: String = "Ready"

    let settings = SettingsStore()

    private var session: AudioCaptureSession?
    private var timer: Timer?

    var isRecording: Bool { state == .recording }

    // MARK: - Start / stop

    func start() {
        guard state == .idle else { return }
        state = .starting
        statusMessage = "Starting…"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let session = try AudioCaptureSession(settings: self.settings)
                try session.start()
                DispatchQueue.main.async {
                    self.session = session
                    self.state = .recording
                    self.elapsed = 0
                    self.statusMessage = "Recording…"
                    self.startTimer()
                }
            } catch {
                DispatchQueue.main.async {
                    self.state = .idle
                    self.fail(message: "Failed to start: \(error.localizedDescription)")
                }
            }
        }
    }

    func stop() {
        guard state == .recording, let session else { return }
        timer?.invalidate()
        timer = nil
        state = .processing
        statusMessage = "Transcribing…"

        let mode: DiarizationMode = settings.captureSystemAudio ? .stereo : .tinydiarize
        let modelPath = settings.effectiveModel(for: mode).modelPath.path
        let labels = settings.speakerLabels
        let includeTimestamps = settings.includeTimestamps
        let generateSummary = settings.generateSummary
        let outputDirectory = settings.outputDirectory
        let pipeline = TranscriptionPipeline()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            session.stop { result in
                switch result {
                case .failure(let error):
                    session.cleanup()
                    DispatchQueue.main.async { self.finish(error: error) }
                case .success(let urls):
                    do {
                        let outputPath = try pipeline.run(
                            micURL: urls.micURL,
                            systemURL: urls.systemURL,
                            mode: mode,
                            modelPath: modelPath,
                            speakerLabels: labels,
                            includeTimestamps: includeTimestamps,
                            generateSummary: generateSummary,
                            outputDirectory: outputDirectory,
                            workDir: session.workDir
                        )
                        session.cleanup()
                        DispatchQueue.main.async { self.finish(outputPath: outputPath) }
                    } catch {
                        session.cleanup()
                        DispatchQueue.main.async { self.finish(error: error) }
                    }
                }
            }
        }
    }

    func fail(message: String) {
        state = .idle
        statusMessage = message
    }

    // MARK: - Completion

    private func finish(error: Error) {
        state = .idle
        statusMessage = "Error: \(error.localizedDescription)"
        notify(title: "Transcription failed", message: error.localizedDescription)
    }

    private func finish(outputPath: String) {
        state = .idle
        statusMessage = "Saved transcript"
        notify(title: "Transcript ready", message: outputPath)
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: outputPath)])
    }

    private func notify(title: String, message: String) {
        let notification = NSUserNotification()
        notification.title = title
        notification.informativeText = message
        NSUserNotificationCenter.default.deliver(notification)
    }

    // MARK: - Timer

    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let session = self.session else { return }
            self.elapsed = session.elapsed
        }
    }
}
