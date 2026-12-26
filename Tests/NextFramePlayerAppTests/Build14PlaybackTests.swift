import AppKit
import Foundation
import NextFramePlayerKit
import XCTest
@testable import NextFramePlayerApp

final class Build14PlaybackTests: XCTestCase {
    @MainActor
    private func waitFor(_ condition: () -> Bool, timeout: Int = 400) async {
        for _ in 0..<timeout {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Timed out waiting for playback state")
    }

    @MainActor
    func testPlaybackModesDriveEndOfItemBehaviorAcrossPlaylist() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_VIDEO to a locally generated H.264 sample.")
        }
        let source = URL(fileURLWithPath: path)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nfp-modes-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = directory.appendingPathComponent("a.mp4").standardizedFileURL
        let b = directory.appendingPathComponent("b.mp4").standardizedFileURL
        let c = directory.appendingPathComponent("c.mp4").standardizedFileURL
        for file in [a, b, c] { try FileManager.default.copyItem(at: source, to: file) }

        let domain = "NextFramePlayer.ModeTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        let session = model.session
        model.open([a, b, c])
        await waitFor { session.isReady && session.url == a }
        XCTAssertEqual(model.playlist, [a, b, c])
        XCTAssertEqual(model.playbackMode, .stopAtEnd)
        XCTAssertFalse(session.isPlaying, "A normal open still resumes paused")

        // stopAtEnd: a manual seek to the end stays on the same video.
        session.seek(to: session.duration)
        await waitFor { !session.isSeeking }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(session.url, a)
        XCTAssertFalse(session.isPlaying)
        XCTAssertNil(session.completion)

        // playThrough: natural completion opens the next item from its start and plays.
        model.playbackMode = .playThrough
        session.seek(to: session.duration - 0.4)
        await waitFor { !session.isSeeking }
        session.togglePlayback()
        await waitFor { session.url == b && session.isReady && session.isPlaying }
        XCTAssertEqual(model.currentPlaylistIndex, 1)
        XCTAssertLessThan(session.position, 1.0)
        session.togglePlayback()
        await waitFor { !session.isPlaying }

        // repeatOne: the same item replays from zero and keeps its playback state.
        model.playbackMode = .repeatOne
        session.seek(to: session.duration - 0.4)
        await waitFor { !session.isSeeking }
        session.togglePlayback()
        await waitFor { session.url == b && session.isPlaying && session.position < 1.0 }
        session.togglePlayback()
        await waitFor { !session.isPlaying }

        // repeatAll: the last item wraps around to the first item.
        model.playbackMode = .repeatAll
        session.seek(to: session.duration - 0.4)
        await waitFor { !session.isSeeking }
        session.togglePlayback()
        await waitFor { session.url == c && session.isReady && session.isPlaying }
        XCTAssertEqual(model.currentPlaylistIndex, 2)
        session.seek(to: session.duration - 0.4)
        await waitFor { !session.isSeeking }
        session.togglePlayback()
        await waitFor { session.url == a && session.isReady && session.isPlaying }
        XCTAssertEqual(model.currentPlaylistIndex, 0)
        session.togglePlayback()
        await waitFor { !session.isPlaying }

