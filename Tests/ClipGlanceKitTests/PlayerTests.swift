import AppKit
import AVFoundation
import XCTest
@testable import ClipGlanceKit
@testable import NextFrameMediaPlaybackWheelTestSupport

final class PlayerTests: XCTestCase {
    func testCompactControlsProtectSmallVideoAndRestoreWithHysteresis() {
        func compact(_ width: CGFloat, _ height: CGFloat, wasCompact: Bool = false) -> Bool {
            PlayerControlPresentation.usesCompact(size: CGSize(width: width, height: height),
                                                  showsFilmstrip: true, hasMarkers: false, overlays: true,
                                                  wasCompact: wasCompact)
        }
        XCTAssertTrue(compact(392, 220))
        XCTAssertFalse(compact(920, 518))
        XCTAssertFalse(compact(320, 600))
        XCTAssertFalse(compact(800, 405))
        XCTAssertTrue(compact(800, 405, wasCompact: true))
        XCTAssertFalse(compact(800, 440, wasCompact: true))
    }

    func testTimelineBoundsAndTimeParser() {
        XCTAssertEqual(PlayerTime.time(at: -20, width: 100, duration: 12), 0)
        XCTAssertEqual(PlayerTime.time(at: 50, width: 100, duration: 12), 6)
        XCTAssertEqual(PlayerTime.time(at: 150, width: 100, duration: 12), 12)
        XCTAssertEqual(PlayerTime.time(at: .nan, width: 100, duration: 12), 0)
        XCTAssertEqual(PlayerTime.code(3_599.9996), "01:00:00.000")
    }

    func testHorizontalWheelMatchesTimelineDirectionAndPreservesVertical() {
        XCTAssertEqual(PlaybackWheelDelta.seconds(horizontal: 20, vertical: 0, precise: true, fine: false), 1)
        XCTAssertEqual(PlaybackWheelDelta.seconds(horizontal: -20, vertical: 0, precise: true, fine: false), -1)
        XCTAssertEqual(PlaybackWheelDelta.seconds(horizontal: 20, vertical: 0, precise: true, fine: true), 0.2)
        XCTAssertEqual(PlaybackWheelDelta.seconds(horizontal: 0, vertical: -1, precise: false, fine: false), 5)
        XCTAssertEqual(PlaybackWheelDelta.seconds(horizontal: 0, vertical: 1, precise: false, fine: false), -5)
    }

    @MainActor
    func testFilmstripSamplingAndTimeEntry() {
        XCTAssertEqual(FilmstripSampler.times(duration: 12, count: 3), [2, 6, 10])
        XCTAssertTrue(FilmstripSampler.times(duration: 0, count: 3).isEmpty)
        XCTAssertEqual(PlayerView.parseTime("01:02:03.250"), 3723.25)
        XCTAssertEqual(PlayerView.parseTime("4.5"), 4.5)
        XCTAssertNil(PlayerView.parseTime("0:99"))
        XCTAssertNil(PlayerView.parseTime("nan"))
        XCTAssertEqual(PlaybackSession().openTimeout, 30)
        XCTAssertEqual(PlaybackSession(openTimeout: 60).openTimeout, 60)
        XCTAssertNil(PlaybackSession(openTimeout: nil).openTimeout)
    }

    @MainActor
    func testCustomControlIconsAreBundledTablerSVGs() throws {
        for name in ["player-play", "player-pause", "movie", "list-details", "volume", "volume-off", "maximize", "minimize",
                     "chevron-down", "check", "dots", "tag", "x", "plus", "info-circle", "badge-cc", "layout-sidebar-right", "picture-in-picture"] {
            let url = try XCTUnwrap(PlayerText.iconURL(name), "Missing Tabler icon: \(name)")
            XCTAssertEqual(url.lastPathComponent, "tabler-\(name).svg")
            XCTAssertNotNil(NSImage(contentsOf: url))
        }
    }

    @MainActor
    func testImmersiveChromeUsesTranslucentBackgrounds() {
        XCTAssertEqual(NSColor(PlayerPalette.titleOverlay).alphaComponent, 0.56, accuracy: 0.001)
        XCTAssertEqual(NSColor(PlayerPalette.controlsOverlay).alphaComponent, 0.64, accuracy: 0.001)
    }

