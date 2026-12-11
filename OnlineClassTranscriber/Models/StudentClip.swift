import Foundation

/// A short "student clip": the student-side audio transcribed between a
/// start and end mark made during recording.
struct StudentClip {
    let text: String
    let startSeconds: TimeInterval
    let endSeconds: TimeInterval
    let outputPath: String?
}
