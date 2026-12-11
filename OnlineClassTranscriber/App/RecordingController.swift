import Foundation
import Combine
import AppKit
import os

final class RecordingController: ObservableObject {
    private let log = Logger(subsystem: "com.onlineclasstranscriber.app", category: "recording")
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

    // Student-clip state.
    @Published var clipMarking = false
    @Published var clipTranscribing = false
    @Published var latestClip: StudentClip?
    private var clipStartSeconds: TimeInterval?
    private var clipGeneration = 0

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
        resetClip()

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
        clipMarking = false
        clipStartSeconds = nil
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
                    let archivedFolder = RecordingBackupStore.shared.archive(workDir: session.workDir)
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
                    } catch is EmptyRecordingError {
                        // Trash the empty recording: no transcript, no alert.
                        if let archivedFolder {
                            try? FileManager.default.removeItem(at: archivedFolder)
                        }
                        session.cleanup()
                        DispatchQueue.main.async { self.finishEmpty() }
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

    /// Transcribes a media file dragged onto the widget (no recording involved).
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
            } catch is EmptyRecordingError {
                DispatchQueue.main.async { self.finishEmpty() }
            } catch {
                DispatchQueue.main.async { self.finish(error: error) }
            }
        }
    }

    // MARK: - Student clips

    /// Toggles the clip mark. First tap records the start point; second tap
    /// records the end point and kicks off transcription of the student side
    /// between the two.
    func toggleClipMark() {
        guard state == .recording, let session else { return }
        guard !clipTranscribing else { return }
        if clipMarking {
            markClipEnd()
        } else {
            clipStartSeconds = session.clipElapsed()
            clipMarking = true
        }
    }

    private func markClipEnd() {
        guard let session, let start = clipStartSeconds else {
            clipMarking = false
            return
        }
        let end = session.clipElapsed()
        clipMarking = false
        clipStartSeconds = nil
        // Ignore an accidental double-click: require at least 1s of audio.
        guard end - start >= 1.0 else { return }
        runClip(start: start, end: end, session: session)
    }

    private func runClip(start: TimeInterval, end: TimeInterval, session: AudioCaptureSession) {
        clipTranscribing = true
        let generation = clipGeneration
        let whisperModel = settings.whisperModel
        let outputDirectory = settings.outputDirectory
        let pipeline = TranscriptionPipeline()
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OnlineClassTranscriber-clipraw-\(UUID().uuidString)", isDirectory: true)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
                let raw = workDir.appendingPathComponent("clip_raw.wav")
                try session.extractClip(startSeconds: start, endSeconds: end, to: raw)
                let clip = try pipeline.transcribeClip(
                    rawClipURL: raw,
                    startSeconds: start,
                    endSeconds: end,
                    whisperModel: whisperModel,
                    outputDirectory: outputDirectory,
                    progress: { value in
                        DispatchQueue.main.async { self.progress = value }
                    }
                )
                try? FileManager.default.removeItem(at: workDir)
                DispatchQueue.main.async {
                    guard generation == self.clipGeneration else { return }
                    self.clipTranscribing = false
                    self.latestClip = clip
                    self.pruneClips()
                }
            } catch is EmptyRecordingError {
                try? FileManager.default.removeItem(at: workDir)
                DispatchQueue.main.async {
                    guard generation == self.clipGeneration else { return }
                    self.clipTranscribing = false
                    self.notify(title: "Student clip", message: "No speech detected in that clip.")
                }
            } catch {
                try? FileManager.default.removeItem(at: workDir)
                DispatchQueue.main.async {
                    guard generation == self.clipGeneration else { return }
                    self.clipTranscribing = false
                    self.notify(title: "Student clip failed", message: error.localizedDescription)
                }
            }
        }
    }

    private func resetClip() {
        clipMarking = false
        clipTranscribing = false
        clipStartSeconds = nil
        latestClip = nil
        clipGeneration += 1
    }

    /// Deletes student-clip files past the configured retention age.
    func pruneClips() {
        ClipCleanup.prune(directory: settings.outputDirectory, retentionDays: settings.clipRetentionDays)
    }

    // MARK: - Completion

    private func finishEmpty() {
        stopProcessingTimer()
        state = .idle
        statusMessage = "Empty recording discarded"
        log.info("Empty recording discarded — no transcript written")
    }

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
