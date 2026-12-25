import AppKit
import Foundation
import NextFramePlayerKit
import XCTest
@testable import NextFramePlayerApp

final class ViewStateTests: XCTestCase {
    @MainActor
    func testViewMenuTitlesFollowSharedState() {
        let originalLanguage = PlayerText.language
        defer { PlayerText.setLanguage(originalLanguage) }
        let domain = "NextFramePlayer.ViewTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        let delegate = PlayerAppDelegate(model: model)
        func menuItem(_ selector: String) -> NSMenuItem {
            NSMenuItem(title: "", action: NSSelectorFromString(selector), keyEquivalent: "")
        }
        let sidebar = menuItem("toggleSidebar")
        let playlist = menuItem("togglePlaylist")
        let filmstrip = menuItem("toggleFilmstrip")
        let markers = menuItem("toggleTimelineMarkers")
        let fitWindow = menuItem("fitVideoWindow")
        XCTAssertTrue(delegate.validateMenuItem(sidebar))
        XCTAssertEqual(sidebar.title, PlayerText.string("Show Sidebar"))
        XCTAssertTrue(delegate.validateMenuItem(filmstrip))
        XCTAssertEqual(filmstrip.title, PlayerText.string("Hide Filmstrip"))
        XCTAssertTrue(delegate.validateMenuItem(playlist))
        XCTAssertEqual(playlist.title, PlayerText.string("Show Playlist"))
        XCTAssertFalse(delegate.validateMenuItem(markers))
        XCTAssertFalse(delegate.validateMenuItem(fitWindow))

        model.toggleSidebar()
        XCTAssertTrue(model.isPlaylistVisible)
        XCTAssertTrue(model.isMarkerPaneVisible)
        XCTAssertTrue(delegate.validateMenuItem(sidebar))
        XCTAssertEqual(sidebar.title, PlayerText.string("Hide Sidebar"))
        XCTAssertTrue(delegate.validateMenuItem(playlist))
        XCTAssertEqual(playlist.title, PlayerText.string("Hide Playlist"))
        model.togglePlaylist()
        XCTAssertTrue(model.isMarkerPaneVisible)
        XCTAssertFalse(model.isPlaylistVisible)
        model.toggleSidebar()
        XCTAssertFalse(model.showSidebar)
        model.showFilmstrip = false
        XCTAssertTrue(delegate.validateMenuItem(filmstrip))
        XCTAssertEqual(filmstrip.title, PlayerText.string("Show Filmstrip"))
        XCTAssertFalse(PlayerModel(defaults: defaults).showFilmstrip)

        model.language = .simplifiedChinese
        XCTAssertEqual(PlayerText.string("View"), "视图")
        XCTAssertEqual(PlayerText.string("Fit Window to Video"), "窗口贴合视频")
        XCTAssertTrue(delegate.validateMenuItem(sidebar))
        XCTAssertEqual(sidebar.title, "显示侧栏")
        model.language = .english
        XCTAssertEqual(PlayerText.string("View"), "View")
        XCTAssertEqual(PlayerText.string("Fit Window to Video"), "Fit Window to Video")
        XCTAssertTrue(delegate.validateMenuItem(filmstrip))
        XCTAssertEqual(filmstrip.title, "Show Filmstrip")
    }

    @MainActor
    func testPlaylistDeduplicatesAndNavigatesSingleOrderedSelection() {
        let domain = "NextFramePlayer.PlaylistTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("playlist-\(UUID())")
        let first = directory.appendingPathComponent("B.mp4")
        let second = directory.appendingPathComponent("A.mp4")
        model.open([first, second, first])
        XCTAssertEqual(model.playlist, [first.standardizedFileURL, second.standardizedFileURL])
        XCTAssertEqual(model.currentPlaylistIndex, 0)
        XCTAssertTrue(model.isPlaylistVisible)
        XCTAssertFalse(model.canNavigate(-1))
        XCTAssertTrue(model.canNavigate(1))
        model.navigate(1)
        XCTAssertEqual(model.session.url, second.standardizedFileURL)
        XCTAssertEqual(model.currentPlaylistIndex, 1)
        XCTAssertFalse(model.canNavigate(1))
        model.toggleSidebar()
        XCTAssertEqual(model.playlist.count, 2)
        XCTAssertEqual(model.currentPlaylistIndex, 1)
    }
    @MainActor
    func testMarkerPaneMenuTogglesInsteadOfOnlyShowing() {
        let domain = "NextFramePlayer.ViewTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)

        // 两个区段默认显示在同一侧栏；单独关闭标记保留播放列表。
        model.toggleMarkerPane()
        XCTAssertTrue(model.isMarkerPaneVisible)
        XCTAssertTrue(model.isPlaylistVisible)
        model.toggleMarkerPane()
        XCTAssertTrue(model.showSidebar)
        XCTAssertFalse(model.isMarkerPaneVisible)
        model.toggleMarkerPane()
        XCTAssertTrue(model.isMarkerPaneVisible)
        XCTAssertTrue(model.isPlaylistVisible)
        model.togglePlaylist()
        XCTAssertFalse(model.isPlaylistVisible)
        XCTAssertTrue(model.isMarkerPaneVisible)
        model.toggleMarkerPane()
        XCTAssertFalse(model.showSidebar)
        model.toggleSidebar()
        XCTAssertTrue(model.isPlaylistVisible)
        XCTAssertTrue(model.isMarkerPaneVisible)
    }

