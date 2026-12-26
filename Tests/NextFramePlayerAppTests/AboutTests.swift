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
    func testProjectLinksFollowLanguageAndExposeOfficialEntries() {
        XCTAssertEqual(ProjectLinks.website(for: .english).absoluteString, "https://ixiehao.github.io/NextFramePlayer/")
        XCTAssertEqual(ProjectLinks.website(for: .simplifiedChinese).absoluteString,
                       "https://ixiehao.github.io/NextFramePlayer/zh/")
        XCTAssertEqual(ProjectLinks.website(for: .japanese).absoluteString,
                       "https://ixiehao.github.io/NextFramePlayer/ja/")
        XCTAssertTrue(["https://ixiehao.github.io/NextFramePlayer/",
                      "https://ixiehao.github.io/NextFramePlayer/zh/",
                      "https://ixiehao.github.io/NextFramePlayer/ja/"]
            .contains(ProjectLinks.website(for: .system).absoluteString))
        XCTAssertEqual(ProjectLinks.repository.absoluteString, "https://github.com/ixiehao/NextFramePlayer")
        XCTAssertEqual(ProjectLinks.issues.absoluteString,
                       ProjectLinks.repository.absoluteString + "/issues/new/choose")
        XCTAssertEqual(ProjectLinks.developer.absoluteString, "https://github.com/ixiehao")
        for language in PlayerLanguage.allCases {
            XCTAssertEqual(ProjectLinks.website(for: language).scheme, "https")
            XCTAssertTrue(ProjectLinks.website(for: language).absoluteString.hasSuffix("/"))
        }
    }

    @MainActor
    func testAboutIsFirstMenuItemAndOpenWindowFollowsLanguage() throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let previousWindowsMenu = app.windowsMenu
        let previousHelpMenu = app.helpMenu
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
            app.helpMenu = previousHelpMenu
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
    @MainActor
    func testHelpMenuUsesNativeRoleAndWindowFollowsLanguage() throws {
        let app = NSApplication.shared
        let previousMenu = app.mainMenu
        let previousWindowsMenu = app.windowsMenu
        let previousHelpMenu = app.helpMenu
        let previousLanguage = PlayerText.language
        let previousRaw = UserDefaults.standard.string(forKey: "player.language")
        let domain = "NextFramePlayer.HelpTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let model = PlayerModel(defaults: defaults)
        let delegate = PlayerAppDelegate(model: model)
        defer {
            for window in app.windows where window is HelpWindow { window.close() }
            app.mainMenu = previousMenu
            app.windowsMenu = previousWindowsMenu
            app.helpMenu = previousHelpMenu
            PlayerText.setLanguage(previousLanguage)
            if previousRaw == nil { UserDefaults.standard.removeObject(forKey: "player.language") }
            model.close()
            defaults.removePersistentDomain(forName: domain)
        }

        func choose(_ language: PlayerLanguage) {
            let entry = NSMenuItem()
            entry.representedObject = language.rawValue
            delegate.perform(NSSelectorFromString("changeLanguage:"), with: entry)
        }
        choose(.english)
        let english = try XCTUnwrap(app.helpMenu)
        XCTAssertTrue(app.mainMenu?.items.last?.submenu === english)
        XCTAssertEqual(english.title, "Help")
        let entry = try XCTUnwrap(english.items.first { $0.action == NSSelectorFromString("openHelp") })
        XCTAssertEqual(entry.title, "NextFramePlayer Help")
        XCTAssertTrue(app.sendAction(try XCTUnwrap(entry.action), to: entry.target, from: entry))
        let window = try XCTUnwrap(app.windows.first { $0 is HelpWindow })
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.title, "NextFramePlayer Help")
        choose(.simplifiedChinese)
        XCTAssertEqual(app.helpMenu?.title, "帮助")
        XCTAssertEqual(window.title, "NextFramePlayer 帮助")
    }
}
