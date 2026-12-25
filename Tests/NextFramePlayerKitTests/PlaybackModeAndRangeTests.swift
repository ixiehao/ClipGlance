import AVFoundation
import CoreMedia
import XCTest
@testable import NextFramePlayerKit

final class PlaybackModeAndRangeTests: XCTestCase {
    private func fixture() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_VIDEO to a locally generated H.264 sample.")
        }
        return URL(fileURLWithPath: path)
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool, timeout: Int = 240) async {
        for _ in 0..<timeout {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Timed out waiting for the player")
    }

    @MainActor
    func testNaturalCompletionIsOneShotAndManualSeeksStaySilent() async throws {
        let url = try fixture()
        let session = PlaybackSession()
        defer { session.close() }
        session.open(url)
        await waitFor { session.isReady || session.state != .loading }
        XCTAssertTrue(session.isReady)
        guard session.isReady else { return }

        // A manual seek to the exact end shows the last frame and never completes playback.
        session.seek(to: session.duration)
        await waitFor { !session.isSeeking }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(session.completion)
        XCTAssertFalse(session.isPlaying)
        XCTAssertGreaterThan(session.confirmedTime, session.duration - 0.2)

        // A manual seek near the end is still silent until real playback reaches the end.
        session.seek(to: session.duration - 0.6)
        await waitFor { !session.isSeeking }
        XCTAssertNil(session.completion)
        session.togglePlayback()
        await waitFor { session.completion != nil }
        let completion = try XCTUnwrap(session.completion)
        XCTAssertEqual(completion.mediaID, session.mediaID)
        XCTAssertEqual(completion.url, session.url)
        XCTAssertFalse(session.isPlaying)

        // Starting playback again clears the stale completion event.
        session.togglePlayback()
        await waitFor { session.isPlaying }
        XCTAssertNil(session.completion)
        session.togglePlayback()
        await waitFor { !session.isPlaying }
    }

    @MainActor
    func testExplicitResumeWithinFinalHalfFrameCompletesNaturally() async throws {
        let session = PlaybackSession()
        defer { session.close() }
        session.open(try fixture())
        await waitFor { session.isReady || session.state != .loading }
        XCTAssertTrue(session.isReady)
        guard session.isReady else { return }

        let target = session.duration - min(0.008, session.frameDurationSeconds / 4)
        session.seek(to: target, resumePlayback: true)
        await waitFor { session.completion != nil }
        let completion = try XCTUnwrap(session.completion)
        XCTAssertTrue(session.isValidCompletion(completion))
        XCTAssertFalse(session.isPlaying)
        XCTAssertEqual(session.confirmedTime, session.duration, accuracy: session.frameDurationSeconds)

        session.seek(to: session.duration, resumePlayback: true)
        await waitFor { !session.isSeeking }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(session.isPlaying)
        XCTAssertNil(session.completion)

        session.togglePlayback()
        await waitFor { session.isPlaying }
        XCTAssertLessThan(session.confirmedTime, session.duration / 2)
    }

    @MainActor
    func testRangeLoopValidationSuppressionAndReset() async throws {
        let url = try fixture()
        let session = PlaybackSession()
        defer { session.close() }
        session.open(url)
        await waitFor { session.isReady || session.state != .loading }
        guard session.isReady else { return }

        XCTAssertFalse(session.setRangeEnd(at: 2.0))
        XCTAssertEqual(session.notice, "Set point A first.")
        XCTAssertNil(session.playbackRange)

        XCTAssertTrue(session.setRangeStart(at: 2.0))
        XCTAssertEqual(session.rangeStart, 2.0)
        XCTAssertNil(session.rangeEnd)
        XCTAssertFalse(session.isRangeLoopActive)
        XCTAssertEqual(session.position, 0, "Setting point A must not seek")

        XCTAssertFalse(session.setRangeEnd(at: 2.0))
        XCTAssertEqual(session.notice, "Point B must be later than point A by at least one frame.")
        XCTAssertFalse(session.setRangeEnd(at: 1.5))
        XCTAssertNil(session.playbackRange)

        XCTAssertTrue(session.setRangeEnd(at: 2.5))
        XCTAssertEqual(session.playbackRange, PlaybackRange(start: 2.0, end: 2.5))
        XCTAssertTrue(session.isRangeLoopActive)
        let item = try XCTUnwrap(session.player.currentItem)
        XCTAssertEqual(item.forwardPlaybackEndTime.seconds, 2.5, accuracy: 0.001)

        // Moving A past B invalidates B and stops the loop.
        XCTAssertTrue(session.setRangeStart(at: 3.0))
        XCTAssertNil(session.rangeEnd)
        XCTAssertFalse(session.isRangeLoopActive)
        XCTAssertTrue(CMTIME_IS_INVALID(item.forwardPlaybackEndTime))
        XCTAssertTrue(session.setRangeStart(at: 2.0))
        XCTAssertTrue(session.setRangeEnd(at: 2.5))
        XCTAssertTrue(session.isRangeLoopActive)

        // A manual seek outside the interval stops the loop but keeps A/B for re-enabling.
        session.seek(to: 5.0)
        await waitFor { !session.isSeeking }
        XCTAssertFalse(session.isRangeLoopActive)
        XCTAssertEqual(session.playbackRange, PlaybackRange(start: 2.0, end: 2.5))
        session.setRangeLoopActive(true)
        XCTAssertTrue(session.isRangeLoopActive)

        // Picture in Picture suspends the loop and restores the user's intent afterwards.
        session.setRangeLoopSuppressed(true)
        XCTAssertTrue(session.isRangeLoopSuppressed)
        XCTAssertFalse(session.isRangeLoopActive)
        XCTAssertEqual(session.notice, "Range loop is unavailable in Picture in Picture.")

        // The suspension cannot be bypassed from the menu or by editing A/B during PiP.
        session.setRangeLoopActive(true)
        XCTAssertFalse(session.isRangeLoopActive)
        XCTAssertEqual(session.notice, "Range loop is unavailable in Picture in Picture.")
        XCTAssertTrue(session.setRangeEnd(at: 2.6))
        XCTAssertEqual(session.playbackRange, PlaybackRange(start: 2.0, end: 2.6))
        XCTAssertFalse(session.isRangeLoopActive)
        XCTAssertEqual(session.notice, "Range loop is unavailable in Picture in Picture.")
        XCTAssertTrue(CMTIME_IS_INVALID(item.forwardPlaybackEndTime))

        // Leaving PiP must not resurrect the loop when the confirmed position is
        // outside the interval: the newest transport position wins and the A/B
        // points stay available for an explicit re-enable.
        session.setRangeLoopSuppressed(false)
        XCTAssertFalse(session.isRangeLoopSuppressed)
        XCTAssertFalse(session.isRangeLoopActive)
        XCTAssertNil(session.notice)
        XCTAssertEqual(session.playbackRange, PlaybackRange(start: 2.0, end: 2.6))
        XCTAssertTrue(CMTIME_IS_INVALID(item.forwardPlaybackEndTime))

        // Inside the interval the remembered intent is restored with the latest B.
        session.seek(to: 2.2)
        await waitFor { !session.isSeeking }
        session.setRangeLoopActive(true)
        XCTAssertTrue(session.isRangeLoopActive)
        XCTAssertEqual(item.forwardPlaybackEndTime.seconds, 2.6, accuracy: 0.001)

        session.setRangeLoopSuppressed(true)
        XCTAssertFalse(session.isRangeLoopActive)
        session.setRangeLoopSuppressed(false)
        XCTAssertTrue(session.isRangeLoopActive)
        XCTAssertNil(session.notice)
        XCTAssertEqual(item.forwardPlaybackEndTime.seconds, 2.6, accuracy: 0.001)

        // A transport move outside the interval while PiP owns playback cancels the
        // restore intent, keeps the new position and leaves the native endpoint off.
        session.setRangeLoopSuppressed(true)
        XCTAssertFalse(session.isRangeLoopActive)
        session.seek(to: 8.0)
        await waitFor { !session.isSeeking }
        XCTAssertEqual(session.confirmedTime, 8.0, accuracy: 0.05)
        session.setRangeLoopSuppressed(false)
        XCTAssertFalse(session.isRangeLoopSuppressed)
        XCTAssertFalse(session.isRangeLoopActive)
        XCTAssertNil(session.notice)
        XCTAssertEqual(session.playbackRange, PlaybackRange(start: 2.0, end: 2.6))
        XCTAssertTrue(CMTIME_IS_INVALID(item.forwardPlaybackEndTime))
        XCTAssertEqual(session.confirmedTime, 8.0, accuracy: 0.05)

        // Clearing restores natural end-of-item playback.
        session.clearPlaybackRange()
        XCTAssertNil(session.rangeStart)
        XCTAssertNil(session.rangeEnd)
        XCTAssertNil(session.playbackRange)
        XCTAssertFalse(session.isRangeLoopActive)
        XCTAssertTrue(CMTIME_IS_INVALID(item.forwardPlaybackEndTime))
        XCTAssertEqual(session.completedRangeLoops, 0)

        // Opening another file clears the interval entirely.
        XCTAssertTrue(session.setRangeStart(at: 1.0))
        XCTAssertTrue(session.setRangeEnd(at: 2.0))
        session.open(url)
        await waitFor { session.state != .loading }
        await waitFor { session.isReady }
        XCTAssertNil(session.rangeStart)
        XCTAssertNil(session.rangeEnd)
        XCTAssertNil(session.playbackRange)
        XCTAssertFalse(session.isRangeLoopActive)
    }

    @MainActor
    func testRangeLoopWrapsToPointAAtEachBoundary() async throws {
        let url = try fixture()
        let session = PlaybackSession()
        defer { session.close() }
        session.open(url)
        await waitFor { session.isReady || session.state != .loading }
        guard session.isReady else { return }
        session.seek(to: 3.5)
        await waitFor { !session.isSeeking }
        XCTAssertTrue(session.setRangeStart(at: 3.5))
        XCTAssertTrue(session.setRangeEnd(at: 3.85))
        XCTAssertTrue(session.isRangeLoopActive)
        session.togglePlayback()
        await waitFor { session.completedRangeLoops >= 2 }
        XCTAssertNil(session.completion, "An active range loop owns the end of the item")
        XCTAssertTrue(session.isRangeLoopActive)
        XCTAssertGreaterThanOrEqual(session.position, 3.4)
        XCTAssertLessThanOrEqual(session.position, 3.95)
        session.togglePlayback()
        await waitFor { !session.isPlaying }
        XCTAssertNil(session.completion)
    }

    @MainActor
    func testVolumeStepsRoundClampAndLeaveMute() {
        let session = PlaybackSession()
        XCTAssertEqual(session.volume, 1)
        session.adjustVolume(by: 0.05)
        XCTAssertEqual(session.volume, 1, accuracy: 0.0001)
        session.adjustVolume(by: -0.05)
        XCTAssertEqual(session.volume, 0.95, accuracy: 0.0001)
        session.adjustVolume(by: -0.05)
        XCTAssertEqual(session.volume, 0.9, accuracy: 0.0001)
        session.setMuted(true)
        session.adjustVolume(by: 0.05)
        XCTAssertFalse(session.isMuted, "Raising the volume leaves mute")
        XCTAssertEqual(session.volume, 0.95, accuracy: 0.0001)
        session.setVolume(0.03)
        session.adjustVolume(by: -0.05)
        XCTAssertEqual(session.volume, 0, accuracy: 0.0001)
        session.adjustVolume(by: .nan)
        XCTAssertEqual(session.volume, 0, accuracy: 0.0001)
        session.setVolume(2)
        XCTAssertEqual(session.volume, 1, accuracy: 0.0001)
    }

    func testPlaybackRangeGeometryAndDisplayTitles() {
        let range = PlaybackRange(start: 42.2, end: 43.2)
        XCTAssertEqual(range.duration, 1.0, accuracy: 0.0001)
        XCTAssertTrue(range.contains(42.2))
        XCTAssertTrue(range.contains(43.2))
        XCTAssertTrue(range.contains(43.2004))
        XCTAssertFalse(range.contains(43.201))
        XCTAssertFalse(range.contains(42.199))
        XCTAssertEqual(PlaybackRange(start: 5, end: 3).duration, 0)
        XCTAssertEqual(TimeDisplayMode.allCases, [.elapsed, .remaining])
        XCTAssertEqual(TimeDisplayMode.elapsed.titleKey, "Total Duration")
        XCTAssertEqual(TimeDisplayMode.remaining.titleKey, "Remaining Time")
    }

    @MainActor
    func testTimeEntryValidation() {
        XCTAssertEqual(PlayerView.validatedTime("3.5", duration: 12), 3.5)
        XCTAssertEqual(PlayerView.validatedTime("00:01:23.500", duration: 120), 83.5)
        XCTAssertEqual(PlayerView.validatedTime(" 42.3 ", duration: 120), 42.3)
        XCTAssertEqual(PlayerView.validatedTime("12", duration: 12), 12)
        XCTAssertEqual(PlayerView.validatedTime("12.0004", duration: 12), 12)
        XCTAssertNil(PlayerView.validatedTime("12.01", duration: 12))
        XCTAssertNil(PlayerView.validatedTime("abc", duration: 12))
        XCTAssertNil(PlayerView.validatedTime("-1", duration: 12))
        XCTAssertNil(PlayerView.validatedTime("", duration: 12))
        XCTAssertNil(PlayerView.validatedTime("3.5", duration: 0))
    }
}
