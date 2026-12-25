import AppKit
import XCTest
@testable import NextFramePlayerApp
import NextFramePlayerKit

final class AboutTests: XCTestCase {
    @MainActor
    func testVersionUsesOnlyAvailableDistinctBundleValues() {
        let full = AboutVersion(name: "NextFramePlayer", version: "0.1.0", build: "14")
        XCTAssertEqual(full.copyText, "NextFramePlayer 0.1.0 (14)")
        for build in [nil, "", "0.1.0"] {
            XCTAssertEqual(AboutVersion(name: "NextFramePlayer", version: "0.1.0", build: build).copyText,
                           "NextFramePlayer 0.1.0")
        }
        XCTAssertEqual(AboutVersion(name: "NextFramePlayer", version: nil, build: "14").copyText, "NextFramePlayer 14")
        XCTAssertNil(AboutVersion(name: "NextFramePlayer", version: "", build: nil).copyText)
    }

    @MainActor
    func testAboutCopyUsesExactVersionAndDoesNotClearForMissingVersion() {
        _ = NSApplication.shared
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let version = AboutVersion(name: "NextFramePlayer", version: "0.1.0", build: "14")
        XCTAssertTrue(version.copy(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "NextFramePlayer 0.1.0 (14)")
        let unavailable = AboutVersion(name: "NextFramePlayer", version: nil, build: nil)
        XCTAssertFalse(unavailable.copy(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "NextFramePlayer 0.1.0 (14)")
    }

    @MainActor
    func testAboutIsFirstMenuItemAndOpenWindowFollowsLanguage() throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let previousWindowsMenu = app.windowsMenu
        let previousLanguage = PlayerText.language
        let previousRaw = UserDefaults.standard.string(forKey: "player.language")
        let domain = "NextFramePlayer.AboutTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let model = PlayerModel(defaults: defaults)
        let delegate = PlayerAppDelegate(model: model)
        defer {
            for window in app.windows where window is AboutWindow { window.close() }
            app.mainMenu = previousMenu
            app.windowsMenu = previousWindowsMenu
            PlayerText.setLanguage(previousLanguage)
            if previousRaw == nil { UserDefaults.standard.removeObject(forKey: "player.language") }
            defaults.removePersistentDomain(forName: domain)
            model.close()
        }

        func changeLanguage(_ language: PlayerLanguage) {
            let entry = NSMenuItem()
            entry.representedObject = language.rawValue
            delegate.perform(NSSelectorFromString("changeLanguage:"), with: entry)
        }

        func aboutItem() throws -> NSMenuItem {
            let menu = try XCTUnwrap(app.mainMenu?.items.first?.submenu)
            XCTAssertEqual(menu.items.first?.action, NSSelectorFromString("about"))
            XCTAssertTrue(menu.items[1].isSeparatorItem)
            XCTAssertFalse(menu.items.contains { $0.action == NSSelectorFromString("copyVersion") })
            XCTAssertFalse(menu.items.contains { $0.title == PlayerText.string("Copy Version") })
            return try XCTUnwrap(menu.items.first)
        }

        let bundleName = AboutVersion().name
        changeLanguage(.english)
        let english = try aboutItem()
        XCTAssertEqual(english.title, "About \(bundleName)")
        XCTAssertTrue(app.sendAction(try XCTUnwrap(english.action), to: english.target, from: english))
        let window = try XCTUnwrap(app.windows.first { $0 is AboutWindow })
        XCTAssertEqual(window.title, "About \(bundleName)")
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.contentView?.bounds.width, 360)
        XCTAssertGreaterThan(window.contentView?.bounds.height ?? 0, 180)

        changeLanguage(.simplifiedChinese)
        let chinese = try aboutItem()
        XCTAssertEqual(chinese.title, "关于 \(bundleName)")
        XCTAssertEqual(window.title, "关于 \(bundleName)")
        XCTAssertEqual(AboutVersion(name: "NextFramePlayer", version: "0.1.0", build: "14").displayText,
                       "版本 0.1.0 (14)")
        XCTAssertTrue(app.sendAction(try XCTUnwrap(chinese.action), to: chinese.target, from: chinese))
        XCTAssertEqual(app.windows.filter { $0 is AboutWindow && $0.isVisible }.count, 1)
    }
}
