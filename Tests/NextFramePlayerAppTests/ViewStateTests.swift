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

        model.show(.markers)
        model.togglePlaylist()
        XCTAssertTrue(model.isPlaylistVisible)
        XCTAssertTrue(delegate.validateMenuItem(sidebar))
        XCTAssertEqual(sidebar.title, PlayerText.string("Hide Sidebar"))
        XCTAssertTrue(delegate.validateMenuItem(playlist))
        XCTAssertEqual(playlist.title, PlayerText.string("Hide Playlist"))
        model.togglePlaylist()
        XCTAssertTrue(model.isMarkerPaneVisible)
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
}