    @MainActor
    func testTimelineMarkersPersist() {
        let domain = "NextFramePlayer.ViewTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        XCTAssertTrue(model.showTimelineMarkers)

        model.showTimelineMarkers = false
        XCTAssertFalse(PlayerModel(defaults: defaults).showTimelineMarkers)
        model.showTimelineMarkers = true
        XCTAssertTrue(PlayerModel(defaults: defaults).showTimelineMarkers)
    }

    @MainActor
    func testMarkerPaneMenuTitleFollowsState() {
        let originalLanguage = PlayerText.language
        defer { PlayerText.setLanguage(originalLanguage) }
        let domain = "NextFramePlayer.ViewTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        let delegate = PlayerAppDelegate(model: model)
        let item = NSMenuItem(title: "", action: NSSelectorFromString("showMarkerPane"), keyEquivalent: "")

        XCTAssertTrue(delegate.validateMenuItem(item))
        XCTAssertEqual(item.title, PlayerText.string("Show Marker Pane"))
        XCTAssertEqual(item.state, .off)

        model.toggleMarkerPane()
        XCTAssertTrue(delegate.validateMenuItem(item))
        XCTAssertEqual(item.title, PlayerText.string("Hide Marker Pane"))
        XCTAssertEqual(item.state, .on)

        // 菜单标题只在菜单将要打开时重取，切语言后必须再 validate 一次
        model.language = .simplifiedChinese
        XCTAssertTrue(delegate.validateMenuItem(item))
        XCTAssertEqual(item.title, "隐藏标记面板")
        model.language = .english
        XCTAssertTrue(delegate.validateMenuItem(item))
        XCTAssertEqual(item.title, "Hide Marker Pane")
    }
    @MainActor
    func testCatalogLifecycleKeepsTimelinePreference() {
        let domain = "NextFramePlayer.ViewTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        model.showTimelineMarkers = false
        XCTAssertFalse(PlayerModel(defaults: defaults).showTimelineMarkers)

        // 断开数据库不得改动全局显示偏好
        model.disconnectCatalog()
        XCTAssertFalse(model.showTimelineMarkers)
        XCTAssertFalse(PlayerModel(defaults: defaults).showTimelineMarkers)

        // 重新连接（含打开新库）同样不得改动，也不得把 true 写回 defaults
        let absent = URL(fileURLWithPath: "/tmp/nfp-absent-\(UUID().uuidString).sqlite")
        model.connectCatalog(absent)
        XCTAssertFalse(model.showTimelineMarkers)
        XCTAssertFalse(PlayerModel(defaults: defaults).showTimelineMarkers)

        // 用户主动打开仍然生效，且能跨实例读回
        model.showTimelineMarkers = true
        XCTAssertTrue(PlayerModel(defaults: defaults).showTimelineMarkers)
    }

    @MainActor
    func testFilmstripRangeMenuUsesSharedState() {
        let domain = "NextFramePlayer.ViewTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        let delegate = PlayerAppDelegate(model: model)
        let selector = NSSelectorFromString("setFilmstripRange:")
        let item = NSMenuItem(title: "", action: selector, keyEquivalent: "")
        item.representedObject = FilmstripRange.tenSeconds.rawValue
        XCTAssertFalse(delegate.validateMenuItem(item))
        XCTAssertEqual(item.state, .off)
        model.showFilmstrip = false
        _ = delegate.perform(selector, with: item)
        XCTAssertTrue(model.showFilmstrip)
        XCTAssertEqual(model.filmstripRange, .tenSeconds)
        _ = delegate.validateMenuItem(item)
        XCTAssertEqual(item.state, .on)
    }

    @MainActor
    func testCommonPlaybackMenuAvailabilityAndResumePreference() {
        let domain = "NextFramePlayer.CommonMenuTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        let originalLanguage = PlayerText.language
        defer {
            defaults.removePersistentDomain(forName: domain)
            PlayerText.setLanguage(originalLanguage)
        }
        let model = PlayerModel(defaults: defaults)
        let delegate = PlayerAppDelegate(model: model)
        func item(_ selector: String) -> NSMenuItem {
            NSMenuItem(title: "", action: NSSelectorFromString(selector), keyEquivalent: "")
        }
        XCTAssertFalse(delegate.validateMenuItem(item("saveCurrentFrame")))
        XCTAssertFalse(delegate.validateMenuItem(item("copyCurrentFrame")))
        XCTAssertFalse(delegate.validateMenuItem(item("restartFromBeginning")))
        XCTAssertFalse(delegate.validateMenuItem(item("togglePictureInPicture")))
        XCTAssertFalse(delegate.validateMenuItem(item("selectAudioTrack:")))
        let remember = item("toggleRememberPosition")
        XCTAssertFalse(delegate.validateMenuItem(remember))
        XCTAssertEqual(remember.state, .off)
        model.savesHistory = true
        XCTAssertTrue(delegate.validateMenuItem(remember))
        XCTAssertEqual(remember.state, .on)
        _ = delegate.perform(NSSelectorFromString("toggleRememberPosition"))
        XCTAssertTrue(delegate.validateMenuItem(remember))
        XCTAssertEqual(remember.state, .off)
        XCTAssertFalse(PlayerModel(defaults: defaults).remembersPlaybackPosition)
    }

}
