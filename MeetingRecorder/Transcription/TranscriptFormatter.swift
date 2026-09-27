import Foundation

final class TranscriptFormatter {
    struct Options {
        var speakerLabels: [String] = ["Teacher", "Student"]
        var includeTimestamps: Bool = true
        var mode: DiarizationMode = .stereo
    }

    func format(segments: [WhisperSegment], options: Options) -> String {
        var blocks: [Int: [String]] = [:]
        var order: [Int] = []
        var currentSpeaker: Int? = nil
        var pendingTurn = false

        for segment in segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            let speaker: Int
            if options.mode == .stereo {
                // speaker "0" = left = system audio (Student); "1" = right = mic (Teacher)
                switch segment.speaker {
                case "1":
                    speaker = 0
                case "0":
                    speaker = 1
                default:
                    speaker = currentSpeaker ?? 0
                }
            } else {
                // tinydiarize: first appearing speaker = labels[0]; flip on _TT_ token
                if currentSpeaker == nil {
                    speaker = 0
                } else {
                    speaker = pendingTurn ? (1 - currentSpeaker!) : currentSpeaker!
                }
            }

            currentSpeaker = speaker
            if !order.contains(speaker) {
                order.append(speaker)
            }

            let line: String
            if options.includeTimestamps, let from = segment.offsets?.from {
                line = "[\(Self.formatTimestamp(ms: from))] \(text)"
            } else {
                line = text
            }
            blocks[speaker, default: []].append(line)

            if options.mode == .tinydiarize {
                pendingTurn = segment.tokens?.contains { $0.text.hasPrefix("[_TT_") } ?? false
            }
        }

        var output = ""
        for idx in order {
            let label = idx < options.speakerLabels.count ? options.speakerLabels[idx] : "Speaker \(idx + 1)"
            output += "**\(label)**\n"
            output += (blocks[idx] ?? []).joined(separator: " ")
            output += "\n\n"
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    static func formatTimestamp(ms: Int) -> String {
        let totalSeconds = ms / 1000
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
    }
}
