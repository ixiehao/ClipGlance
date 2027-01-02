import AppKit
import Darwin
import Foundation
import Metal
import SwiftUI
@testable import ClipGlanceKit
import XCTest
@testable import NextFramePlayerApp

@MainActor
final class G1CompatibilityHandoffTests: XCTestCase {
    private func environment(_ key: String) throws -> URL {
        guard let value = ProcessInfo.processInfo.environment[key] else { throw XCTSkip("G1 trial runtime/fixture not configured") }
        return URL(fileURLWithPath: value)
    }

    private func configuredFixture(_ key: String) throws -> URL {
        _ = try environment("NFP_G1_RUNTIME")
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment[key], "\(key) is required when running G1")
        return URL(fileURLWithPath: path)
    }

    private func runtime() throws -> CompatibilityRuntime {
        let root = try environment("NFP_G1_RUNTIME")
        let runtime = CompatibilityRuntime(configuration: BackendConfiguration(library: root.appendingPathComponent("runtime/lib/libmpv.2.dylib")), trustedRoot: root)
        XCTAssertTrue(runtime.trustedAvailable, runtime.trustedError ?? "")
        return runtime
    }

    private func waitFor(_ label: String, timeout: Duration = .seconds(12), _ predicate: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTFail("G1 timeout: \(label)")
        throw BackendError.timedOut
    }

    private func exerciseNormalPlayer(_ model: PlayerModel, source: URL,
                                      readinessTimeout: Duration = .seconds(30)) async throws {
        model.autoplayOnOpen = false
        let pip = PlaybackPictureInPicture(session: model.session)
        let host = NSHostingView(rootView: RootView(model: model, session: model.session, pictureInPicture: pip,
                                                    onFullscreen: {}, onChromeVisibilityChange: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "ClipGlance"
        window.contentView = host
        window.center()
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        defer { window.orderOut(nil) }

        model.open([source])
        try await waitFor("normal player ready", timeout: readinessTimeout) {
            model.session.isReady && model.session.usesCompatibilityDecoder &&
            (model.session.compatibilityPlayback?.surface.observed ?? 0) > 0
        }
        let playback = try XCTUnwrap(model.session.compatibilityPlayback)
        XCTAssertEqual(model.session.url, source.standardizedFileURL)
        XCTAssertTrue(model.session.canStep)
        let commit = await model.session.seekAndWait(to: 2)
        XCTAssertEqual(try XCTUnwrap(commit).confirmedTime, 2, accuracy: 0.001)
        try await waitFor("confirmed frame 60") {
            playback.decoder.commit?.frameIndex == 60 &&
            playback.surface.confirmedDisplayedGeneration == playback.decoder.commit?.generation
        }
        XCTAssertEqual(try XCTUnwrap(playback.decoder.commit).confirmedSourceTime, 7, accuracy: 0.001)
        model.session.step(by: 1)
        try await waitFor("next frame") { playback.decoder.commit?.frameIndex == 61 && !model.session.isSeeking }
        let initial = model.session.confirmedTime
        let observed = playback.surface.observed
        model.session.togglePlayback()
        try await waitFor("continuous playback frames") {
            model.session.isPlaying && model.session.confirmedTime > initial + 0.15 && playback.surface.observed > observed + 2
        }
        model.session.togglePlayback()
        try await waitFor("pause confirmed") {
            !model.session.isPlaying && !model.session.isSeeking &&
            playback.surface.confirmedDisplayedGeneration == playback.decoder.commit?.generation
        }
        XCTAssertTrue(model.session.usesCompatibilityDecoder)
        XCTAssertTrue(NSApp.windows.allSatisfy { !($0.windowController is CompatibilityWindow) })
        if let capture = ProcessInfo.processInfo.environment["NFP_QA_INTEGRATED_CAPTURE"] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-l", String(window.windowNumber), capture]
            try process.run()
            process.waitUntilExit()
        }
        if let nativePath = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] {
            let native = URL(fileURLWithPath: nativePath)
            model.open([native])
            try await waitFor("native video restored", timeout: .seconds(20)) {
                model.session.isReady && model.session.url == native.standardizedFileURL && !model.session.usesCompatibilityDecoder
            }
            XCTAssertNil(model.session.compatibilityPlayback)
        }
        print("INTEGRATED_NORMAL_PLAYER_COMPATIBILITY_OK observed=\(playback.surface.observed - observed)")
    }

    func testStandaloneCompatibilityOpenAndSeek() async throws {
        _ = NSApplication.shared
        let source = try environment("NFP_G1_POSITIVE_FIXTURE")
        let bytes = try Data(contentsOf: source)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "nfp-g1-" + UUID().uuidString))
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        let engine = try runtime()
        model.session.compatibilityRuntimeProvider = { engine }
        try await exerciseNormalPlayer(model, source: source)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        print("G1_NFP_ENTRY_OK")
    }

    func testCompatibilityPortraitRotationPreservesDisplayAndFrameGeometry() async throws {
        _ = NSApplication.shared
        let source = try configuredFixture("NFP_G1_ROTATION_FIXTURE")
        let engine = try runtime()
        let session = PlaybackSession()
        session.compatibilityRuntimeProvider = { engine }
        defer { session.close() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 620),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PlayerView(session: session))
        window.center()
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        defer { window.orderOut(nil) }
        session.open(source)
        do {
            try await waitFor("portrait frame displayed", timeout: .seconds(30)) {
                if case .failed = session.state { return true }
                return session.isReady && session.usesCompatibilityDecoder &&
                    (session.compatibilityPlayback?.surface.observed ?? 0) > 0
            }
        } catch {
            let surface = session.compatibilityPlayback?.surface
            print("PORTRAIT_STATE \(session.state) surface=\(String(describing: surface?.bounds)) window=\(surface?.window != nil) failures=\(String(describing: surface?.failureReasons))")
            throw error
        }
        guard session.isReady else {
            let timeline = try await SourceTimelineProbe.read(source, ffprobe: engine.ffprobe)
            let probe = IntegratedCompatibilityPlayback(runtime: engine, source: source, timeline: timeline)
            defer { probe.close() }
            _ = try await probe.open()
            XCTFail("portrait session failed: \(session.state)")
            return
        }
        let playback = try XCTUnwrap(session.compatibilityPlayback)
        let initial = try XCTUnwrap(playback.decoder.commit)
        XCTAssertEqual(playback.surface.confirmedDisplayedGeneration, initial.generation)
        let size = try XCTUnwrap(session.displaySize)
        XCTAssertEqual(size.width / size.height, 3 / 5, accuracy: 0.001)
        XCTAssertEqual(Double(initial.width) / Double(initial.height), 3 / 5, accuracy: 0.01)
        XCTAssertEqual(playback.surface.bounds.width / playback.surface.bounds.height, 3 / 5, accuracy: 0.01)

        let capture = try await session.captureCurrentFrame()
        let sampler = FilmstripSampler()
        let axis = TimeAxis(duration: session.duration)
        await sampler.load(asset: nil, mediaID: session.mediaID, axis: axis, count: 1,
                           priority: 0, compatibility: playback)
        let sample = try XCTUnwrap(sampler.displayedSamples(mediaID: session.mediaID, axis: axis, count: 1).first ?? nil)
        XCTAssertEqual(Double(sample.image.width) / Double(sample.image.height), 3 / 5, accuracy: 0.02)

        // An asymmetric colored fixture detects padding, mirroring and rotation direction.
        func quadrants(_ image: CGImage) throws -> [Int] {
            let bitmap = NSBitmapImageRep(cgImage: image)
            return try [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)].map { x, y in
                let color = try XCTUnwrap(bitmap.colorAt(x: Int(Double(image.width) * x), y: Int(Double(image.height) * y))?.usingColorSpace(.deviceRGB))
                return (color.redComponent > 0.35 ? 1 : 0) + (color.greenComponent > 0.35 ? 2 : 0) + (color.blueComponent > 0.35 ? 4 : 0)
            }
        }
        let colors = try quadrants(capture.image)
        XCTAssertEqual(Set(colors), [1, 2, 3, 4])
        XCTAssertEqual(try quadrants(sample.image), colors)
        XCTAssertEqual(try quadrants(try XCTUnwrap(IntegratedCompatibilityPlayback.image(initial))), colors)

        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let pipeline = try XCTUnwrap(ScheduledMetalSurface.makePipeline(device: device))
        func renderedQuadrants(rotation: Int) throws -> [Int] {
            let width = rotation.isMultiple(of: 2) ? initial.width : initial.height
            let height = rotation.isMultiple(of: 2) ? initial.height : initial.width
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = .renderTarget
            let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            XCTAssertNil(ScheduledMetalSurface.encodePixels(device: device, pipeline: pipeline, buffer: buffer,
                                                            target: texture, width: initial.width, height: initial.height,
                                                            pixels: initial.pixelRGBA, rotation: rotation))
            buffer.commit()
            buffer.waitUntilCompleted()
            XCTAssertEqual(buffer.status, .completed)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            bytes.withUnsafeMutableBytes { raw in
                texture.getBytes(raw.baseAddress!, bytesPerRow: width * 4,
                                 from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            }
            return [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)].map { x, y in
                let offset = (Int(Double(height) * y) * width + Int(Double(width) * x)) * 4
                return (bytes[offset + 2] > 89 ? 1 : 0) + (bytes[offset + 1] > 89 ? 2 : 0) + (bytes[offset] > 89 ? 4 : 0)
            }
        }

        let moment = session.lastCommit
        for turns in 1...4 {
            session.rotateVideo(by: 1)
            let rotation = turns % 4
            try await waitFor("display rotation \(rotation)", timeout: .seconds(3)) {
                playback.surface.presentedRotationQuarterTurns == rotation &&
                playback.surface.confirmedDisplayedGeneration == playback.decoder.commit?.generation
            }
            let bounds = playback.surface.bounds
            let displaySize = try XCTUnwrap(session.displaySize)
            XCTAssertEqual(bounds.width / bounds.height, displaySize.width / displaySize.height, accuracy: 0.01)
            XCTAssertEqual(playback.surface.layer?.affineTransform(), .identity)
            let rotated = try await session.captureCurrentFrame()
            let expectedFrame = try PlaybackSession.rotatedFrame(capture.image, quarterTurns: rotation)
            XCTAssertEqual(try quadrants(rotated.image), try quadrants(expectedFrame))
            XCTAssertEqual(try renderedQuadrants(rotation: rotation), try quadrants(expectedFrame))
            XCTAssertEqual(session.lastCommit, moment)
        }

        let beforePlayback = session.confirmedTime
        let beforeReceipts = playback.surface.observed
        session.togglePlayback()
        session.rotateVideo(by: 1)
        try await waitFor("rotated playback continues on source time") {
            session.isPlaying && session.confirmedTime > beforePlayback + 0.1 && playback.surface.observed > beforeReceipts + 1 &&
            playback.surface.presentedRotationQuarterTurns == session.rotationQuarterTurns
        }
        session.togglePlayback()
        try await waitFor("rotated playback pauses on confirmed frame") {
            !session.isPlaying && !session.isSeeking && playback.surface.confirmedDisplayedGeneration == playback.decoder.commit?.generation
                && playback.surface.presentedRotationQuarterTurns == session.rotationQuarterTurns
        }
        print("G1_ROTATION_GEOMETRY_OK")
    }

    func testCompatibilitySurfaceDefersZeroBoundsCommit() async throws {
        _ = NSApplication.shared
        let source = try configuredFixture("NFP_G1_ROTATION_FIXTURE")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 240),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = content
        let surface = ScheduledMetalSurface(frame: .zero)
        content.addSubview(surface)
        window.center()
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        defer { surface.resetTiming(); window.orderOut(nil) }
        let commit = FrameCommit(source: source, frameIndex: 0, confirmedSourceTime: 0, engineTime: 0,
                                 width: 2, height: 2, pixelRGBA: Data(repeating: 0xFF, count: 16), generation: 43)
        XCTAssertFalse(surface.present(commit))
        XCTAssertEqual(surface.failureReasons["zero_bounds"], 1)
        XCTAssertNil(surface.confirmedDisplayedGeneration)
        surface.frame = content.bounds
        surface.layoutSubtreeIfNeeded()
        try await waitFor("commit presented after real layout") {
            surface.confirmedDisplayedGeneration == commit.generation
        }
        print("G1_ROTATION_ZERO_BOUNDS_OK")
    }

    func testCompatibilityUnifiedCloseKeepsSnapshotUntilWorkersRetire() async throws {
        _ = NSApplication.shared
        let source = try configuredFixture("NFP_G1_UNIFIED_CLOSE_FIXTURE")
        var engine: CompatibilityRuntime? = try runtime()
        let snapshot = try XCTUnwrap(engine?.snapshotPath)
        weak var releasedRuntime = engine
        var controller: CompatibilityWindow? = try CompatibilityWindow.open(source: source, start: 0, runtime: engine) { _ in }
        weak var releasedController = controller
        defer { controller?.close() }
        controller?.window?.level = .floating
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        try await waitFor("standalone window confirmed", timeout: .seconds(30)) {
            controller?.panel.applyButton.isEnabled == true
        }
        controller?.panel.unifiedButton.state = .on
        controller?.panel.playButton.performClick(nil)
        try await waitFor("system clock active workers", timeout: .seconds(30)) {
            guard let panel = controller?.panel else { return false }
            let workers = panel.g0WorkerProcessIDs()
            return panel.isUnifiedPlaybackActive && panel.unifiedPresented > 2 && workers.audio > 0 && workers.video > 0
        }
        let workers = try XCTUnwrap(controller?.panel.g0WorkerProcessIDs())
        let slider = try XCTUnwrap(controller?.panel.seekSlider)
        slider.doubleValue = min(slider.maxValue * 0.55, max(0, slider.maxValue - 0.1))
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
        // Close while an asynchronous worker seek is outstanding, then drop
        // all caller-owned references. The coordinator owns its runtime until
        // the active/retiring workers and seek have returned.
        controller?.close()
        controller = nil
        engine = nil
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshot), "in-flight teardown lost its runtime snapshot")

        func exists(_ pid: Int32) -> Bool {
            kill(pid, 0) == 0 || errno != ESRCH
        }
        try await waitFor("window and verified runtime retire", timeout: .seconds(30)) {
            let workersRunning = exists(workers.audio) || exists(workers.video)
            let snapshotExists = FileManager.default.fileExists(atPath: snapshot)
            if workersRunning { XCTAssertTrue(snapshotExists, "worker still running without its snapshot") }
            return !workersRunning && !snapshotExists && releasedRuntime == nil && releasedController == nil
        }
        print("G1_UNIFIED_CLOSE_OWNERSHIP_OK")
    }
    func testUnindexedCompatibilityStillPlays() async throws {
        _ = NSApplication.shared
        let source = try environment("NFP_G1_INVALID_TIMELINE_FIXTURE")
        let engine = try runtime()
        do {
            _ = try await SourceTimelineProbe.read(source, ffprobe: engine.ffprobe)
            XCTFail("Fixture unexpectedly has a complete exact timeline")
        } catch { XCTAssertEqual(error as? BackendError, .invalidTimeline) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "nfp-unindexed-" + UUID().uuidString))
        let model = PlayerModel(defaults: defaults)
        model.autoplayOnOpen = false
        model.session.compatibilityRuntimeProvider = { engine }
        defer { model.close() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 480),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PlayerView(session: model.session))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        model.open([source])
        try await waitFor("unindexed video ready", timeout: .seconds(30)) {
            model.session.isReady && model.session.usesCompatibilityDecoder &&
            (model.session.compatibilityPlayback?.surface.observed ?? 0) > 0
        }
        let playback = try XCTUnwrap(model.session.compatibilityPlayback)
        XCTAssertFalse(playback.hasExactTimeline)
        XCTAssertFalse(model.session.canStep)
        let observed = playback.surface.observed
        model.session.togglePlayback()
        try await waitFor("unindexed video playback") {
            playback.surface.observed > observed + 2 && model.session.position > 0.1
        }
        model.session.togglePlayback()
        try await waitFor("unindexed pause") { !model.session.isPlaying && !model.session.isSeeking }
        print("UNINDEXED_COMPATIBILITY_PLAYBACK_OK")
    }

    func testSplitEngineInstallAndPlayback() async throws {
        try await exerciseSplitEngineOffline(readinessTimeout: .seconds(12))
    }

    // Separate functional diagnosis, not a waiver of the original readiness gate.
    func testSplitEngineOfflineFunctionalReadiness() async throws {
        try await exerciseSplitEngineOffline(readinessTimeout: .seconds(30))
    }

    private func exerciseSplitEngineOffline(readinessTimeout: Duration) async throws {
        _ = NSApplication.shared
        let source = try environment("NFP_G1_POSITIVE_FIXTURE")
        let sourceBytes = try Data(contentsOf: source)
        let archive = try environment("NFP_SPLIT_ENGINE_ZIP")
        let metadata = try environment("NFP_SPLIT_ENGINE_METADATA")
        let asset = try JSONDecoder().decode(CompatibilityEngineAsset.self, from: Data(contentsOf: metadata))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nfp-split-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "nfp-split-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let selection = StandaloneCompatibility(defaults: defaults)
        XCTAssertThrowsError(try selection.configured())
        let bad = CompatibilityEngineAsset(url: asset.url, fileName: asset.fileName, bytes: asset.bytes, sha256: String(repeating: "0", count: 64))
        XCTAssertThrowsError(try selection.install(archive: archive, asset: bad, root: root))
        XCTAssertNil(defaults.string(forKey: StandaloneCompatibility.preferenceKey))
        let installed = try selection.install(archive: archive, asset: asset, root: root)
        XCTAssertTrue(installed.trustedAvailable)
        let saved = try XCTUnwrap(defaults.string(forKey: StandaloneCompatibility.preferenceKey))
        XCTAssertThrowsError(try selection.select(at: root.appendingPathComponent("missing")))
        XCTAssertEqual(defaults.string(forKey: StandaloneCompatibility.preferenceKey), saved)
        let offline = root.appendingPathComponent("offline", isDirectory: true)
        try FileManager.default.createDirectory(at: offline, withIntermediateDirectories: false)
        let unpack = Process()
        unpack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unpack.arguments = ["-x", "-k", archive.path, offline.path]
        try unpack.run()
        unpack.waitUntilExit()
        XCTAssertEqual(unpack.terminationStatus, 0)
        let folder = offline.appendingPathComponent(String(asset.fileName.dropLast(4)), isDirectory: true)
        XCTAssertTrue(try selection.select(at: folder).trustedAvailable)
        XCTAssertEqual(defaults.string(forKey: StandaloneCompatibility.preferenceKey), folder.appendingPathComponent("G0Runtime").path)
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        model.refreshCompatibilityEngineStatus()
        XCTAssertEqual(model.compatibilityEngineStatus, .ready)
        try await exerciseNormalPlayer(model, source: source, readinessTimeout: readinessTimeout)
        XCTAssertEqual(try Data(contentsOf: source), sourceBytes)
        print("SPLIT_ENGINE_INSTALL_AND_PLAYBACK_OK")
    }

    func testSplitEngineDownload() async throws {
        _ = NSApplication.shared
        guard let rawURL = ProcessInfo.processInfo.environment["NFP_SPLIT_ENGINE_URL"] else { throw XCTSkip("Local attachment HTTP server not configured") }
        let url = try XCTUnwrap(URL(string: rawURL))
        let metadata = try environment("NFP_SPLIT_ENGINE_METADATA")
        let original = try JSONDecoder().decode(CompatibilityEngineAsset.self, from: Data(contentsOf: metadata))
        let asset = CompatibilityEngineAsset(url: url, fileName: original.fileName, bytes: original.bytes, sha256: original.sha256)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nfp-split-download-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "nfp-split-download-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let selection = StandaloneCompatibility(defaults: defaults)
        let runtime = try await selection.download(asset, language: .english, installationRoot: root)
        XCTAssertTrue(runtime.trustedAvailable)
        XCTAssertTrue(try selection.configured().trustedAvailable)
        let saved = defaults.string(forKey: StandaloneCompatibility.preferenceKey)
        let missing = CompatibilityEngineAsset(url: url.deletingLastPathComponent().appendingPathComponent("missing-engine.zip"), fileName: asset.fileName, bytes: asset.bytes, sha256: asset.sha256)
        do {
            _ = try await selection.download(missing, language: .english, installationRoot: root)
            XCTFail("Missing attachment was accepted")
        } catch { XCTAssertEqual((error as? ComponentHTTPError)?.status, 404) }
        if let rawSlowURL = ProcessInfo.processInfo.environment["NFP_SPLIT_ENGINE_SLOW_URL"], let slowURL = URL(string: rawSlowURL) {
            let slow = CompatibilityEngineAsset(url: slowURL, fileName: asset.fileName, bytes: asset.bytes, sha256: asset.sha256)
            let operation = Task { @MainActor in try await selection.download(slow, language: .english, installationRoot: root) }
            try await waitFor("download progress panel") {
                NSApp.windows.contains { window in
                    guard window.isVisible, window.title == StandaloneCompatibility.copy(.english).download,
                          let stack = window.contentView as? NSStackView else { return false }
                    return stack.arrangedSubviews.compactMap { $0 as? NSProgressIndicator }.contains { $0.doubleValue > 0 }
                }
            }
            let panel = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.title == StandaloneCompatibility.copy(.english).download })
            let stack = try XCTUnwrap(panel.contentView as? NSStackView)
            let cancel = try XCTUnwrap(stack.arrangedSubviews.compactMap { $0 as? NSButton }.first)
            cancel.performClick(nil)
            do {
                _ = try await operation.value
                XCTFail("Cancelled download succeeded")
            } catch { XCTAssertEqual((error as? URLError)?.code, .cancelled) }
        }
        XCTAssertEqual(defaults.string(forKey: StandaloneCompatibility.preferenceKey), saved)
        let retried = try await selection.download(asset, language: .english, installationRoot: root)
        XCTAssertTrue(retried.trustedAvailable)
        XCTAssertTrue(try selection.configured().trustedAvailable)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".") })
        let source = try environment("NFP_G1_POSITIVE_FIXTURE")
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        model.refreshCompatibilityEngineStatus()
        XCTAssertEqual(model.compatibilityEngineStatus, .ready)
        try await exerciseNormalPlayer(model, source: source)
        print("SPLIT_ENGINE_DOWNLOAD_CANCEL_RETRY_OK")
    }

    func testOneClickComponentManagerInstallCancelRetryAndOffline() async throws {
        _ = NSApplication.shared
        let environmentVariables = ProcessInfo.processInfo.environment
        let publicDownload = environmentVariables["NFP_COMPONENT_PUBLIC_DOWNLOAD"] == "1"
        let meta = try environment("NFP_SPLIT_ENGINE_METADATA")
        let bundled = try JSONDecoder().decode(CompatibilityEngineAsset.self, from: Data(contentsOf: meta))
        guard let engineURL = publicDownload ? bundled.url : environmentVariables["NFP_SPLIT_ENGINE_URL"].flatMap(URL.init(string:)),
              let sourceURL = publicDownload ? bundled.sourceDownloadURL : environmentVariables["NFP_COMPONENT_SOURCE_URL"].flatMap(URL.init(string:)) else {
            throw XCTSkip("Component attachment server not configured")
        }
        let sourceBytes = try XCTUnwrap(bundled.sourceBytes)
        let sourceHash = try XCTUnwrap(bundled.sourceSHA256)
        let asset = CompatibilityEngineAsset(url: engineURL, fileName: bundled.fileName, bytes: bundled.bytes, sha256: bundled.sha256, sourceBytes: sourceBytes, sourceSHA256: sourceHash, sourceDownloadURL: sourceURL)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nfp-components-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "nfp-components-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = PlayerModel(defaults: defaults, compatibilityAsset: asset, componentInstallRoot: root)
        defer { model.close() }
        model.refreshCompatibilityEngineStatus()
        XCTAssertEqual(model.compatibilityEngineStatus, .missing)
        XCTAssertEqual(model.compatibilitySourceStatus, .missing)
        if !publicDownload {
            let missingURL = engineURL.deletingLastPathComponent().appendingPathComponent("missing-component.zip")
            let missing = CompatibilityEngineAsset(url: missingURL, fileName: asset.fileName, bytes: asset.bytes, sha256: asset.sha256)
            let missingModel = PlayerModel(defaults: defaults, compatibilityAsset: missing, componentInstallRoot: root)
            defer { missingModel.close() }
            missingModel.chooseCompatibilityEngine()
            try await waitFor("HTTP error") { !missingModel.compatibilityPreparing }
            XCTAssertEqual(missingModel.engineInstallation.phase, .failed(.http(404)))
            XCTAssertTrue(ComponentInstallationFailure.http(404).message(language: .simplifiedChinese).contains("HTTP 404"))
        }
        model.chooseCompatibilityEngine()
        try await waitFor("engine one-click ready", timeout: .seconds(publicDownload ? 600 : 30)) { !model.compatibilityPreparing }
        XCTAssertEqual(model.compatibilityEngineStatus, .ready)
        XCTAssertEqual(model.engineInstallation.phase, .idle)
        model.chooseCompatibilitySource()
        if !publicDownload {
            try await waitFor("source inline progress") {
                if case let .downloading(received, _) = model.sourceInstallation.phase { return received > 0 }
                return false
            }
            model.sourceInstallation.cancel()
            try await waitFor("source download cancelled") { !model.compatibilitySourcePreparing }
            XCTAssertEqual(model.compatibilitySourceStatus, .missing)
            XCTAssertEqual(model.sourceInstallation.phase, .idle)
            model.chooseCompatibilitySource()
        }
        try await waitFor("source one-click ready", timeout: .seconds(publicDownload ? 600 : 35)) { !model.compatibilitySourcePreparing }
        XCTAssertEqual(model.compatibilitySourceStatus, .ready)
        XCTAssertEqual(model.sourceInstallation.phase, .idle)
        let sourceFolder = try XCTUnwrap(model.compatibilitySourceLocation)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceFolder.appendingPathComponent("README.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceFolder.appendingPathComponent("arm64/build-records/INPUTS.sha256").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceFolder.appendingPathComponent("x86_64/build-records/INPUTS.sha256").path))
        XCTAssertEqual(try String(contentsOf: sourceFolder.appendingPathComponent(".nfp-corresponding-source-sha256"), encoding: .utf8), sourceHash)
        let restarted = PlayerModel(defaults: defaults, compatibilityAsset: asset, componentInstallRoot: root)
        defer { restarted.close() }
        restarted.refreshCompatibilityEngineStatus()
        XCTAssertEqual(restarted.compatibilityEngineStatus, .ready)
        XCTAssertEqual(restarted.compatibilitySourceStatus, .ready)
        let selection = StandaloneCompatibility(defaults: defaults)
        let localZIP = try environment("NFP_COMPONENT_SOURCE_ZIP")
        let sourceAsset = try XCTUnwrap(asset.sourceAsset)
        let bad = CompatibilityEngineAsset(url: sourceAsset.url, fileName: sourceAsset.fileName, bytes: sourceAsset.bytes, sha256: String(repeating: "0", count: 64))
        let otherRoot = root.appendingPathComponent("offline-source", isDirectory: true)
        do {
            _ = try await selection.installSourceOneClick(bad, language: .english, progress: ComponentInstallationProgress(), root: otherRoot, localArchive: localZIP, searchLocalCandidates: false)
            XCTFail("Mismatched local source was accepted")
        } catch { XCTAssertEqual((error as? TrustedRuntimeError)?.code, "COMPONENT_ARCHIVE_MISMATCH") }
        XCTAssertEqual(restarted.compatibilitySourceLocation, sourceFolder)
        let offline = try await selection.installSourceOneClick(sourceAsset, language: .english, progress: ComponentInstallationProgress(), root: otherRoot, localArchive: localZIP, searchLocalCandidates: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: offline.appendingPathComponent("README.md").path))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: otherRoot.path).contains { $0.hasPrefix(".") })
        print(publicDownload ? "PUBLIC_HTTPS_ONE_CLICK_ENGINE_AND_SOURCE_OK" : "ONE_CLICK_COMPONENT_ENGINE_AND_SOURCE_CANCEL_RETRY_OFFLINE_OK")
        if let capture = ProcessInfo.processInfo.environment["NFP_QA_COMPONENT_READY_CAPTURE"] {
            let host = NSHostingView(rootView: SettingsView(model: restarted))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "NextFramePlayer QA Settings"
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.center()
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(200))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-l", String(window.windowNumber), capture]
            try process.run()
            process.waitUntilExit()
            window.orderOut(nil)
            let licenseWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 500),
                                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
            licenseWindow.isReleasedWhenClosed = false
            licenseWindow.appearance = NSAppearance(named: .darkAqua)
            licenseWindow.contentView = NSHostingView(rootView: AboutLicensesView(model: restarted))
            licenseWindow.center()
            licenseWindow.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(200))
            let screenshot = Process()
            screenshot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            screenshot.arguments = ["-x", "-l", String(licenseWindow.windowNumber),
                                    URL(fileURLWithPath: capture).deletingLastPathComponent().appendingPathComponent("licenses-ready.png").path]
            try screenshot.run()
            screenshot.waitUntilExit()
            licenseWindow.orderOut(nil)
        }
        let fixture = try environment("NFP_G1_POSITIVE_FIXTURE")
        try await exerciseNormalPlayer(restarted, source: fixture)
    }

}
