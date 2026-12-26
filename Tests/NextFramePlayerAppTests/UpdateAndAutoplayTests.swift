import XCTest
@testable import NextFramePlayerApp

final class UpdateAndAutoplayTests: XCTestCase {
    @MainActor
    func testAutoplayPreferencePersistsAndRestoresDefault() {
        let domain = "NextFramePlayer.autoplay.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        XCTAssertFalse(model.autoplayOnOpen)
        model.autoplayOnOpen = true
        XCTAssertTrue(PlayerModel(defaults: defaults).autoplayOnOpen)
        model.restoreDefaultPreferences()
        XCTAssertFalse(PlayerModel(defaults: defaults).autoplayOnOpen)
    }

    @MainActor
    func testStableVersionParsingAndComparison() {
        XCTAssertEqual(UpdateChecker.version("v1.2.3"), [1, 2, 3])
        XCTAssertNil(UpdateChecker.version("v1.2.3-beta.1"))
        XCTAssertNil(UpdateChecker.version("Kit-v1.2.3"))
        XCTAssertNil(UpdateChecker.version("v1.2.3/extra"))
        XCTAssertTrue(UpdateChecker.isNewer([1, 10], than: [1, 9, 9]))
        XCTAssertFalse(UpdateChecker.isNewer([1, 2], than: [1, 2, 0]))
    }

    @MainActor
    func testUpdateResponsesRejectUnexpectedDestinationsAndPrereleases() throws {
        let endpoint = URL(string: "https://github.com/ixiehao/NextFramePlayer/releases/latest")!
        func response(_ status: Int, _ location: String? = nil) -> HTTPURLResponse {
            HTTPURLResponse(url: endpoint, statusCode: status, httpVersion: nil,
                            headerFields: location.map { ["Location": $0] })!
        }
        let url = URL(string: "https://github.com/ixiehao/NextFramePlayer/releases/tag/v1.2.0")!
        XCTAssertEqual(UpdateChecker.interpret(response(302, url.absoluteString), endpoint: endpoint, current: "1.1.0"), .available("v1.2.0", url))
        XCTAssertEqual(UpdateChecker.interpret(response(302, url.absoluteString), endpoint: endpoint, current: "1.2.0"), .current)
        XCTAssertEqual(UpdateChecker.interpret(response(404), endpoint: endpoint, current: "1"), .noRelease)
        XCTAssertEqual(UpdateChecker.interpret(response(302, "https://github.com/ixiehao/NextFramePlayer/releases"), endpoint: endpoint, current: "1"), .noRelease)
        XCTAssertEqual(UpdateChecker.interpret(response(302, "https://example.com/ixiehao/NextFramePlayer/releases/tag/v9"), endpoint: endpoint, current: "1"), .failed)
        XCTAssertEqual(UpdateChecker.interpret(response(302, "https://github.com:8443/ixiehao/NextFramePlayer/releases/tag/v9"), endpoint: endpoint, current: "1"), .failed)
        XCTAssertEqual(UpdateChecker.interpret(response(302, "/ixiehao/NextFramePlayer/releases/tag/v2-beta"), endpoint: endpoint, current: "1"), .noRelease)
    }

    @MainActor
    func testAutoplayAppliesToOpeningAndSelectingFiles() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_VIDEO to a synthetic video.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("autoplay-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("a.mp4")
        let second = directory.appendingPathComponent("b.mp4")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: first)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: second)
        let domain = "NextFramePlayer.autoplay.media.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        func wait(_ predicate: () -> Bool) async -> Bool {
            for _ in 0..<400 {
                if predicate() { return true }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            return false
        }
        model.autoplayOnOpen = true
        model.open([first, second])
        let started = await wait { model.session.isReady && model.session.isPlaying }
        XCTAssertTrue(started)
        model.autoplayOnOpen = false
        model.selectVideo(second)
        let selected = await wait { model.session.isReady && model.session.url == second.standardizedFileURL }
        XCTAssertTrue(selected)
        XCTAssertFalse(model.session.isPlaying)
    }
}
