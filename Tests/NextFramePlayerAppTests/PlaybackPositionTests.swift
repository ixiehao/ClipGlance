import Foundation
import XCTest
@testable import NextFramePlayerApp

final class PlaybackPositionTests: XCTestCase {
    @MainActor
    func testStorePreservesSeparateFilesInvalidatesReplacementAndClearsCompletion() throws {
        let domain = "NextFramePlayer.PositionTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: folder)
        }
        let first = folder.appendingPathComponent("first.mp4")
        let second = folder.appendingPathComponent("second.mp4")
        try Data([1]).write(to: first)
        try Data([2]).write(to: second)
        let firstIdentity = try XCTUnwrap(PlaybackPositionIdentity(first))
        let secondIdentity = try XCTUnwrap(PlaybackPositionIdentity(second))
        let store = PlaybackPositionStore(defaults: defaults)
        store.save(identity: firstIdentity, duration: 12, position: 3.5)
        store.save(identity: secondIdentity, duration: 12, position: 4.5)
        let reloaded = PlaybackPositionStore(defaults: defaults)
        XCTAssertEqual(reloaded.record(for: firstIdentity)?.position, 3.5)
        XCTAssertEqual(reloaded.record(for: secondIdentity)?.position, 4.5)
        reloaded.save(identity: firstIdentity, duration: 12, position: 12)
        XCTAssertNil(reloaded.record(for: firstIdentity))
        XCTAssertEqual(reloaded.record(for: secondIdentity)?.position, 4.5)
        reloaded.save(identity: firstIdentity, duration: 12, position: 3.5)
        try Data([1, 2, 3]).write(to: first, options: .atomic)
        let replacement = try XCTUnwrap(PlaybackPositionIdentity(first))
        XCTAssertNotEqual(replacement, firstIdentity)
        XCTAssertNil(reloaded.record(for: replacement))
        reloaded.save(identity: secondIdentity, duration: 12, position: .nan)
        XCTAssertEqual(reloaded.record(for: secondIdentity)?.position, 4.5)
        reloaded.removeAll()
        XCTAssertNil(PlaybackPositionStore(defaults: defaults).record(for: secondIdentity))
    }

    @MainActor
    func testNativeRestoreSwitchRestartAndDisabledPreference() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set the primary synthetic fixture.")
        }
        let domain = "NextFramePlayer.PositionTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: folder)
        }
        let first = folder.appendingPathComponent("first.mp4")
        let second = folder.appendingPathComponent("second.mp4")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: first)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: second)
        defaults.set(true, forKey: PlayerModel.savesHistoryKey)
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        XCTAssertTrue(model.remembersPlaybackPosition)
        model.open([first, second])
        try await waitFor { model.session.isReady }
        model.session.seek(to: 3.5)
        try await waitFor { !model.session.isSeeking && model.session.lastCommit != nil }
        model.selectVideo(second)
        try await waitFor { model.session.isReady }
        XCTAssertEqual(model.session.confirmedTime, 0, accuracy: 0.04)
        model.close()

        let reopened = PlayerModel(defaults: defaults)
        defer { reopened.close() }
        reopened.open([first, second])
        // A switch before the initial restore finishes must retain the saved
        // checkpoint still needed when returning to the original file.
        reopened.selectVideo(second)
        try await waitFor { reopened.session.isReady }
        reopened.selectVideo(first)
        try await waitFor { reopened.session.isReady && !reopened.session.isSeeking && reopened.session.lastCommit != nil }
        XCTAssertEqual(reopened.session.confirmedTime, 3.5, accuracy: 0.04)
        reopened.session.scrub(to: 8, surface: .filmstripDrag)
        try await Task.sleep(for: .milliseconds(100))
        reopened.close()
        reopened.open([first, second])
        try await waitFor { reopened.session.isReady && !reopened.session.isSeeking && reopened.session.lastCommit != nil }
        XCTAssertEqual(reopened.session.confirmedTime, 3.5, accuracy: 0.04, "Preview-only scrubbing must not overwrite the last confirmed checkpoint")
        reopened.restartFromBeginning()
        try await waitFor { !reopened.session.isSeeking }
        XCTAssertEqual(reopened.session.confirmedTime, 0, accuracy: 0.04)
        reopened.close()
        let identity = try XCTUnwrap(PlaybackPositionIdentity(first))
        XCTAssertNil(PlaybackPositionStore(defaults: defaults).record(for: identity))

        reopened.open([first, second])
        try await waitFor { reopened.session.isReady }
        reopened.session.seek(to: 3.5)
        try await waitFor { !reopened.session.isSeeking }
        reopened.close()
        reopened.remembersPlaybackPosition = false
        XCTAssertFalse(PlayerModel(defaults: defaults).remembersPlaybackPosition)
        reopened.open([first, second])
        try await waitFor { reopened.session.isReady && !reopened.session.isSeeking }
        XCTAssertEqual(reopened.session.confirmedTime, 0, accuracy: 0.04)
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for playback history")
        throw NSError(domain: "NextFramePlayer.PlaybackPositionTests", code: 1)
    }
}
