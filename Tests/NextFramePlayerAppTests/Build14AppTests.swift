import AppKit
import Foundation
import SwiftUI
import ClipGlanceKit
import XCTest
@testable import NextFramePlayerApp

final class Build14AppTests: XCTestCase {
    @MainActor
    private func waitFor(_ condition: () -> Bool, timeout: Int = 400) async {
        for _ in 0..<timeout {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Timed out waiting for the app state")
    }

    // MARK: - Preferences

    @MainActor
    func testPlaybackPreferencesPersistAcrossLaunches() {
        let domain = "NextFramePlayer.Build14Tests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        XCTAssertEqual(model.playbackMode, .stopAtEnd)
        XCTAssertEqual(model.timeDisplay, .elapsed)
        XCTAssertFalse(model.windowAlwaysOnTop)

        model.playbackMode = .repeatAll
        model.timeDisplay = .remaining
        model.windowAlwaysOnTop = true
        let reloaded = PlayerModel(defaults: defaults)
        XCTAssertEqual(reloaded.playbackMode, .repeatAll)
        XCTAssertEqual(reloaded.timeDisplay, .remaining)
        XCTAssertTrue(reloaded.windowAlwaysOnTop)
        XCTAssertEqual(defaults.string(forKey: PlayerModel.playbackModeKey), "repeatAll")
        XCTAssertEqual(defaults.string(forKey: PlayerModel.timeDisplayKey), "remaining")
        XCTAssertTrue(defaults.bool(forKey: PlayerModel.alwaysOnTopKey))
        XCTAssertEqual(PlaybackMode.allCases.map(\.titleKey),
                       ["Stop at End", "Play Next Video", "Repeat Current Video", "Repeat Playlist"])
    }

    @MainActor
    func testSettingsMenuDisplaysAndReusesLivePreferencesWindow() throws {
        _ = NSApplication.shared
        let domain = "NextFramePlayer.SettingsWindowTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let originalLanguage = PlayerText.language
        let originalRaw = UserDefaults.standard.string(forKey: "player.language")
        defer {
            PlayerText.setLanguage(originalLanguage)
            if originalRaw == nil { UserDefaults.standard.removeObject(forKey: "player.language") }
        }
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        model.language = .english
        let delegate = PlayerAppDelegate(model: model)
        let existingWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let action = NSSelectorFromString("openSettings")
        delegate.perform(action)
        let window = try XCTUnwrap(NSApp.windows.first { !existingWindows.contains(ObjectIdentifier($0)) && $0.isVisible && $0.title == "Settings" })
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView as? NSHostingView<SettingsView>)
        XCTAssertTrue(host.rootView.model === model)
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(host.fittingSize.width, 760)
        XCTAssertGreaterThanOrEqual(host.fittingSize.height, 560)

        // Exercise the actual latest settings pages, including the playback,
        // privacy and window sections introduced alongside component settings.
        for section in SettingsSection.allCases {
            model.settingsSection = section
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.rootView.model.settingsSection, section)
            XCTAssertGreaterThanOrEqual(host.fittingSize.width, 760)
            XCTAssertGreaterThanOrEqual(host.fittingSize.height, 560)
        }
        model.settingsSection = .playback

