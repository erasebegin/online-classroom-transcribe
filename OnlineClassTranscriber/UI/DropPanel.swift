import AppKit

/// A floating panel that accepts audio files dragged onto it.
final class DropPanel: NSPanel, NSDraggingDestination {
    static let supportedExtensions: Set<String> = [
        // Audio
        "mp3", "m4a", "wav", "aiff", "aif", "flac", "caf", "aac", "m4b",
        // Video (audio track is extracted via ffmpeg)
        "mp4", "mov", "m4v", "mkv", "webm", "avi", "mpg", "mpeg", "3gp", "ts", "mts", "m2ts"
    ]

    var onFileDropped: ((URL) -> Void)?

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        registerForDraggedTypes([.fileURL])
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedURL(from: sender) != nil ? .copy : []
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedURL(from: sender) != nil ? .copy : []
    }

    func draggingExited(_ sender: NSDraggingInfo?) {}

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = droppedURL(from: sender) else { return false }
        onFileDropped?(url)
        return true
    }

    private func droppedURL(from info: NSDraggingInfo) -> URL? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard
            let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
            let url = urls.first
        else { return nil }
        return Self.supportedExtensions.contains(url.pathExtension.lowercased()) ? url : nil
    }
}
