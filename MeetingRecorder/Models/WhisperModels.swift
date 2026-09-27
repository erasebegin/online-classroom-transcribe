import Foundation

struct WhisperOutput: Codable {
    let transcription: [WhisperSegment]
}

struct WhisperSegment: Codable {
    let text: String
    let offsets: WhisperOffsets?
    let speaker: String?
    let speaker_turn_next: Bool?
    let tokens: [WhisperToken]?
}

struct WhisperOffsets: Codable {
    let from: Int   // milliseconds
    let to: Int
}

struct WhisperToken: Codable {
    let text: String
}
