import Foundation

enum DiarizationMode: String, CaseIterable, Identifiable {
    case stereo
    case tinydiarize
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .stereo: return "Stereo split (system vs mic)"
        case .tinydiarize: return "Tinydiarize (single mic)"
        }
    }
}

enum WhisperModelChoice: String, CaseIterable, Identifiable {
    case small
    case medium
    case largeV3Turbo
    case tinydiarize
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .largeV3Turbo: return "Large v3 Turbo"
        case .tinydiarize: return "Small (tinydiarize)"
        }
    }

    var modelFileName: String {
        switch self {
        case .small: return "ggml-small.bin"
        case .medium: return "ggml-medium.bin"
        case .largeV3Turbo: return "ggml-large-v3-turbo.bin"
        case .tinydiarize: return "ggml-small.en-tdrz.bin"
        }
    }

    var modelPath: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("models/whisper/\(modelFileName)")
    }
}

final class SettingsStore: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var micDeviceUID: String? {
        didSet { defaults.set(micDeviceUID, forKey: "micDeviceUID") }
    }
    @Published var captureSystemAudio: Bool {
        didSet { defaults.set(captureSystemAudio, forKey: "captureSystemAudio") }
    }
    @Published var whisperModel: WhisperModelChoice {
        didSet { defaults.set(whisperModel.rawValue, forKey: "whisperModel") }
    }
    @Published var diarizationMode: DiarizationMode {
        didSet { defaults.set(diarizationMode.rawValue, forKey: "diarizationMode") }
    }
    @Published var outputDirectory: String {
        didSet { defaults.set(outputDirectory, forKey: "outputDirectory") }
    }
    @Published var speakerLabels: [String] {
        didSet { defaults.set(speakerLabels, forKey: "speakerLabels") }
    }
    @Published var generateSummary: Bool {
        didSet { defaults.set(generateSummary, forKey: "generateSummary") }
    }
    @Published var detectStudentName: Bool {
        didSet { defaults.set(detectStudentName, forKey: "detectStudentName") }
    }
    @Published var includeTimestamps: Bool {
        didSet { defaults.set(includeTimestamps, forKey: "includeTimestamps") }
    }
    @Published var autoStopOnStudentSilence: Bool {
        didSet { defaults.set(autoStopOnStudentSilence, forKey: "autoStopOnStudentSilence") }
    }
    @Published var studentSilenceTimeoutMinutes: Double {
        didSet { defaults.set(studentSilenceTimeoutMinutes, forKey: "studentSilenceTimeoutMinutes") }
    }
    @Published var clipRetentionDays: Int {
        didSet { defaults.set(clipRetentionDays, forKey: "clipRetentionDays") }
    }

    init() {
        self.micDeviceUID = defaults.string(forKey: "micDeviceUID") ?? AudioDeviceManager.builtInMicUID()
        self.captureSystemAudio = defaults.object(forKey: "captureSystemAudio") as? Bool ?? true
        self.whisperModel = WhisperModelChoice(rawValue: defaults.string(forKey: "whisperModel") ?? "") ?? .medium
        self.diarizationMode = DiarizationMode(rawValue: defaults.string(forKey: "diarizationMode") ?? "") ?? .stereo
        self.outputDirectory = defaults.string(forKey: "outputDirectory") ?? Self.defaultOutputDirectory
        let stored = defaults.stringArray(forKey: "speakerLabels")
        self.speakerLabels = (stored?.isEmpty == false) ? stored! : ["Teacher", "Student"]
        self.generateSummary = defaults.object(forKey: "generateSummary") as? Bool ?? false
        self.detectStudentName = defaults.object(forKey: "detectStudentName") as? Bool ?? true
        self.includeTimestamps = defaults.object(forKey: "includeTimestamps") as? Bool ?? true
        self.autoStopOnStudentSilence = defaults.object(forKey: "autoStopOnStudentSilence") as? Bool ?? true
        self.studentSilenceTimeoutMinutes = defaults.object(forKey: "studentSilenceTimeoutMinutes") as? Double ?? 5
        self.clipRetentionDays = defaults.object(forKey: "clipRetentionDays") as? Int ?? 7
    }

    static var defaultOutputDirectory: String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        return (docs ?? FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent("MeetingTranscripts", isDirectory: true).path
    }

    func effectiveModel(for mode: DiarizationMode) -> WhisperModelChoice {
        mode == .tinydiarize ? .tinydiarize : whisperModel
    }

    func ensureOutputDirectory() throws {
        let dir = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}
