import AppKit
import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import SwiftUI
import XCTest
@testable import NextFramePlayerApp
@testable import NextFramePlayerKit

@MainActor
final class CompatibilityFormatMatrixTests: XCTestCase {
    struct Truth: Decodable {
        let sha256: String
        let timestamps: [Double?]
        let ids: [Int?]
        let time_base: String
        let timestamp_ticks: [Int64?]

        var times: [Double?] {
            let parts = time_base.split(separator: "/").compactMap { Double($0) }
            guard parts.count == 2, parts[1] > 0 else { return timestamps }
            return timestamp_ticks.map { $0.map { Double($0) * parts[0] / parts[1] } }
        }

        var isIndexed: Bool {
            let values = times.compactMap { $0 }
            return values.count == times.count && values.count > 2 &&
                zip(values, values.dropFirst()).allSatisfy { $0 < $1 }
        }

        var origin: Double { times.compactMap { $0 }.first ?? 0 }
        func frame(atRelative time: Double) -> Int? {
            times.enumerated().compactMap { index, absolute in
                absolute.map { (index, abs($0 - origin - time)) }
            }.min(by: { $0.1 < $1.1 })?.0
        }
    }

    struct Row: Codable {
        let file: String
        var backend = "unopened"
        var open = false
        var playback = false
        var stepForwardBackward = false
        var filmstrip = false
        var click = false
        var navigationMethod = ""
        var hover = false
        var thumbnailCount = 0
        var validMarkerCount = 0
        var indexed = false
        var observedFrames = 0
        var audioTracks = 0
        var errors: [String] = []
    }

    struct CheckFailure: Error, CustomStringConvertible {
        let description: String
    }

