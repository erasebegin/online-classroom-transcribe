import Foundation
import Combine
import AppKit
import os

final class RecordingController: ObservableObject {
    private let log = Logger(subsystem: "com.meetingrecorder.app", category: "recording")
    enum State {
        case idle
        case starting
        case recording
        case processing
    }

    @Published var state: State = .idle
    @Published var elapsed: TimeInterval = 0
    @Published var micLevel: Float = 0
    @Published var progress: Double = 0
    @Published var transcriptionElapsed: TimeInterval = 0
    @Published var statusMessage: String = "Ready"

    let settings = SettingsStore()

    private var session: AudioCaptureSession?
    private var timer: Timer?
    private var processingTimer: Timer?
    /// When non-nil, mic audio past this many seconds (since capture start) should
    /// be trimmed before transcription. Set when auto-stop fires on student silence:
    /// anything the teacher says after the student went quiet is cut.
    private var micTrimEndSeconds: TimeInterval?

    var isRecording: Bool { state == .recording }

    // MARK: - Start / stop

    func start() {
        guard state == .idle else { return }
        state = .starting
        statusMessage = "Starting…"
        micTrimEndSeconds = nil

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
        progress = 0
        transcriptionElapsed = 0
        startProcessingTimer()

        let whisperModel = settings.whisperModel
        let labels = settings.speakerLabels
        let includeTimestamps = settings.includeTimestamps
        let generateSummary = settings.generateSummary
        let detectStudentName = settings.detectStudentName
        let outputDirectory = settings.outputDirectory
        let trimEnd = micTrimEndSeconds
        let pipeline = TranscriptionPipeline()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            session.stop { result in
                switch result {
                case .failure(let error):
                    RecordingBackupStore.shared.archive(workDir: session.workDir)
                    session.cleanup()
                    DispatchQueue.main.async { self.finish(error: error) }
                case .success(let urls):
                    RecordingBackupStore.shared.archive(workDir: session.workDir)
                    do {
                        let outputPath = try pipeline.run(
                            micURL: urls.micURL,
                            systemURL: urls.systemURL,
                            micTrimEndSeconds: trimEnd,
                            whisperModel: whisperModel,
                            speakerLabels: labels,
                            includeTimestamps: includeTimestamps,
                            generateSummary: generateSummary,
                            detectStudentName: detectStudentName,
                            outputDirectory: outputDirectory,
                            workDir: session.workDir,
                            progress: { value in
                                DispatchQueue.main.async { self.progress = value }
                            }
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

    /// Transcribes an audio file dragged onto the widget (no recording involved).
    func transcribeDroppedFile(_ url: URL) {
        guard state == .idle else {
            log.info("Ignored drop while state=\(String(describing: self.state), privacy: .public)")
            return
        }
        state = .processing
        statusMessage = "Transcribing…"
        progress = 0
        transcriptionElapsed = 0
        startProcessingTimer()

        let whisperModel = settings.whisperModel
        let labels = settings.speakerLabels
        let includeTimestamps = settings.includeTimestamps
        let generateSummary = settings.generateSummary
        let detectStudentName = settings.detectStudentName
        let outputDirectory = settings.outputDirectory
        let pipeline = TranscriptionPipeline()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let outputPath = try pipeline.runDropped(
                    audioURL: url,
                    whisperModel: whisperModel,
                    speakerLabels: labels,
                    includeTimestamps: includeTimestamps,
                    generateSummary: generateSummary,
                    detectStudentName: detectStudentName,
                    outputDirectory: outputDirectory,
                    progress: { value in
                        DispatchQueue.main.async { self.progress = value }
                    }
                )
                DispatchQueue.main.async { self.finish(outputPath: outputPath) }
            } catch {
                DispatchQueue.main.async { self.finish(error: error) }
            }
        }
    }

    // MARK: - Completion

    private func finish(error: Error) {
        stopProcessingTimer()
        log.error("Transcription failed: \(error.localizedDescription, privacy: .public)")
        state = .idle
        statusMessage = "Error: \(error.localizedDescription)"
        notify(title: "Transcription failed", message: error.localizedDescription)
    }

    private func finish(outputPath: String) {
        stopProcessingTimer()
        progress = 1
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
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, let session = self.session else { return }
            self.elapsed = session.elapsed
            self.micLevel = session.micLevel
            self.checkStudentSilence()
        }
    }

    /// Auto-stops the recording once the student (system-audio) side has been
    /// silent for the configured timeout.
    private func checkStudentSilence() {
        guard settings.autoStopOnStudentSilence,
              let session,
              let silence = session.studentSilenceDuration else { return }
        let timeout = settings.studentSilenceTimeoutMinutes * 60
        guard timeout > 0, silence >= timeout else { return }
        let minutes = settings.studentSilenceTimeoutMinutes
        log.info("Auto-stopping after \(minutes, privacy: .public) min of student silence")
        statusMessage = "Students silent — stopping…"
        // Trim anything the teacher said after the student went quiet.
        micTrimEndSeconds = session.studentLastSoundSeconds
        stop()
    }

    private func startProcessingTimer() {
        processingTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.transcriptionElapsed += 0.1
        }
    }

    private func stopProcessingTimer() {
        processingTimer?.invalidate()
        processingTimer = nil
    }
}
