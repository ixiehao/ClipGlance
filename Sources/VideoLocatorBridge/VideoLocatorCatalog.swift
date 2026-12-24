import Darwin
import CryptoKit
import Foundation
import SQLite3
import NextFramePlayerKit

public enum CatalogMatch: Equatable, Sendable {
    case matched([PlaybackMarker])
    case notIndexed
    case fileChanged
}

public enum CatalogReadError: LocalizedError, Equatable {
    case selectMainCatalog, unavailable, busy, unsupported, invalidIdentity

    public var errorDescription: String? {
        switch self {
        case .selectMainCatalog: return "Select the VideoLocator.catalog.sqlite3 main database."
        case .unavailable: return "The VideoLocator database cannot be read."
        case .busy: return "The database is busy. Try refreshing after VideoLocator finishes writing."
        case .unsupported: return "This VideoLocator database version is unsupported."
        case .invalidIdentity: return "The VideoLocator library identity is invalid."
        }
    }
}

/// The current library v1 main catalog is a per-directory database. The bridge
/// uses only a short read transaction for the explicitly selected database and
/// the explicitly opened video. It never creates or migrates a catalog.
public enum VideoLocatorCatalog {
    public static let mainName = "VideoLocator.catalog.sqlite3"
    public static let favoriteLabel = "\u{1f}videolocator.favorite"

    private enum Candidate {
        case notIndexed
        case found(VideoFileIdentity, String, [PlaybackMarker])
    }

    public static func validate(database: URL) throws {
        let db = try ReadConnection(database: database)
        try db.transaction { _ = try identity(db) }
    }

    public static func markers(database: URL, video: URL, duration: Double, openedIdentity: VideoFileIdentity? = nil) throws -> CatalogMatch {
        try Task.checkCancellation()
        guard duration.isFinite, duration > 0, video.isFileURL else { return .notIndexed }
        let db = try ReadConnection(database: database)
        let root = database.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        let media = video.standardizedFileURL.resolvingSymlinksInPath()
        guard let relative = relativePath(media, under: root) else { return .notIndexed }
        guard let originalFile = VideoFileIdentity.read(media) else { return .fileChanged }
        if let openedIdentity, !originalFile.sameStableStamp(as: openedIdentity) { return .fileChanged }
        let candidate: Candidate = try db.transaction {
            let sourceID = try identity(db)
            let locations = try db.query("""
                SELECT l.asset_id,l.device,l.inode,l.modified_ns,l.changed_ns,a.size_bytes,a.sha256
                FROM locations l JOIN assets a ON a.id=l.asset_id
                WHERE l.source_id=? AND l.relative_path=? COLLATE BINARY AND l.last_state='present'
                LIMIT 2
                """, bind: { statement in
                    try bindInt(sourceID, statement, 1)
                    try bindText(relative, statement, 2)
                }, row: { statement in
                    (sqlite3_column_int64(statement, 0), VideoFileIdentity(statement: statement, start: 1), text(statement, 6) ?? "")
                })
            guard locations.count == 1, let location = locations.first else { return .notIndexed }
            let raw = try db.query("""
                SELECT id,time,label FROM library_marks
                WHERE source_id=? AND asset_id=? AND deleted=0 AND label!=?
                ORDER BY time,id
                """, bind: { statement in
                    try bindInt(sourceID, statement, 1)
                    try bindInt(location.0, statement, 2)
                    try bindText(favoriteLabel, statement, 3)
                }, row: { statement -> PlaybackMarker? in
                    let timeType = sqlite3_column_type(statement, 1)
                    guard timeType == SQLITE_FLOAT || timeType == SQLITE_INTEGER,
                          let id = text(statement, 0), !id.isEmpty,
                          let label = text(statement, 2), !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          !label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
                    let time = sqlite3_column_double(statement, 1)
                    guard time.isFinite, time >= 0, time <= duration else { return nil }
                    return PlaybackMarker(id: id, time: time, label: label)
                })
            return .found(location.1, location.2, raw.compactMap { $0 })
        }
        guard case let .found(recorded, sha256, marks) = candidate else { return .notIndexed }
        guard originalFile.size == recorded.size else { return .fileChanged }
        // Finder may update last-opened metadata and thus ctime without
        // changing video bytes. Verify the current file's fingerprint only
        // when its index stamp differs, outside the SQLite read transaction.
        if originalFile != recorded || (openedIdentity != nil && openedIdentity != originalFile) {
            guard sha256.count == 64, try fingerprint(media, expected: originalFile) == sha256.lowercased() else { return .fileChanged }
        }
        guard VideoFileIdentity.read(media) == originalFile else { return .fileChanged }
        return .matched(marks)
    }

