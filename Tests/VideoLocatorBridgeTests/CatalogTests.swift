import Darwin
import CryptoKit
import Foundation
import SQLite3
import XCTest
@testable import VideoLocatorBridge

final class CatalogTests: XCTestCase {
    func testMatchesOnlyCurrentFileAndLeavesCatalogUnchanged() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let before = try Data(contentsOf: fixture.database)
        try VideoLocatorCatalog.validate(database: fixture.database)
        let match = try VideoLocatorCatalog.markers(database: fixture.database, video: fixture.video, duration: 12)
        guard case .matched(let markers) = match else { return XCTFail("Expected matching catalog") }
        XCTAssertEqual(markers.map(\.id), ["one", "three", "two"])
        XCTAssertEqual(markers.map(\.label), ["开场", "道具", "人物"])
        XCTAssertEqual(markers.map(\.time), [1.25, 4.5, 4.5])
        XCTAssertEqual(try Data(contentsOf: fixture.database), before)
        for suffix in ["-journal", "-wal", "-shm"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.database.path + suffix))
        }
        let opened = VideoFileIdentity.read(fixture.video)
        XCTAssertEqual(chmod(fixture.video.path, 0o600), 0)
        XCTAssertEqual(try VideoLocatorCatalog.markers(database: fixture.database, video: fixture.video, duration: 12,
                                                       openedIdentity: opened), match)
        let other = fixture.root.appendingPathComponent("different/scene.mp4")
        try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: other)
        XCTAssertEqual(try VideoLocatorCatalog.markers(database: fixture.database, video: other, duration: 12), .notIndexed)
        try Data([9, 8, 7]).write(to: fixture.video, options: .atomic)
        XCTAssertEqual(try VideoLocatorCatalog.markers(database: fixture.database, video: fixture.video, duration: 12), .fileChanged)
    }

    func testRejectsBackupAndActiveJournal() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let backup = fixture.root.appendingPathComponent("VideoLocator.sqlite3")
        try FileManager.default.copyItem(at: fixture.database, to: backup)
        XCTAssertThrowsError(try VideoLocatorCatalog.validate(database: backup))
        let journal = URL(fileURLWithPath: fixture.database.path + "-journal")
        try Data([1]).write(to: journal)
        XCTAssertThrowsError(try VideoLocatorCatalog.validate(database: fixture.database)) { error in
            XCTAssertEqual(error as? CatalogReadError, .busy)
        }
        XCTAssertEqual(try Data(contentsOf: journal), Data([1]))
    }

    func testPathComponentsAreNotPrefixMatches() {
        let root = URL(fileURLWithPath: "/Volumes/Media/Library", isDirectory: true)
        XCTAssertNil(VideoLocatorCatalog.relativePath(URL(fileURLWithPath: "/Volumes/Media/LibraryOther/scene.mp4"), under: root))
        XCTAssertEqual(VideoLocatorCatalog.relativePath(URL(fileURLWithPath: "/Volumes/Media/Library/Sub/scene.mp4"), under: root), "Sub/scene.mp4")
    }

    func testRejectsBrokenIdentityAndMissingStructure() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(fixture.database.path, &connection), SQLITE_OK)
        guard let connection else { return XCTFail("Cannot open synthetic fixture") }
        XCTAssertEqual(sqlite3_exec(connection, "INSERT INTO sources VALUES(2,'/unknown')", nil, nil, nil), SQLITE_OK)
        sqlite3_close(connection)
        XCTAssertThrowsError(try VideoLocatorCatalog.validate(database: fixture.database)) { error in
            XCTAssertEqual(error as? CatalogReadError, .invalidIdentity)
        }
    }
}

private struct Fixture {
    let root: URL
    let database: URL
    let video: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("player-catalog-\(UUID())", isDirectory: true)
        database = root.appendingPathComponent(VideoLocatorCatalog.mainName)
        video = root.appendingPathComponent("素材/scene.mp4")
        try FileManager.default.createDirectory(at: video.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: video)
        var file = stat()
        guard lstat(video.path, &file) == 0 else { throw POSIXError(.EIO) }
        let id = UUID().uuidString
        var db: OpaquePointer?
        guard sqlite3_open(database.path, &db) == SQLITE_OK, let db else { throw POSIXError(.EIO) }
        defer { sqlite3_close(db) }
        let modified = Int64(file.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(file.st_mtimespec.tv_nsec)
        let changed = Int64(file.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(file.st_ctimespec.tv_nsec)
        let schema = """
        PRAGMA user_version=1;
        CREATE TABLE catalog_identity(library_id TEXT);
        CREATE TABLE sources(id INTEGER PRIMARY KEY,root TEXT);
        CREATE TABLE library_sources(source_id INTEGER,library_id TEXT);
        CREATE TABLE assets(id INTEGER PRIMARY KEY,size_bytes INTEGER,sha256 TEXT);
        CREATE TABLE locations(source_id INTEGER,relative_path TEXT,asset_id INTEGER,device INTEGER,inode INTEGER,modified_ns INTEGER,changed_ns INTEGER,last_state TEXT);
        CREATE TABLE library_marks(source_id INTEGER,id TEXT,asset_id INTEGER,time REAL,label TEXT,deleted INTEGER);
        INSERT INTO catalog_identity VALUES('\(id)');
        INSERT INTO sources VALUES(1,'/old/location');
        INSERT INTO library_sources VALUES(1,'\(id)');
        INSERT INTO assets VALUES(10,3,'\(SHA256.hash(data: Data([1, 2, 3])).map { String(format: "%02x", $0) }.joined())'),(20,3,'unknown');
        INSERT INTO locations VALUES(1,'素材/scene.mp4',10,\(file.st_dev),\(Int64(bitPattern: file.st_ino)),\(modified),\(changed),'present');
        INSERT INTO library_marks VALUES(1,'one',10,1.25,'开场',0),(1,'two',10,4.5,'人物',0),(1,'three',10,4.5,'道具',0),
          (1,'deleted',10,2,'Deleted',1),(1,'other',20,3,'Other',0),(1,'out',10,15,'Out of range',0),
          (1,'favorite',10,0,char(31)||'videolocator.favorite',0),(1,'bad',10,-1,'Bad',0),
          (1,'badText',10,'abc','Nonnumeric time',0),(1,'badNull',10,NULL,'Null time',0),(1,'badBlob',10,x'1234','Blob time',0);
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { throw POSIXError(.EIO) }
    }

    func clean() { try? FileManager.default.removeItem(at: root) }
}
