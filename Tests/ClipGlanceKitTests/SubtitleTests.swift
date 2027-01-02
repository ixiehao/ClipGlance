import AppKit
import AVFoundation
import UniformTypeIdentifiers
import XCTest
@testable import ClipGlanceKit

final class SubtitleTests: XCTestCase {
    func testSRTAndVTTUseCueBoundariesAndOverlap() throws {
        let srt = "\u{feff}1\r\n00:00:01,000 --> 00:00:02,500\r\nこんにちは\r\n世界\r\n\r\n2\r\n00:00:02,000 --> 00:00:03,000\r\n<b>重叠</b>"
        let document = try SubtitleDocument(data: Data(srt.utf8), format: "srt")
        XCTAssertNil(document.text(at: 0.99))
        XCTAssertEqual(document.text(at: 1), "こんにちは\n世界")
        XCTAssertEqual(document.text(at: 2), "こんにちは\n世界\n重叠")
        XCTAssertEqual(document.text(at: 2.5), "重叠")
        XCTAssertNil(document.text(at: 3))
        let vtt = "WEBVTT\n\nNOTE ignored\n00:01.000 --> 00:10.000\nnot a cue\n\nchapter-1\n00:01.000 --> 00:02.000 align:start\n<c.yellow>A &amp; B</c>\n"
        let vttDocument = try SubtitleDocument(data: Data(vtt.utf8), format: "vtt")
        XCTAssertEqual(vttDocument.cues.count, 1)
        XCTAssertEqual(vttDocument.text(at: 1.5), "A & B")
        XCTAssertNil(vttDocument.text(at: 2))
    }

    func testASSPlainTextAndUTF16() throws {
        let ass = "[Script Info]\nTitle: Sample\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,{\\b1}Hello, world\\N你好"
        let document = try SubtitleDocument(data: Data(ass.utf8), format: "ass")
        XCTAssertEqual(document.text(at: 1.5), "Hello, world\n你好")
        let srt = "1\n00:00:01,000 --> 00:00:03,000\n双语字幕"
        let utf16 = try XCTUnwrap(srt.data(using: .utf16))
        XCTAssertEqual(try SubtitleDocument(data: utf16, format: "srt").text(at: 2), "双语字幕")
        XCTAssertThrowsError(try SubtitleDocument(data: Data("not subtitles".utf8), format: "srt"))
    }

