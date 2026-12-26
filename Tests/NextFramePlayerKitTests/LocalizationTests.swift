import Foundation
import XCTest
@testable import NextFramePlayerKit

final class LocalizationTests: XCTestCase {
    func testEnglishAndChineseCatalogsShareKeysAndIncludeBuild14Entries() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/NextFramePlayerKit/Resources")
        func parse(_ language: String) throws -> [String: String] {
            let path = root.appendingPathComponent("\(language).lproj/Localizable.strings")
            let text = try String(contentsOf: path, encoding: .utf8)
            var result: [String: String] = [:]
            for line in text.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("\""), let separator = trimmed.range(of: "\" = \"") else { continue }
                let key = String(trimmed[trimmed.index(after: trimmed.startIndex)..<separator.lowerBound])
                let rest = trimmed[separator.upperBound...]
                guard let end = rest.range(of: "\";") else { continue }
                XCTAssertNil(result[key], "Duplicate localization key \(key) in \(language)")
                result[key] = String(rest[..<end.lowerBound])
            }
            return result
        }
        let english = try parse("en")
        let chinese = try parse("zh-Hans")
        XCTAssertEqual(Set(english.keys), Set(chinese.keys))
        let traditional = try parse("zh-Hant")
        XCTAssertEqual(Set(english.keys), Set(traditional.keys))
        let japanese = try parse("ja")
        XCTAssertEqual(Set(english.keys), Set(japanese.keys))
        for catalog in [traditional, japanese] {
            for (key, value) in catalog {
                XCTAssertFalse(value.isEmpty, "Empty translation for \(key)")
                XCTAssertEqual(value.components(separatedBy: "%@").count, key.components(separatedBy: "%@").count, "Placeholder mismatch for \(key)")
            }
        }
        XCTAssertGreaterThan(english.count, 180)
        for (key, value) in chinese {
            XCTAssertFalse(value.isEmpty, "Empty Chinese value for \(key)")
        }
        // Keys introduced for Build 14 must be translated in both catalogs.
        for key in ["Open Recent", "Playback Mode", "Repeat Playlist", "Stop at End", "Range Loop", "Set Point A",
                    "Jump to Time…", "Show Video Info…", "Always on Top", "Half Size", "Actual Size", "Fit to Screen",
                    "Settings", "Video Info", "Unavailable", "Restore Defaults", "Remove from Playlist",
                    "Reveal in Finder", "Nominal Frame Rate", "The file has been moved or deleted.",
                    "Point B must be later than point A by at least one frame.", "Copy Version",
                    "Version %@", "Version %@ (%@)", "Version unavailable", "Developed by",
                    "Website", "Source Code", "Report an Issue",
                    "Licenses & Acknowledgements", "License text unavailable", "Privacy", "Save History", "Clear History",
                    "History is off by default. Turning it on saves history on this Mac. Turning it off immediately clears recent videos and playback positions.",
                    "History is disabled", "Help", "NextFramePlayer Help", "Common Keyboard Shortcuts", "Find a frame", "Hide %@", "Quit %@"] {
            XCTAssertNotNil(chinese[key], "Missing Chinese localization for \(key)")
            XCTAssertEqual(english[key], key)
            XCTAssertNotEqual(chinese[key], key, "\(key) is not translated")
        }
    }
    @MainActor
    func testExplicitHostLanguagesDoNotChangeSharedLanguageOrPreferences() {
        let preference = UserDefaults.standard.string(forKey: "player.language")
        let originalLanguage = PlayerText.language
        XCTAssertEqual(PlayerText.string("Open Video…", language: .english), "Open Video…")
        XCTAssertEqual(PlayerText.string("Open Video…", language: .simplifiedChinese), "打开视频…")
        XCTAssertEqual(PlayerText.string("Play", language: .english), "Play")
        XCTAssertEqual(PlayerText.string("Play", language: .simplifiedChinese), "播放")
        XCTAssertEqual(PlayerText.string("Open Video…", language: .traditionalChinese), "打開影片…")
        XCTAssertEqual(PlayerText.string("Open Video…", language: .japanese), "ビデオを開く…")
        XCTAssertEqual(PlayerText.language, originalLanguage)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "player.language"), preference)
    }

    @MainActor
    func testSystemLanguageMatchesPreferredList() {
        XCTAssertEqual(PlayerText.systemLanguage(preferences: ["fr-FR", "zh-TW", "en-US"]), .traditionalChinese)
        XCTAssertEqual(PlayerText.systemLanguage(preferences: ["zh-CN", "en-US"]), .simplifiedChinese)
        XCTAssertEqual(PlayerText.systemLanguage(preferences: ["ja-JP", "en-US"]), .japanese)
        XCTAssertEqual(PlayerText.systemLanguage(preferences: ["fr-FR"]), .english)
    }
}
