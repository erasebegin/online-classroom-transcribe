import SwiftUI

struct FloatingWidgetView: View {
    static let collapsedHeight: CGFloat = 48
    static let expandedHeight: CGFloat = 72

    @ObservedObject var controller: RecordingController
    var onStart: () -> Void
    var onSettings: () -> Void

    private var isProcessing: Bool { controller.state == .processing }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                indicator
                if controller.isRecording {
                    Text(Self.timeString(controller.elapsed))
                        .font(.system(.body, design: .monospaced).weight(.medium))
                    levelMeter
                    clipControl
                    stopButton
                } else if isProcessing {
                    Text("Transcribing…")
                        .font(.system(.caption).weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(Self.timeString(controller.transcriptionElapsed))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                } else {
                    Text(statusText)
                        .font(.system(.body).weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: Self.collapsedHeight)
            .padding(.horizontal, 14)

            if isProcessing {
                HStack(spacing: 8) {
                    ProgressView(value: controller.progress)
                        .progressViewStyle(.linear)
                    Text("\(Int(controller.progress * 100))%")
                        .font(.system(.caption, design: .monospaced).weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
                .frame(maxHeight: .infinity)
                .transition(.opacity)
            }
        }
        .frame(width: 260, height: isProcessing ? Self.expandedHeight : Self.collapsedHeight)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.3))
                )
        )
        .animation(.easeInOut(duration: 0.2), value: controller.state)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            if controller.state == .idle { onStart() }
        }
        .contextMenu {
            Button("Settings…") { onSettings() }
            Button("Quit Online Class Transcriber") { NSApp.terminate(nil) }
        }
        .help("Click to record · Drop an audio or video file (mp3, m4a, wav, mp4, mov…) to transcribe it")
    }

    private var clipControl: some View {
        if controller.clipTranscribing {
            return AnyView(
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 20, height: 20)
                    .help("Transcribing clip…")
            )
        }
        let marking = controller.clipMarking
        return AnyView(
            Button(action: { controller.toggleClipMark() }) {
                Image(systemName: marking ? "flag.fill" : "flag")
                    .foregroundColor(marking ? .orange : .white)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(marking ? Color.orange.opacity(0.35) : Color.secondary.opacity(0.35)))
            }
            .buttonStyle(.plain)
            .help(marking ? "Mark clip end" : "Mark clip start")
        )
    }

    private var stopButton: some View {
        Button(action: { controller.stop() }) {
            Image(systemName: "stop.fill")
                .foregroundColor(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.red))
        }
        .buttonStyle(.plain)
        .help("Stop recording")
    }

    private var statusText: String {
        switch controller.state {
        case .starting: return "Starting…"
        case .processing: return "Transcribing…"
        case .recording: return "Recording…"
        case .idle: return "Click to record"
        }
    }

    private var levelMeter: some View {
        let scaled = min(max(controller.micLevel * 4, 0), 1)
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.25))
                Capsule()
                    .fill(scaled > 0.85 ? Color.red : Color.green)
                    .frame(width: geo.size.width * CGFloat(scaled))
            }
        }
        .frame(width: 44, height: 6)
        .help("Microphone level")
    }

    private var indicator: some View {
        TimelineView(.animation(minimumInterval: 0.5)) { timeline in
            let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.0)
            Circle()
                .fill(controller.isRecording ? Color.red : Color.gray.opacity(0.6))
                .frame(width: 12, height: 12)
                .opacity(controller.isRecording ? 0.5 + 0.5 * phase : 1.0)
        }
    }

    private static func timeString(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        let minutes = total / 60
        let seconds = total % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