    @MainActor
    func testSubtitlePickerConfiguresLocalSelectionAndCancellation() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set the primary synthetic fixture.")
        }
        _ = NSApplication.shared
        let session = PlaybackSession()
        defer { session.close() }
        session.chooseSubtitleFile(language: .english) { _ in
            XCTFail("An unopened session must not present a subtitle picker")
            return nil
        }
        session.open(URL(fileURLWithPath: path))
        try await waitFor { session.isReady }
        let priorChoice = session.subtitleSelection
        let priorFile = session.externalSubtitleURL
        session.chooseSubtitleFile(language: .japanese) { panel in
            XCTAssertEqual(panel.title, PlayerText.string("Add Subtitle File…", language: .japanese))
            XCTAssertFalse(panel.canChooseDirectories)
            XCTAssertTrue(panel.canChooseFiles)
            XCTAssertFalse(panel.allowsMultipleSelection)
            XCTAssertEqual(Set(panel.allowedContentTypes), Set(["srt", "vtt", "ass", "ssa"].compactMap { UTType(filenameExtension: $0) }))
            XCTAssertEqual(panel.directoryURL?.standardizedFileURL, session.url?.deletingLastPathComponent().standardizedFileURL)
            return nil
        }
        XCTAssertEqual(session.subtitleSelection, priorChoice)
        XCTAssertEqual(session.externalSubtitleURL, priorFile)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nfp-picker-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let subtitle = folder.appendingPathComponent("manual.srt")
        try "1\n00:00:01,000 --> 00:00:03,000\nPicker subtitle".write(to: subtitle, atomically: true, encoding: .utf8)
        session.chooseSubtitleFile(language: .english) { _ in subtitle }
        try await waitFor { session.subtitleSelection == .external && session.externalSubtitleURL == subtitle }
        session.seek(to: 1.5)
        try await waitFor { !session.isSeeking }
        XCTAssertEqual(session.externalSubtitleText, "Picker subtitle")
    }

    @MainActor
    func testNativeAndExternalSubtitlesRotationAndSwitch() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_SUBTITLE_VIDEO"],
              let primary = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set the subtitle and primary synthetic fixtures.")
        }
        let session = PlaybackSession()
        defer { session.close() }
        let video = URL(fileURLWithPath: path)
        session.open(video)
        try await waitFor { session.isReady && !session.subtitleTracks.isEmpty }
        let track = try XCTUnwrap(session.subtitleTracks.first)
        session.selectEmbeddedSubtitle(track.id)
        XCTAssertEqual(session.subtitleSelection, .embedded(track.id))
        let item = try XCTUnwrap(session.player.currentItem)
        let loadedGroup = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loadedGroup)
        XCTAssertNotNil(item.currentMediaSelection.selectedMediaOption(in: group))
        session.disableSubtitles()
        XCTAssertEqual(session.subtitleSelection, .off)
        XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: group))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nfp-subtitle-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let subtitle = folder.appendingPathComponent("manual.srt")
        try "1\n00:00:01,000 --> 00:00:02,000\nSample text\n\n2\n00:00:03,000 --> 00:00:05,000\nSecond caption".write(to: subtitle, atomically: true, encoding: .utf8)
        session.loadSubtitleFile(subtitle)
        try await waitFor { session.subtitleSelection == .external }
        XCTAssertEqual(session.externalSubtitleURL, subtitle)
        session.seek(to: 1.5)
        try await waitFor { !session.isSeeking }
        XCTAssertEqual(session.externalSubtitleText, "Sample text")
        session.adjustSubtitleDelay(by: 1)
        XCTAssertNil(session.externalSubtitleText)
        session.resetSubtitleDelay()
        XCTAssertEqual(session.externalSubtitleText, "Sample text")
        session.disableSubtitles()
        XCTAssertNil(session.externalSubtitleText)
        session.selectExternalSubtitle()
        XCTAssertEqual(session.externalSubtitleText, "Sample text")

        let identity = session.mediaID
        let originalSize = try XCTUnwrap(session.presentationSize)
        session.togglePlayback()
        session.rotateVideo(by: 1)
        XCTAssertTrue(session.isPlaying)
        XCTAssertEqual(session.mediaID, identity)
        XCTAssertTrue(session.player.currentItem === item)
        XCTAssertEqual(session.displaySize, CGSize(width: originalSize.height, height: originalSize.width))
        session.rotateVideo(by: -1)
        XCTAssertEqual(session.displaySize, originalSize)
        session.rotateVideo(by: -1)
        XCTAssertEqual(session.rotationQuarterTurns, 3)

        let other = folder.appendingPathComponent("other.mp4")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: primary), to: other)
        try "1\n00:00:01,000 --> 00:00:02,000\nAutomatically matched".write(to: other.deletingPathExtension().appendingPathExtension("srt"), atomically: true, encoding: .utf8)
        session.open(other, at: 1.5)
        try await waitFor { session.isReady && !session.isSeeking && session.subtitleSelection == .external }
        XCTAssertEqual(session.rotationQuarterTurns, 0)
        XCTAssertEqual(session.externalSubtitleText, "Automatically matched")
        XCTAssertEqual(session.externalSubtitleURL?.lastPathComponent, "other.srt")
        session.open(URL(fileURLWithPath: primary))
        try await waitFor { session.isReady }
        XCTAssertNil(session.externalSubtitleURL)
        XCTAssertNil(session.externalSubtitleText)
    }

    @MainActor
    func testHostCanOptOutOfAutomaticSidecarWithoutDisablingExplicitSubtitles() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_SUBTITLE_VIDEO"] else {
            throw XCTSkip("Set the subtitle synthetic fixture.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nfp-host-subtitle-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("preview.mp4")
        let sidecar = folder.appendingPathComponent("preview.srt")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: video)
        try "1\n00:00:01,000 --> 00:00:02,000\nHost caption".write(to: sidecar, atomically: true, encoding: .utf8)

        let session = PlaybackSession(automaticallyLoadsExternalSubtitles: false)
        defer { session.close() }
        session.open(video, at: 1.5)
        try await waitFor { session.isReady && !session.isSeeking && !session.subtitleTracks.isEmpty }
        // Wait beyond the automatic matching task used by the default policy.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(session.externalSubtitleURL)
        XCTAssertNil(session.externalSubtitleText)
        let track = try XCTUnwrap(session.subtitleTracks.first)
        session.selectEmbeddedSubtitle(track.id)
        XCTAssertEqual(session.subtitleSelection, .embedded(track.id))
        session.loadSubtitleFile(sidecar)
        try await waitFor { session.subtitleSelection == .external }
        XCTAssertEqual(session.externalSubtitleText, "Host caption")
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for subtitle playback state")
        throw NSError(domain: "NextFramePlayer.SubtitleTests", code: 1)
    }
}
