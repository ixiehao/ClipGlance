import AppKit
import UniformTypeIdentifiers

public extension PlaybackSession {
    func chooseSubtitleFile() {
        guard isReady else { return }
        let panel = NSOpenPanel()
        panel.title = PlayerText.string("Add Subtitle File…")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = SubtitleDocument.extensions.compactMap { UTType(filenameExtension: $0) }
        if let url { panel.directoryURL = url.deletingLastPathComponent() }
        if panel.runModal() == .OK, let file = panel.url { loadSubtitleFile(file) }
    }
}
