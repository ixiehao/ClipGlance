import Foundation

/// Identifies the local file and its content stamp. Replacing or modifying the
/// file must not restore a position from the former media at the same path.
struct PlaybackPositionIdentity: Codable, Equatable {
    let path: String
    let inode: UInt64
    let size: Int64
    let modified: Int64
    let created: Int64

    init?(_ file: URL) {
        guard file.isFileURL else { return nil }
        let resolved = file.standardizedFileURL.resolvingSymlinksInPath()
        var info = stat()
        guard lstat(resolved.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else { return nil }
        path = resolved.path
        inode = info.st_ino
        size = info.st_size
        modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        created = Int64(info.st_birthtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_birthtimespec.tv_nsec)
    }
}

struct PlaybackPositionRecord: Codable {
    let identity: PlaybackPositionIdentity
    let duration: Double
    let position: Double
    let updated: Date
}

@MainActor
final class PlaybackPositionStore {
    static let preferenceKey = "playback.rememberPosition"
    private static let recordsKey = "playback.positionRecords"
    private static let limit = 300
    private let defaults: UserDefaults
    private var records: [PlaybackPositionRecord]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        records = defaults.data(forKey: Self.recordsKey).flatMap {
            try? JSONDecoder().decode([PlaybackPositionRecord].self, from: $0)
        } ?? []
        records = Array(records.prefix(Self.limit))
    }

    func record(for identity: PlaybackPositionIdentity) -> PlaybackPositionRecord? {
        records.first { $0.identity == identity && Self.isResumable($0.position, duration: $0.duration) }
    }

    static func isResumable(_ position: Double, duration: Double) -> Bool {
        guard position.isFinite, duration.isFinite, duration > 0 else { return false }
        // The final moment means playback is effectively complete. Scale this
        // margin for short clips so meaningful frame-level positions survive.
        let completionMargin = min(2, duration * 0.01)
        return position > 0.001 && position < duration - completionMargin
    }

    func save(identity: PlaybackPositionIdentity, duration: Double, position: Double) {
        guard position.isFinite, duration.isFinite, duration > 0, position >= 0, position <= duration else { return }
        if !Self.isResumable(position, duration: duration) {
            remove(identity)
            return
        }
        if let previous = record(for: identity), abs(previous.duration - duration) < 0.001,
           abs(previous.position - position) < 0.001 { return }
        records.removeAll { $0.identity.path == identity.path }
        records.insert(PlaybackPositionRecord(identity: identity, duration: duration, position: position, updated: Date()), at: 0)
        records = Array(records.prefix(Self.limit))
        persist()
    }

    func remove(_ identity: PlaybackPositionIdentity) {
        let previousCount = records.count
        records.removeAll { $0.identity.path == identity.path }
        if records.count != previousCount { persist() }
    }

    func removeAll() {
        records = []
        defaults.removeObject(forKey: Self.recordsKey)
    }

    private func persist() {
        if records.isEmpty { defaults.removeObject(forKey: Self.recordsKey) }
        else if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: Self.recordsKey) }
    }
}
