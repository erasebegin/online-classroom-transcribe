import SwiftUI
import AppKit

final class ClipPopupModel: ObservableObject {
    @Published var clip: StudentClip?
}

struct ClipPopupView: View {
    @ObservedObject var model: ClipPopupModel
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let clip = model.clip {
                HStack {
                    Text("Student clip")
                        .font(.headline)
                    Spacer()
                    Text(rangeString(clip))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                ScrollView {
                    Text(clip.text)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.vertical, 4)
                }
                .frame(maxHeight: .infinity)

                HStack(spacing: 10) {
                    Button("Copy") { copy(clip.text) }
                    if let path = clip.outputPath {
                        Button("Reveal in Finder") { reveal(path) }
                    }
                    Spacer()
                    Button("Close") { onClose() }
                }
            } else {
                Text("No clip yet")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding()
        .frame(width: 440, height: 320)
    }

    private func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func rangeString(_ clip: StudentClip) -> String {
        let start = TranscriptFormatter.formatTimestamp(ms: Int(clip.startSeconds * 1000))
        let end = TranscriptFormatter.formatTimestamp(ms: Int(clip.endSeconds * 1000))
        return "\(start) – \(end)"
    }
}