    private static func fingerprint(_ media: URL, expected: VideoFileIdentity) throws -> String? {
        let descriptor = Darwin.open(media.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, VideoFileIdentity(info) == expected else { return nil }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            guard let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty else { break }
            hash.update(data: bytes)
        }
        guard fstat(descriptor, &info) == 0, VideoFileIdentity(info) == expected else { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func identity(_ db: ReadConnection) throws -> Int64 {
        let version = try db.query("PRAGMA user_version", row: { sqlite3_column_int($0, 0) })
        guard version == [1] else { throw CatalogReadError.unsupported }
        let ids = try db.query("SELECT library_id FROM catalog_identity LIMIT 2", row: { text($0, 0) ?? "" })
        let sources = try db.query("""
            SELECT s.id,l.library_id FROM sources s JOIN library_sources l ON l.source_id=s.id LIMIT 2
            """, row: { (sqlite3_column_int64($0, 0), text($0, 1) ?? "") })
        let sourceRows = try db.query("SELECT id,root FROM sources LIMIT 2", row: { sqlite3_column_int64($0, 0) })
        let libraryRows = try db.query("SELECT source_id FROM library_sources LIMIT 2", row: { sqlite3_column_int64($0, 0) })
        guard ids.count == 1, let id = ids.first, UUID(uuidString: id) != nil,
              sources.count == 1, let source = sources.first, source.1 == id,
              sourceRows == [source.0], libraryRows == [source.0] else { throw CatalogReadError.invalidIdentity }
        _ = try db.query("SELECT id,size_bytes,sha256 FROM assets LIMIT 0", row: { _ in 0 })
        _ = try db.query("SELECT source_id,relative_path,asset_id,device,inode,modified_ns,changed_ns,last_state FROM locations LIMIT 0", row: { _ in 0 })
        _ = try db.query("SELECT source_id,asset_id,id,time,label,deleted FROM library_marks LIMIT 0", row: { _ in 0 })
        return source.0
    }

    static func relativePath(_ media: URL, under root: URL) -> String? {
        let prefix = root.pathComponents
        let parts = media.pathComponents
        guard parts.count > prefix.count, zip(prefix, parts).allSatisfy({ $0.utf8.elementsEqual($1.utf8) }) else { return nil }
        let relative = parts.dropFirst(prefix.count)
        guard relative.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else { return nil }
        return relative.joined(separator: "/")
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }
        let size = Int(sqlite3_column_bytes(statement, column))
        return String(bytes: UnsafeBufferPointer(start: pointer, count: size), encoding: .utf8)
    }

    private static func bindText(_ value: String, _ statement: OpaquePointer, _ index: Int32) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement, index, value, Int32(value.utf8.count), transient) == SQLITE_OK else {
            throw CatalogReadError.unavailable
        }
    }

    private static func bindInt(_ value: Int64, _ statement: OpaquePointer, _ index: Int32) throws {
        guard sqlite3_bind_int64(statement, index, value) == SQLITE_OK else { throw CatalogReadError.unavailable }
    }
}

public struct VideoFileIdentity: Equatable, Sendable {
    let device: Int64
    let inode: Int64
    let modified: Int64
    let changed: Int64
    let size: Int64

