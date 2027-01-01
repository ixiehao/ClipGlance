import AppKit
import Foundation
import SwiftUI
@testable import NextFramePlayerKit
import XCTest
@testable import NextFramePlayerApp

@MainActor
final class G1CompatibilityHandoffTests: XCTestCase {
    private func environment(_ key: String) throws -> URL {
        guard let value = ProcessInfo.processInfo.environment[key] else { throw XCTSkip("G1 trial runtime/fixture not configured") }
        return URL(fileURLWithPath: value)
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