        // playThrough: the last item of the queue stops at the end.
        model.playbackMode = .playThrough
        model.selectVideo(c)
        await waitFor { session.url == c && session.isReady }
        session.seek(to: session.duration - 0.4)
        await waitFor { !session.isSeeking }
        session.togglePlayback()
        await waitFor { session.completion != nil }
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(session.url, c)
        XCTAssertFalse(session.isPlaying)
    }

    @MainActor
    func testMenuCommandsDriveSharedPlaybackState() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_VIDEO to a locally generated H.264 sample.")
        }
        let domain = "NextFramePlayer.CommandTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        defer { model.close() }
        let session = model.session
        let delegate = PlayerAppDelegate(model: model)
        func item(_ selector: String) -> NSMenuItem {
            NSMenuItem(title: "", action: NSSelectorFromString(selector), keyEquivalent: "")
        }
        model.open([URL(fileURLWithPath: path)])
        await waitFor { session.isReady }
        session.seek(to: 3.0)
        await waitFor { !session.isSeeking }

        // Menu titles expose the keyboard shortcuts and follow state.
        let play = item("togglePlayback")
        XCTAssertTrue(delegate.validateMenuItem(play))
        XCTAssertEqual(play.title, "\(PlayerText.string("Play")) (Space)")
        _ = delegate.perform(NSSelectorFromString("togglePlayback"))
        await waitFor { session.isPlaying }
        XCTAssertTrue(delegate.validateMenuItem(play))
        XCTAssertEqual(play.title, "\(PlayerText.string("Pause")) (Space)")
        _ = delegate.perform(NSSelectorFromString("togglePlayback"))
        await waitFor { !session.isPlaying }

        let mute = item("toggleMute")
        XCTAssertTrue(delegate.validateMenuItem(mute))
        XCTAssertEqual(mute.title, "\(PlayerText.string("Mute")) (M)")
        _ = delegate.perform(NSSelectorFromString("toggleMute"))
        XCTAssertTrue(session.isMuted)
        _ = delegate.validateMenuItem(mute)
        XCTAssertEqual(mute.title, "\(PlayerText.string("Unmute")) (M)")
        _ = delegate.perform(NSSelectorFromString("toggleMute"))
        XCTAssertFalse(session.isMuted)

        // Volume commands move in 5% steps and are reflected by the shared session.
        _ = delegate.perform(NSSelectorFromString("decreaseVolume"))
        XCTAssertEqual(session.volume, 0.95, accuracy: 0.0001)
        _ = delegate.perform(NSSelectorFromString("increaseVolume"))
        XCTAssertEqual(session.volume, 1, accuracy: 0.0001)

        // Jump-to-time focuses the existing time entry popover.
        let before = model.timeEntryRequest
        _ = delegate.perform(NSSelectorFromString("requestTimeJump"))
        XCTAssertEqual(model.timeEntryRequest, before + 1)

        // Start/end, five-frame steps and range commands are enabled with media.
        for selector in ["goToStart", "goToEnd", "previousFiveFrames", "nextFiveFrames", "setRangeStart"] {
            XCTAssertTrue(delegate.validateMenuItem(item(selector)), selector)
        }
        XCTAssertFalse(delegate.validateMenuItem(item("setRangeEnd")), "Point B needs point A first")
        _ = delegate.perform(NSSelectorFromString("setRangeStart"))
        XCTAssertNotNil(session.rangeStart)
        session.seek(to: 3.5)
        await waitFor { !session.isSeeking }
        let end = item("setRangeEnd")
        XCTAssertTrue(delegate.validateMenuItem(end))
        _ = delegate.perform(NSSelectorFromString("setRangeEnd"))
        let range = try XCTUnwrap(session.playbackRange)
        XCTAssertTrue(session.isRangeLoopActive)
        let toggle = item("toggleRangeLoop")
        XCTAssertTrue(delegate.validateMenuItem(toggle))
        XCTAssertEqual(toggle.state, .on)
        _ = delegate.perform(NSSelectorFromString("toggleRangeLoop"))
        XCTAssertFalse(session.isRangeLoopActive)
        _ = delegate.validateMenuItem(toggle)
        XCTAssertEqual(toggle.state, .off)
        // Picture in Picture suspends the loop and disables the Enable command.
        _ = delegate.perform(NSSelectorFromString("toggleRangeLoop"))
        XCTAssertTrue(session.isRangeLoopActive)
        session.setRangeLoopSuppressed(true)
        XCTAssertFalse(session.isRangeLoopActive)
        XCTAssertFalse(delegate.validateMenuItem(toggle))
        session.setRangeLoopSuppressed(false)
        XCTAssertTrue(session.isRangeLoopActive)
        _ = delegate.perform(NSSelectorFromString("toggleRangeLoop"))
        XCTAssertFalse(session.isRangeLoopActive)
        _ = delegate.perform(NSSelectorFromString("clearRangeLoop"))
        XCTAssertNil(session.playbackRange)
        XCTAssertFalse(delegate.validateMenuItem(item("clearRangeLoop")))
        XCTAssertFalse(delegate.validateMenuItem(toggle))

        // Edge seeking stops on the target frame and leaves the confirmed time there.
        _ = delegate.perform(NSSelectorFromString("goToEnd"))
        await waitFor { !session.isSeeking }
        XCTAssertFalse(session.isPlaying)
        XCTAssertGreaterThan(session.confirmedTime, session.duration - 0.2)
        XCTAssertEqual(session.position, session.confirmedTime)
        _ = delegate.perform(NSSelectorFromString("goToStart"))
        await waitFor { !session.isSeeking }
        XCTAssertEqual(session.confirmedTime, 0, accuracy: 0.01)
        XCTAssertFalse(session.isPlaying)
        XCTAssertEqual(session.player.currentItem?.currentTime().seconds ?? -1, 0, accuracy: 0.1, "The underlying player must reach the start")
        XCTAssertTrue(session.canStep)
        _ = delegate.perform(NSSelectorFromString("nextFiveFrames"))
        XCTAssertTrue(session.isSeeking || session.confirmedTime > 0.05, "Step must start or commit; notice: \(session.notice ?? "none"), item: \(session.player.currentItem?.currentTime().seconds ?? -1)")
        await waitFor { session.confirmedTime > 0.05 || session.notice != nil || !session.isReady }
        XCTAssertGreaterThan(session.confirmedTime, 0.05, "Five-frame command advances on the timeline; state: \(session.state), notice: \(session.notice ?? "none")")
        XCTAssertFalse(session.isPlaying)

        // Info panel command becomes available and the menu item reflects visibility.
        let info = item("toggleVideoInfo")
        XCTAssertTrue(delegate.validateMenuItem(info))
        XCTAssertEqual(info.title, PlayerText.string("Show Video Info…"))
        XCTAssertTrue(range.end > range.start)
    }
}
