import AppKit
import XCTest
@testable import NextFramePlayerApp
import NextFramePlayerKit

final class HistoryPrivacyTests: XCTestCase {
    private let recordsKey = "playback.positionRecords"

    @MainActor
    func testDisabledPreferencePurgesLegacyAndMalformedHistoryAtLaunch() throws {
        let domain = "NextFramePlayer.HistoryPrivacy.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(false, forKey: PlayerModel.savesHistoryKey)
        defaults.set(["/tmp/private-movie.mp4"], forKey: RecentVideosStore.storageKey)
        defaults.set(Data([0xff]), forKey: recordsKey)
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        XCTAssertFalse(model.savesHistory)
        XCTAssertFalse(model.canRememberPlaybackPosition)
        assertEmptyHistory(model, defaults)
        model.restoreDefaultPreferences()
        XCTAssertFalse(model.savesHistory)
        XCTAssertEqual(defaults.object(forKey: PlayerModel.savesHistoryKey) as? Bool, false)
        assertEmptyHistory(model, defaults)
    }

    @MainActor
    func testFreshOrUpgradedWithoutExplicitConsentDoesNotKeepHistory() async throws {
        let (defaults, domain, first, second, folder) = try fixturePair()
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: folder)
        }
        XCTAssertNil(defaults.object(forKey: PlayerModel.savesHistoryKey))
        // Old versions could have saved these without an explicit opt-in.
        RecentVideosStore(defaults: defaults).add(first)
        let identity = try XCTUnwrap(PlaybackPositionIdentity(first))
        PlaybackPositionStore(defaults: defaults).save(identity: identity, duration: 12, position: 3.5)
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        XCTAssertFalse(model.savesHistory)
        assertEmptyHistory(model, defaults)
        model.open([first, second])
        try await waitFor { model.session.isReady && !model.session.isSeeking }
        XCTAssertEqual(model.session.confirmedTime, 0, accuracy: 0.04)
        model.session.seek(to: 2.0)
        try await waitFor { !model.session.isSeeking && abs(model.session.confirmedTime - 2.0) < 0.04 }
        model.restoreDefaultPreferences()
        XCTAssertFalse(model.savesHistory)
        assertEmptyHistory(model, defaults)
        model.savesHistory = true
        model.selectVideo(second)
        try await waitFor { model.session.isReady && model.recentVideos == [second] }
        model.session.seek(to: 2.0)
        try await waitFor { !model.session.isSeeking && defaults.data(forKey: recordsKey) != nil }
        model.close()
        let reopened = PlayerModel(defaults: defaults)
        defer { reopened.close() }
        XCTAssertTrue(reopened.savesHistory)
        XCTAssertEqual(reopened.recentVideos, [second])
    }

    @MainActor
    func testDisableDuringPlaybackClearsBothStoresAndBlocksAllWritePaths() async throws {
        let (defaults, domain, first, second, folder) = try fixturePair()
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: folder)
        }
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        model.savesHistory = true
        model.open([first, second])
        try await waitFor { model.session.isReady && model.recentVideos == [first] }
        model.session.seek(to: 1.0)
        try await waitFor { !model.session.isSeeking && model.session.confirmedTime > 0.9
            && defaults.data(forKey: recordsKey) != nil }
        model.session.togglePlayback()
        try await waitFor { model.session.isPlaying }
        let queue = model.playlist

        model.savesHistory = false
        assertEmptyHistory(model, defaults)
        XCTAssertTrue(model.session.isPlaying)
        XCTAssertEqual(model.session.url, first)
        XCTAssertEqual(model.playlist, queue)

        // The old autosave interval, pause, seek, switch, and close must all
        // leave the persisted history keys absent.
        try await Task.sleep(for: .milliseconds(5200))
        assertEmptyHistory(model, defaults)
        if model.session.isPlaying { model.session.togglePlayback() }
        model.session.seek(to: 4.5, resumePlayback: false)
        try await waitFor { !model.session.isSeeking && abs(model.session.confirmedTime - 4.5) < 0.04 }
        assertEmptyHistory(model, defaults)
        model.playbackMode = .playThrough
        model.session.seek(to: model.session.duration - 0.3, resumePlayback: true)
        try await waitFor { model.session.isReady && model.session.url == second && model.session.isPlaying }
        assertEmptyHistory(model, defaults)
        model.selectVideo(first)
        try await waitFor { model.session.isReady && model.session.url == first }
        model.session.seek(to: 3.5, resumePlayback: false)
        try await waitFor { !model.session.isSeeking && abs(model.session.confirmedTime - 3.5) < 0.04 }
        model.close()
        assertEmptyHistory(model, defaults)

        let reopened = PlayerModel(defaults: defaults)
        defer { reopened.close() }
        XCTAssertFalse(reopened.savesHistory)
        reopened.open([first, second])
        try await waitFor { reopened.session.isReady && !reopened.session.isSeeking }
        XCTAssertEqual(reopened.session.confirmedTime, 0, accuracy: 0.04)
        assertEmptyHistory(reopened, defaults)
    }

    @MainActor
    func testReenableDoesNotRestorePendingRecordsAndNewOpenRecordsNormally() async throws {
        let (defaults, domain, first, second, folder) = try fixturePair()
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: folder)
        }
        defaults.set(true, forKey: PlayerModel.savesHistoryKey)
        let identity = try XCTUnwrap(PlaybackPositionIdentity(first))
        PlaybackPositionStore(defaults: defaults).save(identity: identity, duration: 12, position: 3.5)
        RecentVideosStore(defaults: defaults).add(first)
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }

        model.open([first, second])
        XCTAssertEqual(model.session.state, .loading)
        model.savesHistory = false
        model.savesHistory = true
        assertEmptyHistory(model, defaults)
        try await waitFor { model.session.isReady && !model.session.isSeeking }
        XCTAssertEqual(model.session.confirmedTime, 0, accuracy: 0.04)
        model.session.seek(to: 2.0, resumePlayback: false)
        try await waitFor { !model.session.isSeeking && abs(model.session.confirmedTime - 2.0) < 0.04 }
        assertEmptyHistory(model, defaults)

        model.selectVideo(second)
        try await waitFor { model.session.isReady && model.recentVideos == [second] }
        model.session.seek(to: 3.5, resumePlayback: false)
        try await waitFor { !model.session.isSeeking && defaults.data(forKey: recordsKey) != nil }
        XCTAssertEqual(defaults.stringArray(forKey: RecentVideosStore.storageKey), [second.path])

        model.clearHistory()
        XCTAssertTrue(model.savesHistory)
        assertEmptyHistory(model, defaults)
        model.session.seek(to: 4.5, resumePlayback: false)
        try await waitFor { !model.session.isSeeking && abs(model.session.confirmedTime - 4.5) < 0.04 }
        assertEmptyHistory(model, defaults)
        model.selectVideo(first)
        try await waitFor { model.session.isReady && model.recentVideos == [first] }
        model.session.seek(to: 1.0, resumePlayback: false)
        try await waitFor { !model.session.isSeeking && defaults.data(forKey: recordsKey) != nil }
        XCTAssertEqual(defaults.stringArray(forKey: RecentVideosStore.storageKey), [first.path])
    }

    @MainActor
    func testDisablingImmediatelyRemovesMenuEntriesAndDisablesResumeCommand() throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let previousWindowsMenu = app.windowsMenu
        let previousHelpMenu = app.helpMenu
        let language = PlayerText.language
        let languageRaw = UserDefaults.standard.string(forKey: "player.language")
        let domain = "NextFramePlayer.HistoryPrivacy.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defaults.set(true, forKey: PlayerModel.savesHistoryKey)
        defaults.set(["/tmp/private-title.mp4"], forKey: RecentVideosStore.storageKey)
        let model = PlayerModel(defaults: defaults)
        let delegate = PlayerAppDelegate(model: model)
        defer {
            app.mainMenu = previousMenu
            app.windowsMenu = previousWindowsMenu
            app.helpMenu = previousHelpMenu
            PlayerText.setLanguage(language)
            if languageRaw == nil { UserDefaults.standard.removeObject(forKey: "player.language") }
            model.close()
            defaults.removePersistentDomain(forName: domain)
        }
        let choice = NSMenuItem()
        choice.representedObject = PlayerLanguage.english.rawValue
        delegate.perform(NSSelectorFromString("changeLanguage:"), with: choice)
        let fileMenu = try XCTUnwrap(app.mainMenu?.items.first(where: { $0.title == "File" })?.submenu)
        let recent = try XCTUnwrap(fileMenu.items.first(where: { $0.title == "Open Recent" })?.submenu)
        XCTAssertTrue(recent.items.contains { $0.representedObject as? String == "/tmp/private-title.mp4" })
        model.savesHistory = false
        XCTAssertEqual(recent.items.map(\.title), ["History is disabled"])
        XCTAssertTrue(recent.items.allSatisfy { $0.representedObject == nil })
        let remember = NSMenuItem(title: "", action: NSSelectorFromString("toggleRememberPosition"), keyEquivalent: "")
        XCTAssertFalse(delegate.validateMenuItem(remember))
        XCTAssertEqual(remember.state, .off)
        model.savesHistory = true
        XCTAssertEqual(recent.items.map(\.title), ["No Recent Videos"])
    }

    @MainActor
    private func assertEmptyHistory(_ model: PlayerModel, _ defaults: UserDefaults,
                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(model.recentVideos.isEmpty, file: file, line: line)
        XCTAssertNil(defaults.object(forKey: RecentVideosStore.storageKey), file: file, line: line)
        XCTAssertNil(defaults.object(forKey: recordsKey), file: file, line: line)
    }

    @MainActor
    private func fixturePair() throws -> (UserDefaults, String, URL, URL, URL) {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set the primary synthetic fixture.")
        }
        let domain = "NextFramePlayer.HistoryPrivacy.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("first.mp4").standardizedFileURL
        let second = folder.appendingPathComponent("second.mp4").standardizedFileURL
        for file in [first, second] { try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: file) }
        return (defaults, domain, first, second, folder)
    }

    @MainActor
    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<240 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for privacy regression condition")
        throw NSError(domain: "NextFramePlayer.HistoryPrivacy", code: 1)
    }
}
