import AppKit
import UniformTypeIdentifiers

public extension PlaybackSession {
    func chooseSubtitleFile() { chooseSubtitleFile(language: PlayerText.language) }

    func chooseSubtitleFile(language: PlayerLanguage) {
        chooseSubtitleFile(language: language) { panel in
            panel.runModal() == .OK ? panel.url : nil
        }
    }

    internal func chooseSubtitleFile(language: PlayerLanguage, selectFile: (NSOpenPanel) -> URL?) {
        guard isReady else { return }
        let panel = NSOpenPanel()
        panel.title = PlayerText.string("Add Subtitle File…", language: language)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = SubtitleDocument.extensions.compactMap { UTType(filenameExtension: $0) }
        if let url { panel.directoryURL = url.deletingLastPathComponent() }
        if let file = selectFile(panel) { loadSubtitleFile(file) }
    }
}