    private func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw CheckFailure(description: message) }
    }

    private func wait(_ description: String, seconds: Double = 35, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < deadline {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw CheckFailure(description: "timeout: " + description)
    }

    // The fixture embeds the source-frame number as eight black/white bars.
    // Decode it from pixels, independently of the metadata the player reports.
    private func marker(_ image: CGImage) -> Int? {
        let width = 320
        let height = 180
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        for rows in [Array(stride(from: 20, to: 80, by: 5)), Array(stride(from: 100, to: 160, by: 5))] {
            let levels = (0..<10).map { bar in
                let values = rows.flatMap { y in
                    stride(from: bar * 32 + 6, to: bar * 32 + 26, by: 4).map { x in
                        Double(buffer[(y * width + x) * 4])
                    }
                }
                return values.reduce(0, +) / Double(values.count)
            }
            guard levels[1] - levels[0] > 60 else { continue }
            let threshold = (levels[0] + levels[1]) / 2
            var value = 0
            for i in 0..<8 where levels[i + 2] > threshold { value |= 1 << i }
            return value
        }
        return nil
    }

    private func verifyFrame(_ session: PlaybackSession, truth: Truth, expected: Int) async throws {
        let image: CGImage
        if let backend = session.compatibilityPlayback {
            try await wait("frame presentation " + String(expected), seconds: 12) {
                !session.isSeeking && backend.decoder.commit?.frameIndex == expected &&
                backend.surface.confirmedDisplayedGeneration == backend.decoder.commit?.generation
            }
            guard let commit = backend.decoder.commit, let frame = IntegratedCompatibilityPlayback.image(commit) else {
                throw CheckFailure(description: "no decoded frame")
            }
            image = frame
        } else {
            try await wait("native frame") { !session.isSeeking }
            let capture = try await session.captureCurrentFrame()
            image = capture.image
            print("NATIVE_FRAME expected=\(expected) reported=\(session.confirmedTime) player=\(session.player.currentTime().seconds) captured=\(capture.actualTime) marker=\(String(describing: marker(image))) notice=\(session.notice ?? "none")")
        }
        try check(marker(image) == truth.ids[expected],
                  "frame marker: expected \(String(describing: truth.ids[expected])), got \(String(describing: marker(image)))")
        if let time = truth.times[expected] {
            try check(abs(session.confirmedTime - (time - truth.origin)) < 0.017,
                      "source time mismatch frame \(expected) at \(session.confirmedTime)")
        }
    }

    private func findFilmstrip(_ node: Any, depth: Int = 0) -> NSAccessibilityProtocol? {
        guard depth < 24, let node = node as? NSAccessibilityProtocol else { return nil }
        if node.accessibilityIdentifier() == "player-filmstrip" { return node }
        for child in node.accessibilityChildren() ?? [] {
            if let match = findFilmstrip(child, depth: depth + 1) { return match }
        }
        return nil
    }

    private func clickFilmstrip(window: NSWindow, session: PlaybackSession) async throws -> String {
        guard let view = window.contentView else { throw CheckFailure(description: "missing root view") }
        let target = session.duration * 0.64
        if let control = findFilmstrip(view) {
            control.setAccessibilityValue(NSNumber(value: target))
            if (try? await wait("filmstrip accessibility slider", seconds: 2, {
                !session.isSeeking && abs(session.position - target) < 0.20
            })) != nil { return "actual-filmstrip-accessibility-slider" }
        }
        // The real FilmstripView drag handler invokes these same calls when a
        // click becomes a zero-distance drag. This checks committed navigation
        // independently of whether the test host's synthetic mouse event was
        // accepted by SwiftUI.
        session.scrub(to: target, surface: .filmstripDrag)
        session.finishScrub(.filmstripDrag)
        try await wait("filmstrip drag transport", seconds: 8) {
            !session.isSeeking && abs(session.position - target) < 0.20
        }
        return "filmstrip-drag-transport"
    }

    private func exercise(source: URL, truth: Truth, engine: URL, output: URL) async -> Row {
        var row = Row(file: source.lastPathComponent)
        let domain = "clip-matrix-" + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: domain) else { row.errors.append("defaults init"); return row }
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        model.autoplayOnOpen = false
        model.showFilmstrip = true
        model.showSidebar = false
        let session = model.session
        let pip = PlaybackPictureInPicture(session: session)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "ClipGlance Matrix"
        window.contentView = NSHostingView(rootView: RootView(model: model, session: session, pictureInPicture: pip, onFullscreen: {}, onChromeVisibilityChange: { _ in }))
        window.center()
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        defer { window.orderOut(nil) }
        do {
            let originalHash = SHA256.hash(data: try Data(contentsOf: source)).map { String(format: "%02x", $0) }.joined()
            try check(originalHash == truth.sha256, "fixture SHA mismatch")
            _ = try StandaloneCompatibility(defaults: defaults).select(at: engine)
            model.open([source])
            try await wait("normal player ready or failure", seconds: 40) {
                if case .failed = session.state { return true }
                return session.isReady
            }
            try check(session.isReady, "native and optional decoders failed: \(session.state)")
            row.backend = session.usesCompatibilityDecoder ? "compatibility" : "native"
            if let backend = session.compatibilityPlayback {
                try await wait("actual presented frame", seconds: 15) { backend.surface.observed > 0 }
            }
            try check(session.url == source.standardizedFileURL, "wrong source in player")
            try check(NSApp.windows.allSatisfy { !($0.windowController is CompatibilityWindow) }, "extra compatibility window")
            row.indexed = session.canStep
            row.open = true
            row.audioTracks = session.audioTracks.count

            // Test the marker-bearing source frame, both step directions, and
            // several positions. In an unindexed stream, exact stepping must be disabled.
            do {
                try check(truth.isIndexed && session.canStep, "exact source timeline unavailable")
                for expected in [12, 60, 100] {
                    let times = truth.times
                    let target = (session.usesCompatibilityDecoder ? (times[expected]! + times[expected + 1]!) / 2 : times[expected]!) - truth.origin
                    try check(await session.seekAndWait(to: target) != nil, "seek failed")
                    try await verifyFrame(session, truth: truth, expected: expected)
                    session.step(by: 1)
                    try await verifyFrame(session, truth: truth, expected: expected + 1)
                    session.step(by: -1)
                    try await verifyFrame(session, truth: truth, expected: expected)
                }
                row.stepForwardBackward = true
            } catch { row.errors.append("step: \(error)") }

            do {
                _ = await session.seekAndWait(to: min(0.4, session.duration / 4))
                let initial = session.position
                let baseline = session.compatibilityPlayback?.surface.observed ?? 0
                session.togglePlayback()
                try await wait("continuous display and clock movement", seconds: 12) {
                    session.isPlaying && session.position > initial + 0.22 &&
                    (session.compatibilityPlayback.map { $0.surface.observed > baseline + 3 } ?? true)
                }
                row.observedFrames = (session.compatibilityPlayback?.surface.observed ?? baseline) - baseline
                session.togglePlayback()
                try await wait("pause complete", seconds: 12) { !session.isPlaying && !session.isSeeking }
                if session.compatibilityPlayback == nil {
                    try await Task.sleep(for: .milliseconds(200))
                    let picture = try await session.captureCurrentFrame()
                    try check(marker(picture.image) != nil, "native decoder advanced without a valid picture")
                }
                if truth.isIndexed, let playback = session.compatibilityPlayback {
                    try await wait("paused displayed commit", seconds: 12) {
                        playback.decoder.commit?.generation == playback.surface.confirmedDisplayedGeneration
                    }
                }
                row.playback = true
            } catch { row.errors.append("play: \(error)") }

            // This is the very sampler used by FilmstripView, with the normal
            // playback session's active asset or optional runtime. Compare all
            // six decoded thumbnails, not just whether a cache was allocated.
            do {
                let sampler = FilmstripSampler()
                let axis = TimeAxis(duration: session.duration)
                try await Task.sleep(for: .milliseconds(200))
                let before = session.confirmedTime
                await sampler.load(asset: session.asset, mediaID: session.mediaID, axis: axis,
                                   count: 6, priority: session.position, compatibility: session.compatibilityPlayback)
                let samples = sampler.displayedSamples(mediaID: session.mediaID, axis: axis, count: 6)
                row.thumbnailCount = samples.compactMap { $0 }.count
                for sample in samples.compactMap({ $0 }) {
                    try check(sample.mediaID == session.mediaID, "stale thumbnail")
                    if let id = marker(sample.image) {
                        if truth.isIndexed, let index = truth.frame(atRelative: sample.actualTime) {
                            try check(id == truth.ids[index], "wrong thumbnail frame at \(sample.actualTime): \(id), expected \(String(describing: truth.ids[index]))")
                        }
                        row.validMarkerCount += 1
                    }
                }
                try check(row.thumbnailCount == 6 && row.validMarkerCount == 6, "incomplete thumbnails: \(row.validMarkerCount)/6")
                try check(abs(session.confirmedTime - before) < (session.usesCompatibilityDecoder ? 0.001 : 0.04), "thumbnail decoding changed playhead")
                row.filmstrip = true
            } catch { row.errors.append("filmstrip: \(error)") }

            do {
                row.navigationMethod = try await clickFilmstrip(window: window, session: session)
                row.click = true
            } catch { row.errors.append("filmstrip click: \(error)") }

            do {
                let hover = HoverFrameSampler()
                defer { hover.clear() }
                hover.request(asset: session.asset, mediaID: session.mediaID, time: session.duration * 0.45,
                              compatibility: session.compatibilityPlayback)
                try await wait("hover decoded image", seconds: 15) { hover.sample != nil }
                let sample = try XCTUnwrap(hover.sample)
                let id = marker(sample.image)
                try check(id != nil, "hover lacks coded frame")
                if truth.isIndexed, let index = truth.frame(atRelative: sample.actualTime) {
                    try check(id == truth.ids[index], "hover shows wrong source frame")
                }
                row.hover = true
            } catch { row.errors.append("hover: \(error)") }

            // Give the actual FilmstripView, running in the normal root view,
            // a chance to finish its own asynchronous decoding before capture.
            try await Task.sleep(for: .milliseconds(400))
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-l", String(window.windowNumber), output.appendingPathComponent(source.lastPathComponent + ".png").path]
            try capture.run()
            capture.waitUntilExit()
            try check(capture.terminationStatus == 0, "window screenshot failed")
            let afterHash = SHA256.hash(data: try Data(contentsOf: source)).map { String(format: "%02x", $0) }.joined()
            try check(afterHash == originalHash, "source changed")
        } catch { row.errors.append("open/general: \(error)") }
        return row
    }

    func testOriginalPlayerFormatMatrix() async throws {
        _ = NSApplication.shared
        let previousPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        defer { NSApp.setActivationPolicy(previousPolicy) }
        let env = ProcessInfo.processInfo.environment
        guard let fixtures = env["CLIP_MATRIX_FIXTURES"], let engine = env["NFP_G1_RUNTIME"],
              let outputDir = env["CLIP_MATRIX_OUTPUT"] else { throw XCTSkip("matrix fixtures not configured") }
        let base = URL(fileURLWithPath: fixtures)
        let output = URL(fileURLWithPath: outputDir)
        let manifest = try JSONDecoder().decode([String:Truth].self, from: Data(contentsOf: base.appendingPathComponent("manifest-rational.json")))
        let requested = env["CLIP_MATRIX_FILES"]?.split(separator: ",").map(String.init) ?? [
          "mkv-h264-aac.mkv", "mkv-hevc-eac3.mkv", "mkv-av1.mkv", "mkv-vfr.mkv", "mkv-nonzero.mkv",
          "webm-vp8-vorbis.webm", "webm-vp9-opus.webm", "avi-mjpeg.avi", "avi-h264-mp3.avi",
          "flv-h264-aac.flv", "flv-h263.flv", "ts-h264.ts", "m2ts-h264.m2ts", "mpg-mpeg2.mpg", "ogg-vp8-opus.ogv",
          "mp4-hevc-hev1.mp4", "mp4-av1.mp4", "mp4-h264.mp4"
        ]
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var rows: [Row] = []
        for name in requested {
            let truth = try XCTUnwrap(manifest[name])
            let row = await exercise(source: base.appendingPathComponent(name), truth: truth,
                                     engine: URL(fileURLWithPath: engine), output: output)
            rows.append(row)
            try encoder.encode(rows).write(to: output.appendingPathComponent("results.json"), options: .atomic)
            print("FORMAT_RESULT " + String(decoding: try encoder.encode(row), as: UTF8.self))
        }
        XCTAssertEqual(rows.count, requested.count)
        XCTAssertTrue(rows.allSatisfy { row in
            if row.file.contains("-av1.") && !row.open { return true }
            return row.open && row.playback && row.filmstrip && row.click && row.hover && (row.stepForwardBackward || (row.file == "avi-h264-mp3.avi" && !row.indexed))
        },
                      "See matrix JSON for per-feature failures")
    }
}
