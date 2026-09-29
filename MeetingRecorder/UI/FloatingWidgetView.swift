import SwiftUI

struct FloatingWidgetView: View {
    @ObservedObject var controller: RecordingController
    var onStart: () -> Void
    var onSettings: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            indicator
            if controller.isRecording {
                Text(Self.timeString(controller.elapsed))
                    .font(.system(.body, design: .monospaced).weight(.medium))
                levelMeter
                Button(action: { controller.stop() }) {
                    Image(systemName: "stop.fill")
                        .foregroundColor(.white)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.red))
                }
                .buttonStyle(.plain)
                .help("Stop recording")
            } else if controller.state == .processing {
                HStack(spacing: 6) {
                    Text("Transcribing…")
                        .font(.system(.caption).weight(.medium))
                        .foregroundStyle(.secondary)
                    ProgressView(value: controller.progress)
                        .progressViewStyle(.linear)
                        .frame(width: 90)
                }
            } else {
                Text(statusText)
                    .font(.system(.body).weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.3))
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            if !controller.isRecording { onStart() }
        }
        .contextMenu {
            Button("Settings…") { onSettings() }
            Button("Quit Meeting Recorder") { NSApp.terminate(nil) }
        }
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