    init(statement: OpaquePointer, start: Int32) {
        device = sqlite3_column_int64(statement, start)
        inode = sqlite3_column_int64(statement, start + 1)
        modified = sqlite3_column_int64(statement, start + 2)
        changed = sqlite3_column_int64(statement, start + 3)
        size = sqlite3_column_int64(statement, start + 4)
    }

    init(_ info: stat) {
        device = Int64(info.st_dev)
        inode = Int64(bitPattern: info.st_ino)
        modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        changed = Int64(info.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(info.st_ctimespec.tv_nsec)
        size = info.st_size
    }

    func sameStableStamp(as other: Self) -> Bool {
        device == other.device && inode == other.inode && modified == other.modified && size == other.size
    }

    public static func read(_ file: URL) -> Self? {
        let file = file.standardizedFileURL.resolvingSymlinksInPath()
        var info = stat()
        guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else { return nil }
        return Self(info)
    }
}

private final class ReadConnection {
    let handle: OpaquePointer

    init(database: URL) throws {
        guard database.isFileURL, database.lastPathComponent == VideoLocatorCatalog.mainName else {
            throw CatalogReadError.selectMainCatalog
        }
        try Task.checkCancellation()
        // Canonicalize only ancestor directories. The final database itself must
        // be an ordinary file; O_NOFOLLOW also prevents swapping in a symlink.
        let parentPath = database.deletingLastPathComponent().path
        guard let realParent = realpath(parentPath, nil) else { throw CatalogReadError.unavailable }
        defer { free(realParent) }
        // Foundation abbreviates /private/tmp and /private/var back to their
        // symlink aliases, which the macOS SQLite NOFOLLOW flag rejects.
        let databasePath = String(cString: realParent) + "/" + VideoLocatorCatalog.mainName
        // VideoLocator uses DELETE journaling. A WAL database or pending journal
        // may require sidecar recovery or writes; wait for a completed writer.
        for suffix in ["-wal", "-shm", "-journal"] {
            var info = stat()
            if lstat(databasePath + suffix, &info) == 0 { throw CatalogReadError.busy }
            guard errno == ENOENT else { throw CatalogReadError.unavailable }
        }
        let descriptor = Darwin.open(databasePath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw CatalogReadError.unavailable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw CatalogReadError.unavailable }
        guard let header = try file.read(upToCount: 20), header.count == 20,
              header.prefix(16).elementsEqual("SQLite format 3\0".utf8) else { throw CatalogReadError.unsupported }
        guard header[18] == 1, header[19] == 1 else { throw CatalogReadError.busy }

        var connection: OpaquePointer?
        let result = sqlite3_open_v2(databasePath, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil)
        guard result == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            throw CatalogReadError.unavailable
        }
        handle = connection
        sqlite3_busy_timeout(handle, 500)
        guard sqlite3_db_readonly(handle, "main") == 1 else { throw CatalogReadError.unavailable }
        try execute("PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY;")
    }

    deinit { sqlite3_close(handle) }

    func transaction<T>(_ work: () throws -> T) throws -> T {
        try execute("BEGIN")
        do {
            let result = try work()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func query<T>(_ sql: String, bind: (OpaquePointer) throws -> Void = { _ in }, row: (OpaquePointer) -> T) throws -> [T] {
        try Task.checkCancellation()
        var prepared: OpaquePointer?
        let status = sqlite3_prepare_v2(handle, sql, -1, &prepared, nil)
        guard status == SQLITE_OK, let statement = prepared else { throw error(status) }
        defer { sqlite3_finalize(statement) }
        try bind(statement)
        var rows: [T] = []
        while true {
            try Task.checkCancellation()
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW else { throw error(status) }
            rows.append(row(statement))
        }
    }

    private func execute(_ sql: String) throws {
        let result = sqlite3_exec(handle, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw error(result) }
    }

    private func error(_ code: Int32) -> CatalogReadError {
        switch code & 0xff {
        case SQLITE_BUSY, SQLITE_LOCKED: return .busy
        case SQLITE_ERROR, SQLITE_NOTADB, SQLITE_SCHEMA: return .unsupported
        default: return .unavailable
        }
    }
}
