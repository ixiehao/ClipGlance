import AppKit
import XCTest
import SwiftUI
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
        XCTAssertEqual(ProjectLinks.website(for: .english).absoluteString, "https://ixiehao.github.io/ClipGlance/")
        XCTAssertEqual(ProjectLinks.website(for: .simplifiedChinese).absoluteString,
                       "https://ixiehao.github.io/ClipGlance/zh/")
        XCTAssertEqual(ProjectLinks.website(for: .japanese).absoluteString,
                       "https://ixiehao.github.io/ClipGlance/ja/")
        XCTAssertTrue(["https://ixiehao.github.io/ClipGlance/",
                      "https://ixiehao.github.io/ClipGlance/zh/",
                      "https://ixiehao.github.io/ClipGlance/ja/"]
            .contains(ProjectLinks.website(for: .system).absoluteString))
        XCTAssertEqual(ProjectLinks.repository.absoluteString, "https://github.com/ixiehao/ClipGlance")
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
        let metadata = ProcessInfo.processInfo.environment["NFP_QA_COMPONENT_METADATA"].flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
        let asset = metadata.flatMap { try? JSONDecoder().decode(CompatibilityEngineAsset.self, from: $0) }
        let model = PlayerModel(defaults: defaults, compatibilityAsset: asset)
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
        XCTAssertEqual(english.items.first { $0.action == NSSelectorFromString("openComponentSettings") }?.title, "Check Dependencies…")
        XCTAssertEqual(english.items.first { $0.action == NSSelectorFromString("chooseCompatibilityEngine") }?.title, "Download Compatibility Engine…")
        XCTAssertNil(english.items.first { $0.action == NSSelectorFromString("downloadCompatibilitySource") })
        let settings = try XCTUnwrap(app.mainMenu?.items.first?.submenu?.items.first { $0.action == NSSelectorFromString("openSettings") })
        XCTAssertTrue(app.sendAction(try XCTUnwrap(settings.action), to: settings.target, from: settings))
        let settingsWindow = try XCTUnwrap(app.windows.first { $0.title == "Settings" && $0.isVisible })
        defer { settingsWindow.close() }
        XCTAssertEqual(model.compatibilityEngineStatus, .missing)
        XCTAssertEqual(settingsWindow.contentView?.frame.width, 760)
        XCTAssertEqual(settingsWindow.contentView?.frame.height, 560)
        func captureSettings(_ name: String) throws {
            guard let capture = ProcessInfo.processInfo.environment["NFP_QA_SETTINGS_CAPTURE"] else { return }
            let path = URL(fileURLWithPath: capture).deletingLastPathComponent().appendingPathComponent("settings-\(name).png")
            settingsWindow.makeKeyAndOrderFront(nil)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
            settingsWindow.displayIfNeeded()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-l", String(settingsWindow.windowNumber), path.path]
            try process.run()
            process.waitUntilExit()
        }
        func captureLicenses(_ name: String, appearance: NSAppearance.Name) throws {
            guard let capture = ProcessInfo.processInfo.environment["NFP_QA_SETTINGS_CAPTURE"] else { return }
            let path = URL(fileURLWithPath: capture).deletingLastPathComponent().appendingPathComponent("licenses-\(name).png")
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 500),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.appearance = NSAppearance(named: appearance)
            panel.title = ComponentSettingsText.localized(model.language).licenseTitle
            panel.contentView = NSHostingView(rootView: AboutLicensesView(model: model))
            panel.center()
            panel.makeKeyAndOrderFront(nil)
            defer { panel.orderOut(nil) }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-l", String(panel.windowNumber), path.path]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
        }
        try captureSettings("english")
        try captureLicenses("english-light", appearance: .aqua)
        model.settingsSection = .playback
        try captureSettings("playback-english")
        model.settingsSection = .components
        let entry = try XCTUnwrap(english.items.first { $0.action == NSSelectorFromString("openHelp") })
        XCTAssertEqual(entry.title, "ClipGlance Help")
        XCTAssertTrue(app.sendAction(try XCTUnwrap(entry.action), to: entry.target, from: entry))
        let window = try XCTUnwrap(app.windows.first { $0 is HelpWindow })
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.title, "ClipGlance Help")
        choose(.simplifiedChinese)
        XCTAssertEqual(app.helpMenu?.title, "帮助")
        XCTAssertEqual(window.title, "ClipGlance 帮助")
        XCTAssertEqual(app.helpMenu?.items.first { $0.action == NSSelectorFromString("chooseCompatibilityEngine") }?.title, "下载安装兼容引擎…")
        XCTAssertNil(app.helpMenu?.items.first { $0.action == NSSelectorFromString("downloadCompatibilitySource") })
        try captureSettings("zh-Hans")
        try captureLicenses("zh-Hans-dark", appearance: .darkAqua)
        XCTAssertTrue(ComponentSettingsText.localized(.simplifiedChinese).sourcePurpose.contains("普通用户无需安装"))
        for language in [PlayerLanguage.traditionalChinese, .japanese] {
            choose(language)
            let copy = StandaloneCompatibility.copy(language)
            XCTAssertEqual(app.helpMenu?.items.first { $0.action == NSSelectorFromString("chooseCompatibilityEngine") }?.title, copy.download + "…")
            XCTAssertNil(app.helpMenu?.items.first { $0.action == NSSelectorFromString("downloadCompatibilitySource") })
            try captureSettings(language == .japanese ? "ja" : "zh-Hant")
            try captureLicenses(language == .japanese ? "ja-light" : "zh-Hant-light", appearance: .aqua)
        }
        model.settingsSection = .playback
        try captureSettings("playback-ja")
        model.settingsSection = .components
    }
}
