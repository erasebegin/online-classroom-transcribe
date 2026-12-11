import Foundation
import os

/// Deletes student-clip transcripts once they pass the configured retention age.
enum ClipCleanup {
    private static let log = Logger(subsystem: "com.onlineclasstranscriber.app", category: "clip-cleanup")

    /// Removes `Clip <date>.md` files in `directory` whose modification date is
    /// older than `retentionDays`. A retention of 0 or less disables cleanup.
    /// Transcript files (`Transcript …`) are never touched.
    static func prune(directory: String, retentionDays: Int) {
        guard retentionDays > 0 else { return }
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: directory, isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86_400)
        for url in entries {
            let name = url.lastPathComponent
            guard name.hasPrefix("Clip "), url.pathExtension.lowercased() == "md" else { continue }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }
            do {
                try fm.removeItem(at: url)
                log.info("pruned clip \(name, privacy: .public)")
            } catch {
                log.error("failed to prune clip \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