        // The live view uses the same model and remains open after a language change.
        model.savesHistory = true
        model.playbackMode = .repeatAll
        XCTAssertTrue(defaults.bool(forKey: PlayerModel.savesHistoryKey))
        XCTAssertEqual(defaults.string(forKey: PlayerModel.playbackModeKey), "repeatAll")
        let languageItem = NSMenuItem()
        languageItem.representedObject = PlayerLanguage.simplifiedChinese.rawValue
        delegate.perform(NSSelectorFromString("changeLanguage:"), with: languageItem)
        XCTAssertEqual(window.title, PlayerText.string("Settings"))
        window.orderOut(nil)
        delegate.perform(action)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(NSApp.windows.filter { !existingWindows.contains(ObjectIdentifier($0)) && $0.isVisible && $0.title == window.title }.count, 1)
        model.restoreDefaultPreferences()
        XCTAssertEqual(model.playbackMode, .stopAtEnd)
    }

    @MainActor
    func testRestoreDefaultsResetsOnlyEditablePreferences() {
        let domain = "NextFramePlayer.Build14Tests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: PlayerModel.savesHistoryKey)
        defaults.set(["/tmp/nfp-keep-recent.mp4"], forKey: RecentVideosStore.storageKey)
        defaults.set(false, forKey: "view.filmstrip")
        let model = PlayerModel(defaults: defaults)
        model.playbackMode = .repeatOne
        model.timeDisplay = .remaining
        model.windowAlwaysOnTop = true
        model.remembersPlaybackPosition = false
        model.restoreDefaultPreferences()
        XCTAssertEqual(model.playbackMode, .stopAtEnd)
        XCTAssertEqual(model.timeDisplay, .elapsed)
        XCTAssertFalse(model.windowAlwaysOnTop)
        XCTAssertTrue(model.remembersPlaybackPosition)
        XCTAssertEqual(defaults.string(forKey: PlayerModel.playbackModeKey), "stopAtEnd")
        XCTAssertEqual(defaults.string(forKey: PlayerModel.timeDisplayKey), "elapsed")
        XCTAssertFalse(defaults.bool(forKey: PlayerModel.alwaysOnTopKey))
        XCTAssertTrue(defaults.bool(forKey: PlaybackPositionStore.preferenceKey))
        XCTAssertEqual(model.recentVideos.map(\.path), ["/tmp/nfp-keep-recent.mp4"])
        XCTAssertEqual(defaults.object(forKey: "view.filmstrip") as? Bool, false)
    }

    // MARK: - Recent videos

    @MainActor
    func testRecentVideosStoreDeduplicatesLimitsAndPersists() {
        let domain = "NextFramePlayer.RecentTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = RecentVideosStore(defaults: defaults)
        let urls = (0..<25).map { URL(fileURLWithPath: "/tmp/nfp-recent-\($0).mp4") }
        for url in urls { store.add(url) }
        XCTAssertEqual(store.urls.count, RecentVideosStore.limit)
        XCTAssertEqual(store.urls.first, urls[24].standardizedFileURL)
        XCTAssertEqual(store.urls.last, urls[5].standardizedFileURL)
        store.add(urls[10])
        XCTAssertEqual(store.urls.first, urls[10].standardizedFileURL)
        XCTAssertEqual(store.urls.count, 20)
        XCTAssertEqual(store.urls.filter { $0 == urls[10].standardizedFileURL }.count, 1)
        XCTAssertEqual(RecentVideosStore(defaults: defaults).urls, store.urls)
        store.remove(urls[10])
        XCTAssertEqual(store.urls.first, urls[24].standardizedFileURL)
        XCTAssertFalse(store.urls.contains(urls[10].standardizedFileURL))
        store.removeAll()
        XCTAssertTrue(store.urls.isEmpty)
        XCTAssertNil(defaults.stringArray(forKey: RecentVideosStore.storageKey))
        XCTAssertTrue(RecentVideosStore(defaults: defaults).urls.isEmpty)
    }

    func testRecentUnavailableReasonsForMissingFolderAndReadableFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nfp-recent-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("clip.mp4")
        try Data("x".utf8).write(to: file)
        let missing = root.appendingPathComponent("gone.mp4")
        XCTAssertNil(RecentVideosStore.unavailableReason(for: file))
        XCTAssertEqual(RecentVideosStore.unavailableReason(for: missing), "The file has been moved or deleted.")
        XCTAssertEqual(RecentVideosStore.unavailableReason(for: root), "The selected location is a folder, not a video.")
    }

    @MainActor
    func testUnavailableRecentEntryKeepsStateAndCanBeRemovedFromMenu() throws {
        let domain = "NextFramePlayer.RecentTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nfp-recent-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("clip.mp4")
        try Data("x".utf8).write(to: file)
        let missing = root.appendingPathComponent("gone.mp4")
        let listed = [missing, root, file].map { $0.standardizedFileURL.path }
        defaults.set(true, forKey: PlayerModel.savesHistoryKey)
        defaults.set(listed, forKey: RecentVideosStore.storageKey)
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        XCTAssertEqual(model.recentVideos.map(\.path), listed)

        let reason = model.openRecent(missing)
        XCTAssertEqual(reason, "The file has been moved or deleted.")
        XCTAssertEqual(model.fileStatus, reason)
        XCTAssertNil(model.session.url, "A missing recent entry must not start a load")
        XCTAssertTrue(model.playlist.isEmpty)

        let folderReason = model.openRecent(root)
        XCTAssertEqual(folderReason, "The selected location is a folder, not a video.")
        XCTAssertEqual(model.recentVideos.map(\.path), listed, "Failed opens keep the recency list intact")

        let delegate = PlayerAppDelegate(model: model)
        let remove = NSMenuItem(title: "", action: NSSelectorFromString("removeUnavailableRecent"), keyEquivalent: "")
        XCTAssertTrue(delegate.validateMenuItem(remove))
        _ = delegate.perform(NSSelectorFromString("removeUnavailableRecent"))
        XCTAssertEqual(model.recentVideos, [file.standardizedFileURL])
        _ = delegate.perform(NSSelectorFromString("clearRecentItems"))
        XCTAssertTrue(model.recentVideos.isEmpty)
        XCTAssertNil(defaults.stringArray(forKey: RecentVideosStore.storageKey))
        XCTAssertFalse(delegate.validateMenuItem(remove))
    }

    @MainActor
    func testRecentOpenRecordsSuccessfulMediaAndClearingKeepsResumePreference() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_VIDEO to a locally generated H.264 sample.")
        }
        let domain = "NextFramePlayer.RecentTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: PlayerModel.savesHistoryKey)
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        XCTAssertNil(model.openRecent(url))
        await waitFor { model.session.isReady && model.recentVideos.first == url }
        XCTAssertEqual(model.recentVideos.first, url)
        XCTAssertEqual(defaults.stringArray(forKey: RecentVideosStore.storageKey)?.first, url.path)
        XCTAssertTrue(model.remembersPlaybackPosition)

        model.clearRecent()
        XCTAssertTrue(model.recentVideos.isEmpty)
        XCTAssertTrue(model.remembersPlaybackPosition, "Clearing recents must not change resume preferences")
        XCTAssertEqual(PlayerModel(defaults: defaults).recentVideos, [])
    }

    // MARK: - Playlist management

    @MainActor
    func testPlaylistRemoveReorderSortAndManualEditsSurviveDirectoryScan() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nfp-playlist-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let alpha = root.appendingPathComponent("alpha.mp4").standardizedFileURL
        let bravo = root.appendingPathComponent("bravo.mp4").standardizedFileURL
        let charlie = root.appendingPathComponent("charlie.mp4").standardizedFileURL
        for file in [alpha, bravo, charlie] { try Data("placeholder".utf8).write(to: file) }
        let domain = "NextFramePlayer.PlaylistTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }

        // A single open discovers siblings by natural name order.
        model.open([bravo])
        await waitFor { !model.isLoadingPlaylist && model.playlist == [alpha, bravo, charlie] }

        // Manual ordering is kept and is not overwritten by the next scan.
        model.movePlaylistItem(charlie, before: alpha)
        XCTAssertEqual(model.playlist, [charlie, alpha, bravo])
        XCTAssertTrue(model.canMovePlaylistItem(charlie, by: 1))
        XCTAssertFalse(model.canMovePlaylistItem(charlie, by: -1))
        model.movePlaylistItem(charlie, by: 1)
        XCTAssertEqual(model.playlist, [alpha, charlie, bravo])
        model.movePlaylistItem(bravo, before: charlie)
        XCTAssertEqual(model.playlist, [alpha, bravo, charlie])
        model.movePlaylistItem(alpha, before: alpha)
        XCTAssertEqual(model.playlist, [alpha, bravo, charlie])
        XCTAssertFalse(model.canMovePlaylistItem(alpha, by: -1))
        XCTAssertFalse(model.canMovePlaylistItem(charlie, by: 1))

        model.movePlaylistItem(charlie, before: alpha)
        XCTAssertEqual(model.playlist, [charlie, alpha, bravo])
        model.sortPlaylistByName()
        XCTAssertEqual(model.playlist, [alpha, bravo, charlie])

        // Removing the current item keeps it playing but detaches it from the queue.
        XCTAssertEqual(model.session.url, bravo)
        model.removeFromPlaylist(bravo)
        XCTAssertEqual(model.playlist, [alpha, charlie])
        XCTAssertEqual(model.session.url, bravo, "Playback continues after removing the current item")
        XCTAssertEqual(model.fileStatus, "This video is no longer in the playlist.")
        XCTAssertNil(model.currentPlaylistIndex)
        XCTAssertFalse(model.canNavigate(1))
        model.removeFromPlaylist(alpha)
        model.removeFromPlaylist(charlie)
        XCTAssertTrue(model.playlist.isEmpty)
        XCTAssertEqual(model.session.url, bravo, "The current video still plays with an empty queue")
        model.navigate(1)
        XCTAssertEqual(model.fileStatus, "No next video.")

        // An edit made while a directory scan is pending must not be replaced by scan results.
        model.open([bravo])
        model.removeFromPlaylist(bravo)
        XCTAssertTrue(model.playlist.isEmpty)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertTrue(model.playlist.isEmpty, "The background scan must not overwrite manual edits")

        let otherFolder = root.appendingPathComponent("second-folder")
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
        let delta = otherFolder.appendingPathComponent("delta.mp4").standardizedFileURL
        let echo = otherFolder.appendingPathComponent("echo.mp4").standardizedFileURL
        for file in [delta, echo] { try Data("placeholder".utf8).write(to: file) }

        // A newer directory scan replaces an in-flight one from another folder.
        model.open([bravo])
        XCTAssertTrue(model.isLoadingPlaylist)
        model.open([delta])
        await waitFor { !model.isLoadingPlaylist && model.playlist == [delta, echo] }
        XCTAssertEqual(model.playlist, [delta, echo])

        // Appending during discovery cancels the scan and keeps the explicit queue.
        model.open([delta])
        XCTAssertTrue(model.isLoadingPlaylist)
        model.appendVideos([bravo])
        XCTAssertFalse(model.isLoadingPlaylist)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(model.playlist, [delta, bravo])
    }

    // MARK: - Menus and commands

    @MainActor
    func testBuild14MenuStatesAndCommands() {
        let domain = "NextFramePlayer.MenuTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        let delegate = PlayerAppDelegate(model: model)
        func item(_ selector: String) -> NSMenuItem {
            NSMenuItem(title: "", action: NSSelectorFromString(selector), keyEquivalent: "")
        }

        let modeItem = item("setPlaybackMode:")
        modeItem.representedObject = PlaybackMode.repeatAll.rawValue
        XCTAssertTrue(delegate.validateMenuItem(modeItem))
        XCTAssertEqual(modeItem.state, .off)
        _ = delegate.perform(NSSelectorFromString("setPlaybackMode:"), with: modeItem)
        XCTAssertEqual(model.playbackMode, .repeatAll)
        _ = delegate.validateMenuItem(modeItem)
        XCTAssertEqual(modeItem.state, .on)

        let timeItem = item("setTimeDisplay:")
        timeItem.representedObject = TimeDisplayMode.remaining.rawValue
        _ = delegate.perform(NSSelectorFromString("setTimeDisplay:"), with: timeItem)
        XCTAssertEqual(model.timeDisplay, .remaining)
        _ = delegate.validateMenuItem(timeItem)
        XCTAssertEqual(timeItem.state, .on)

        let top = item("toggleAlwaysOnTop")
        XCTAssertTrue(delegate.validateMenuItem(top))
        XCTAssertEqual(top.state, .off)
        _ = delegate.perform(NSSelectorFromString("toggleAlwaysOnTop"))
        XCTAssertTrue(model.windowAlwaysOnTop)
        _ = delegate.validateMenuItem(top)
        XCTAssertEqual(top.state, .on)

        // Without a loaded video, playback-dependent commands stay disabled.
        for selector in ["requestTimeJump", "goToStart", "goToEnd", "increaseVolume", "decreaseVolume",
                         "setRangeStart", "setRangeEnd", "toggleRangeLoop", "clearRangeLoop",
                         "applyWindowSize:", "toggleVideoInfo", "togglePlayback", "toggleMute"] {
            XCTAssertFalse(delegate.validateMenuItem(item(selector)), selector)
        }
        let settings = item("openSettings")
        XCTAssertTrue(delegate.validateMenuItem(settings))
        XCTAssertEqual(settings.title, PlayerText.string("Settings…"))
        let clear = item("clearRecentItems")
        XCTAssertFalse(delegate.validateMenuItem(clear))
        let info = item("toggleVideoInfo")
        XCTAssertFalse(delegate.validateMenuItem(info))
        XCTAssertEqual(info.title, PlayerText.string("Show Video Info…"))

        XCTAssertEqual(PlayerModel(defaults: defaults).playbackMode, .repeatAll)
        XCTAssertEqual(PlayerModel(defaults: defaults).timeDisplay, .remaining)
        XCTAssertTrue(PlayerModel(defaults: defaults).windowAlwaysOnTop)
    }

    // MARK: - Media info formatter and panel

    @MainActor
    func testMediaInfoFormatterRowsAndLocalization() {
        let original = PlayerText.language
        defer { PlayerText.setLanguage(original) }
        PlayerText.setLanguage(.english)
        let url = URL(fileURLWithPath: "/Users/example/Movies/demo clip.mp4")
        let info = MediaInfo(url: url, fileExtension: "mp4", fileSizeBytes: 1_500_000, duration: 83.5,
                             encodedResolution: CGSize(width: 1920, height: 1080),
                             displayResolution: CGSize(width: 1080, height: 1920),
                             videoCodec: "HEVC (hvc1)", nominalFrameRate: 29.97,
                             audio: MediaInfo.AudioFormat(codec: "AAC (mp4a)", channels: 2, sampleRate: 48_000),
                             videoTrackCount: 1, audioTrackCount: 1, subtitleTrackCount: 2, error: nil)
        let rows = MediaInfoFormatter.rows(for: info)
        func value(_ key: String) -> String? { rows.first { $0.key == key }?.value }
        XCTAssertEqual(value("File"), "demo clip.mp4")
        XCTAssertEqual(value("Location"), "/Users/example/Movies")
        XCTAssertEqual(value("Container (extension)"), "MP4")
        XCTAssertEqual(value("Duration"), "00:01:23.500")
        XCTAssertEqual(value("File Size"), "1.5 MB")
        XCTAssertEqual(value("Encoded Resolution"), "1920 × 1080")
        XCTAssertEqual(value("Display Resolution"), "1080 × 1920")
        XCTAssertEqual(value("Aspect Ratio"), "9:16")
        XCTAssertEqual(value("Video Codec"), "HEVC (hvc1)")
        XCTAssertEqual(value("Nominal Frame Rate"), "29.97 fps")
        XCTAssertEqual(value("Audio Codec"), "AAC (mp4a)")
        XCTAssertEqual(value("Channels"), "2 ch")
        XCTAssertEqual(value("Sample Rate"), "48 kHz")
        XCTAssertEqual(value("Video Tracks"), "1")
        XCTAssertEqual(value("Audio Tracks"), "1")
        XCTAssertEqual(value("Subtitle Tracks"), "2")
        XCTAssertTrue(rows.allSatisfy(\.isAvailable))
        let text = MediaInfoFormatter.plainText(for: rows)
        XCTAssertTrue(text.contains("Duration: 00:01:23.500"))
        XCTAssertTrue(text.contains("Sample Rate: 48 kHz"))
        XCTAssertTrue(text.contains("Display Resolution: 1080 × 1920"))

        // Absent metadata uses an explicit unavailable state; a silent file states "None".
        let partial = MediaInfo(url: url, fileExtension: "mov", fileSizeBytes: nil, duration: nil,
                                encodedResolution: nil, displayResolution: nil, videoCodec: nil,
                                nominalFrameRate: nil, audio: nil, videoTrackCount: nil, audioTrackCount: 0,
                                subtitleTrackCount: nil, error: "Unable to read media information.")
        let unknown = MediaInfoFormatter.rows(for: partial)
        XCTAssertEqual(unknown.first { $0.key == "Duration" }?.value, "Unavailable")
        XCTAssertEqual(unknown.first { $0.key == "Duration" }?.isAvailable, false)
        XCTAssertEqual(unknown.first { $0.key == "Container (extension)" }?.value, "MOV")
        XCTAssertEqual(unknown.first { $0.key == "Audio Codec" }?.value, "None")
        XCTAssertEqual(unknown.first { $0.key == "Channels" }?.value, "None")
        XCTAssertEqual(unknown.first { $0.key == "Audio Codec" }?.isAvailable, true)

        XCTAssertEqual(MediaInfoFormatter.frameRateText(30), "30 fps")
        XCTAssertEqual(MediaInfoFormatter.frameRateText(23.976), "23.976 fps")
        XCTAssertEqual(MediaInfoFormatter.sampleRateText(44_100), "44.1 kHz")
        XCTAssertEqual(MediaInfoFormatter.sampleRateText(22_050), "22.05 kHz")
        XCTAssertEqual(MediaInfoFormatter.sampleRateText(800), "800 Hz")
        XCTAssertEqual(MediaInfoFormatter.byteText(120), "120 bytes")
        XCTAssertEqual(MediaInfoFormatter.byteText(2_000_000_000), "2 GB")
        XCTAssertEqual(MediaInfoFormatter.resolutionText(CGSize(width: 3840, height: 2160)), "3840 × 2160")

        PlayerText.setLanguage(.simplifiedChinese)
        let localized = MediaInfoFormatter.rows(for: info)
        XCTAssertEqual(localized.first { $0.key == "Duration" }?.title, "时长")
        XCTAssertEqual(localized.first { $0.key == "File Size" }?.value, "1.5 MB")
        XCTAssertEqual(localized.first { $0.key == "Channels" }?.value, "2 声道")
        XCTAssertEqual(localized.first { $0.key == "Duration" }?.value, "00:01:23.500")
        XCTAssertEqual(localized.first { $0.key == "Audio Codec" }?.value, "AAC (mp4a)")
        XCTAssertEqual(MediaInfoFormatter.byteText(120), "120 字节")
        XCTAssertTrue(MediaInfoFormatter.plainText(for: localized).contains("时长: 00:01:23.500"))
    }

    @MainActor
    func testMediaInfoFormatterMarksInvalidResolutionsUnavailable() {
        for value in [CGFloat.nan, .infinity, -.infinity, 0, -1, 0.25, CGFloat(Double(Int.max))] {
            XCTAssertNil(MediaInfoFormatter.resolutionText(CGSize(width: value, height: 1080)))
            XCTAssertNil(MediaInfoFormatter.resolutionText(CGSize(width: 1920, height: value)))
        }
        let invalid = CGSize(width: CGFloat.infinity, height: 1080)
        let info = MediaInfo(url: URL(fileURLWithPath: "/tmp/nfp-placeholder.mp4"), fileExtension: "mp4",
                             fileSizeBytes: nil, duration: nil, encodedResolution: invalid, displayResolution: invalid,
                             videoCodec: nil, nominalFrameRate: nil, audio: nil, videoTrackCount: nil,
                             audioTrackCount: nil, subtitleTrackCount: nil, error: nil)
        let rows = MediaInfoFormatter.rows(for: info)
        for key in ["Encoded Resolution", "Display Resolution", "Aspect Ratio"] {
            let row = rows.first { $0.key == key }
            XCTAssertEqual(row?.value, PlayerText.string("Unavailable"))
            XCTAssertEqual(row?.isAvailable, false)
        }
    }

    @MainActor
    func testVideoInfoPanelLoadsSwitchesAndClears() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let primaryPath = environment["NEXTFRAMEPLAYER_TEST_VIDEO"],
              let flashPath = environment["NEXTFRAMEPLAYER_TEST_FLASH_VIDEO"] else {
            throw XCTSkip("Set the primary and flash fixtures to test the info panel.")
        }
        _ = NSApplication.shared
        let primaryFile = URL(fileURLWithPath: primaryPath)
        let flashFile = URL(fileURLWithPath: flashPath)
        let primary = URL(fileURLWithPath: primaryFile.deletingLastPathComponent().path + "/./" + primaryFile.lastPathComponent)
        let flash = URL(fileURLWithPath: flashFile.deletingLastPathComponent().path + "/./" + flashFile.lastPathComponent)
        let controller = VideoInfoPanelController()
        defer { controller.close() }
        controller.show(for: primary)
        XCTAssertTrue(controller.isVisible)
        await waitFor { !controller.isLoading && controller.displayedInfo != nil }
        XCTAssertEqual(controller.currentURL, primary.standardizedFileURL)
        XCTAssertEqual(controller.displayedInfo?.videoCodec, "H.264 (avc1)")
        XCTAssertEqual(controller.displayedInfo?.encodedResolution, CGSize(width: 640, height: 360))
        XCTAssertNil(controller.displayedInfo?.error)
        let priorInfo = controller.displayedInfo
        controller.update(url: primary.standardizedFileURL)
        XCTAssertFalse(controller.isLoading, "Another URL spelling for the same file must not restart metadata loading")
        XCTAssertEqual(controller.displayedInfo, priorInfo)

        // Switching the language re-renders the open panel, not only its window title.
        let originalLanguage = PlayerText.language
        defer { PlayerText.setLanguage(originalLanguage) }
        PlayerText.setLanguage(.english)
        controller.refreshTitle()
        let englishRevision = controller.displayRevision
        XCTAssertEqual(controller.displayedRows.first { $0.key == "Duration" }?.title, "Duration")
        PlayerText.setLanguage(.simplifiedChinese)
        controller.refreshTitle()
        XCTAssertGreaterThan(controller.displayRevision, englishRevision)
        XCTAssertEqual(controller.displayedRows.first { $0.key == "Duration" }?.title, "时长")
        XCTAssertEqual(controller.displayedRows.first { $0.key == "Audio Codec" }?.value, PlayerText.string("None"))
        PlayerText.setLanguage(originalLanguage)

        // Switching the video replaces the old information instead of mixing files.
        controller.update(url: flash)
        XCTAssertEqual(controller.currentURL, flash.standardizedFileURL)
        await waitFor { !controller.isLoading && controller.displayedInfo?.url == flash.standardizedFileURL }
        XCTAssertEqual(try XCTUnwrap(controller.displayedInfo?.duration), 120, accuracy: 1.0)
        XCTAssertEqual(controller.displayedInfo?.encodedResolution, CGSize(width: 320, height: 180))

        controller.update(url: nil)
        XCTAssertNil(controller.currentURL)
        XCTAssertNil(controller.displayedInfo)
        XCTAssertFalse(controller.isLoading)
        XCTAssertTrue(controller.isVisible)

        controller.close()
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.isLoading)
    }
}
