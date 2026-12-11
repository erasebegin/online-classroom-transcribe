import Foundation
import os

/// Retains the raw mic/system audio of the most recent recording sessions so a
/// transcript can be regenerated if transcription or post-processing fails.
final class RecordingBackupStore {
    static let shared = RecordingBackupStore()
    private let log = Logger(subsystem: "com.onlineclasstranscriber.app", category: "backup")
    private let maxRecordings = 5

    var backupRoot: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("OnlineClassTranscriber/Recordings", isDirectory: true)
    }

    /// Copies raw `mic.wav` / `system.wav` from a finished capture into a
    /// timestamped folder, then prunes so only the last `maxRecordings` remain.
    /// Returns the created folder so the caller can trash it if the recording
    /// turns out to be empty.
    @discardableResult
    func archive(workDir: URL) -> URL? {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmmss"

        var folder = backupRoot.appendingPathComponent(formatter.string(from: Date()), isDirectory: true)
        var suffix = 2
        let base = folder
        while fm.fileExists(atPath: folder.path) {
            folder = backupRoot.appendingPathComponent("\(base.lastPathComponent)-\(suffix)", isDirectory: true)
            suffix += 1
        }

        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["mic.wav", "system.wav"] {
                let src = workDir.appendingPathComponent(name)
                guard fm.fileExists(atPath: src.path) else { continue }
                let dst = folder.appendingPathComponent(name)
                if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
                try fm.copyItem(at: src, to: dst)
            }
            log.info("archived recording to \(folder.path, privacy: .public)")
        } catch {
            log.error("archive failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }

        prune()
        return folder
    }

    private func prune() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: backupRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        // Timestamped folder names sort chronologically (fixed-width format).
        let dirs = entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        let excess = dirs.count - maxRecordings
        guard excess > 0 else { return }
        for dir in dirs.prefix(excess) {
            try? fm.removeItem(at: dir)
            log.info("pruned old recording \(dir.lastPathComponent, privacy: .public)")
        }
    }
}