    @MainActor
    func testNativePlaybackSeekAndSwitch() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_VIDEO to a silent locally generated H.264 sample.")
        }
        let file = URL(fileURLWithPath: path)
        let url = URL(fileURLWithPath: file.deletingLastPathComponent().path + "/./" + file.lastPathComponent)
        let session = PlaybackSession()
        defer { session.close() }
        session.open(url)
        await waitFor { session.isReady || session.state != .loading }
        XCTAssertEqual(session.state, .ready)
        guard session.isReady else { return }
        await waitFor { session.presentationSize != nil }
        XCTAssertEqual(session.presentationSize, session.player.currentItem?.presentationSize)
        XCTAssertGreaterThan(session.duration, 6)
        session.step(by: -1)
        await waitFor { !session.isSeeking }
        XCTAssertNil(session.lastCommit, "Boundary or unsuccessful stepping must not emit a new confirmation")

        session.seek(to: 4.5)
        await waitFor { !session.isSeeking }
        XCTAssertEqual(session.confirmedTime, 4.5, accuracy: 0.04)
        XCTAssertEqual(session.lastCommit?.requestedTime, 4.5)
        XCTAssertEqual(session.url, url.standardizedFileURL)
        XCTAssertEqual(session.lastCommit?.url, url.standardizedFileURL)
        let priorCommit = session.lastCommit
        session.completeFrameStep(nil)
        XCTAssertEqual(session.notice, "Could not confirm the frame step.")
        XCTAssertEqual(session.lastCommit, priorCommit, "A step with no confirmed progress must not publish a commit")
        XCTAssertEqual(session.confirmedTime, 4.5, accuracy: 0.04)
        session.step(by: 1)
        await waitFor { !session.isSeeking }
        XCTAssertGreaterThan(session.confirmedTime, 4.5)
        XCTAssertNil(session.lastCommit?.requestedTime)
        session.seek(to: 4.5)
        await waitFor { !session.isSeeking }
        session.scrubByWheel(-1, surface: .videoWheel)
        XCTAssertEqual(session.position, 3.5, accuracy: 0.04)
        session.finishScrub(.videoWheel)
        await waitFor { !session.isSeeking }
        XCTAssertEqual(session.confirmedTime, 3.5, accuracy: 0.04)
        XCTAssertFalse(session.isPlaying)

        session.togglePlayback()
        XCTAssertTrue(session.isPlaying)
        session.skip(by: 1)
        session.skip(by: 1)
        await waitFor { !session.isSeeking }
        XCTAssertTrue(session.isPlaying, "Rapid relative seeks must retain the original playback state")
        session.scrubByWheel(1, surface: .filmstripWheel)
        XCTAssertFalse(session.isPlaying)
        XCTAssertTrue(session.hasPlaybackIntent, "Keep the playback layout during a gesture that will resume")
        session.finishScrub(.filmstripWheel)
        XCTAssertTrue(session.hasPlaybackIntent, "Keep the playback layout through the final precise seek")
        await waitFor { !session.isSeeking }
        XCTAssertTrue(session.isPlaying)

        session.scrubByWheel(2, surface: .videoWheel)
        session.open(url, at: 1)
        await waitFor { session.state != .loading && !session.isSeeking }
        XCTAssertEqual(session.state, .ready)
        XCTAssertEqual(session.confirmedTime, 1, accuracy: 0.04)
        session.close()
        XCTAssertEqual(session.state, .empty)
        XCTAssertNil(session.player.currentItem)
        XCTAssertNil(session.presentationSize)
    }

    @MainActor
    func testAwaitableHostSeekReturnsOnlyCurrentConfirmation() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_VIDEO to a locally generated H.264 sample.")
        }
        let session = PlaybackSession()
        defer { session.close() }
        session.open(URL(fileURLWithPath: path))
        await waitFor { session.isReady || session.state != .loading }
        XCTAssertTrue(session.isReady)
        let initial = await session.seekAndWait(to: 4.5)
        let moment = try XCTUnwrap(initial)
        XCTAssertEqual(moment.confirmedTime, 4.5, accuracy: 0.001)
        let pending = Task { await session.seekAndWait(to: 7) }
        await Task.yield()
        pending.cancel()
        session.pauseAndCancelPendingTransport()
        let cancelled = await pending.value
        XCTAssertNil(cancelled)
        XCTAssertFalse(session.hasPlaybackIntent)
        let result = await session.seekAndWait(to: 2.25)
        let latest = try XCTUnwrap(result)
        XCTAssertEqual(latest.requestedTime, 2.25)
        XCTAssertEqual(latest.confirmedTime, 2.25, accuracy: 0.001)
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Timed out waiting for the player")
    }
}
