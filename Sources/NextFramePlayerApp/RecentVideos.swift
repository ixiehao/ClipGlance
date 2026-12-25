import Foundation

/// The four mutually exclusive end-of-item behaviors of the standalone app.
/// The session itself never auto-advances; only a natural completion triggers these.
enum PlaybackMode: String, CaseIterable {
    case stopAtEnd, playThrough, repeatOne, repeatAll

    var titleKey: String {
        switch self {
        case .stopAtEnd: return "Stop at End"
        case .playThrough: return "Play Next Video"
        case .repeatOne: return "Repeat Current Video"
        case .repeatAll: return "Repeat Playlist"
        }
    }
}

/// A small recency list of successfully opened local videos. It is intentionally
/// independent from playback positions: finishing a video clears its resume
/// checkpoint but keeps the file easy to reopen.
@MainActor
final class RecentVideosStore {
    static let storageKey = "recent.videos"
    static let limit = 20
    private let defaults: UserDefaults
    private(set) var urls: [URL]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        var loaded: [URL] = []
        for path in defaults.stringArray(forKey: Self.storageKey) ?? [] {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.isFileURL, !loaded.contains(url) else { continue }
            loaded.append(url)
            if loaded.count == Self.limit { break }
        }
        urls = loaded
    }

    /// Moves an existing entry to the front and trims the list to the limit.
    func add(_ url: URL) {
        guard url.isFileURL else { return }
        let file = url.standardizedFileURL
        urls.removeAll { $0 == file }
        urls.insert(file, at: 0)
        if urls.count > Self.limit { urls = Array(urls.prefix(Self.limit)) }
        persist()
    }

    func remove(_ url: URL) {
        let file = url.standardizedFileURL
        let previous = urls.count
        urls.removeAll { $0 == file }
        if urls.count != previous { persist() }
    }

    func removeAll() {
        urls = []
        defaults.removeObject(forKey: Self.storageKey)
    }

    private func persist() {
        if urls.isEmpty { defaults.removeObject(forKey: Self.storageKey) }
        else { defaults.set(urls.map(\.path), forKey: Self.storageKey) }
    }

    /// Describes why a recent entry cannot be opened, or nil when it is readable.
    nonisolated static func unavailableReason(for url: URL) -> String? {
        let path = url.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return "The file has been moved or deleted."
        }
        if isDirectory.boolValue { return "The selected location is a folder, not a video." }
        guard FileManager.default.isReadableFile(atPath: path) else { return "The file cannot be read." }
        return nil
    }
}
