import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    @State private var devices: [AudioDevice] = []
    @State private var outputDir = ""

    var body: some View {
        Form {
            Section("Audio") {
                Picker("Microphone", selection: $settings.micDeviceUID) {
                    Text("System Default").tag(String?.none)
                    ForEach(devices) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                }

                Toggle("Capture system audio", isOn: $settings.captureSystemAudio)
                    .help("Capture remote participants' audio (online classes).")

                if settings.captureSystemAudio {
                    Picker("Diarization", selection: $settings.diarizationMode) {
                        Text("Stereo split (system vs mic)").tag(DiarizationMode.stereo)
                    }

                    Toggle("Auto-stop when students are silent", isOn: $settings.autoStopOnStudentSilence)
                        .help("Stops recording and starts transcription after a period with no student (system) audio.")

                    if settings.autoStopOnStudentSilence {
                        HStack {
                            Text("Silence timeout")
                            Spacer()
                            TextField("Minutes", value: $settings.studentSilenceTimeoutMinutes, format: .number)
                                .frame(width: 60)
                            Text("min")
                        }
                    }
                } else {
                    Picker("Diarization", selection: $settings.diarizationMode) {
                        Text("Tinydiarize (single mic)").tag(DiarizationMode.tinydiarize)
                    }
                }
            }

            Section("Transcription") {
                if settings.captureSystemAudio {
                    Picker("Whisper model", selection: $settings.whisperModel) {
                        ForEach([WhisperModelChoice.small, .medium, .largeV3Turbo]) { model in
                            Text(model.displayName).tag(model)
                        }
                    }
                } else {
                    Text("Model: Small (tinydiarize)").foregroundStyle(.secondary)
                }

                Toggle("Include timestamps", isOn: $settings.includeTimestamps)
                Toggle("Generate summary (Ollama/gemma)", isOn: $settings.generateSummary)
            }

            Section("Speaker labels") {
                TextField("Speaker 1 (mic / teacher)", text: labelBinding(0))
                TextField("Speaker 2 (system / student)", text: labelBinding(1))
            }

            Section("Output") {
                Toggle("Detect student name for filename", isOn: $settings.detectStudentName)
                    .help("Runs the transcript through Ollama gemma to find the student's name; falls back to the DeepSeek API if local detection fails.")

                TextField("Output directory", text: $outputDir)
                Button("Choose…") {
                    chooseOutputDirectory()
                }
            }

            Section("Student clips") {
                HStack {
                    Text("Keep clips for")
                    Spacer()
                    TextField("Days", value: $settings.clipRetentionDays, format: .number)
                        .frame(width: 60)
                    Text("days")
                }
                .help("Student-clip files older than this are deleted automatically. Set 0 to keep them forever. Clips are saved directly in the output directory.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 680)
        .onAppear {
            devices = AudioDeviceManager.inputDevices()
            outputDir = settings.outputDirectory
        }
        .onChange(of: outputDir) { newValue in
            settings.outputDirectory = newValue
        }
    }

    private func labelBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { settings.speakerLabels.indices.contains(index) ? settings.speakerLabels[index] : "" },
            set: { newValue in
                var labels = settings.speakerLabels
                while labels.count <= index { labels.append("Speaker \(labels.count + 1)") }
                labels[index] = newValue
                settings.speakerLabels = labels
            }
        )
    }

    private func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            outputDir = url.path
        }
    }
}
