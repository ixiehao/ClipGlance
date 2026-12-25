import AVFoundation
import Combine
import XCTest
@testable import NextFramePlayerApp
@testable import NextFramePlayerKit

/// Regression tests for the native external transport path shared with system
/// Picture in Picture. The independent r2 review reproduced two failures here:
/// a run started by `player.play()` never published its natural completion, and
/// a later native seek left the earlier completion token valid.
final class Build14R2ExternalTransportTests: XCTestCase {
    private func fixturesRoot() throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        var candidates = [packageRoot.appendingPathComponent(".build/build14-fixtures")]
        for key in ["NFP14_EXTRA_FIXTURES", "NEXTFRAMEPLAYER_TEST_EXTRA_FIXTURES"] {
            if let value = environment[key], !value.isEmpty { candidates.append(URL(fileURLWithPath: value)) }
        }
        for root in candidates
        where FileManager.default.fileExists(atPath: root.appendingPathComponent("playlist/01-red.mp4").path) {
            return root
        }
        throw XCTSkip("Run bash Scripts/make-build14-fixtures.sh to generate the playlist fixtures.")
    }

    private func fixture(_ leaf: String) throws -> URL {
        try fixturesRoot().appendingPathComponent(leaf).standardizedFileURL
    }

    @MainActor
    private func waitFor(_ label: String, seconds: Double = 10, _ predicate: () -> Bool) async {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timeout: \(label)")
    }

    @MainActor
    private func makeModel(_ tag: String) throws -> (PlayerModel, String) {
        let domain = "NextFramePlayer.Build14R2External.\(tag).\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        return (PlayerModel(defaults: defaults), domain)
    }

    @MainActor
    private func cleanup(_ model: PlayerModel, _ domain: String) {
        model.close()
        UserDefaults().removePersistentDomain(forName: domain)
    }

    // MARK: - Independent r2 probe 1: externally started run ends naturally

    @MainActor
    func testExternallyStartedPlaybackPublishesNaturalCompletionAndAdvances() async throws {
        let a = try fixture("playlist/01-red.mp4")
        let b = try fixture("playlist/02-green.mp4")
        let (model, domain) = try makeModel("StartEOF")
        defer { cleanup(model, domain) }
        let session = model.session
        model.playbackMode = .playThrough
        model.open([a, b])
        await waitFor("A ready and paused") { session.url == a && session.isReady && !session.isPlaying }
        guard session.isReady else { return }
        session.seek(to: 2.4, resumePlayback: false)
        await waitFor("A confirmed 2.4s paused") { !session.isSeeking && abs(session.confirmedTime - 2.4) < 0.04 }

        var nativeEnds = 0
        let item = try XCTUnwrap(session.player.currentItem)
        let native = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { _ in
            nativeEnds += 1
        }
        defer { NotificationCenter.default.removeObserver(native) }
        var completions = 0
        let completion = session.$completion.compactMap { $0 }.sink { _ in completions += 1 }
        defer { completion.cancel() }

        session.setExternalTransportActive(true)
        session.player.play()
        await waitFor("external native starts and synchronizes") { session.player.rate > 0 && session.isPlaying }
        await waitFor("native real EOF notification", seconds: 6) { nativeEnds == 1 }
        await waitFor("play-through advances to the next item", seconds: 4) {
            session.url == b && session.isPlaying && completions == 1
        }
        print("BUILD14_R2_EXTERNAL_START_EOF|nativeEnds=\(nativeEnds)|publishedCompletions=\(completions)|url=\(session.url?.lastPathComponent ?? "nil")|position=\(session.confirmedTime)|nativeRate=\(session.player.rate)|playing=\(session.isPlaying)")
        XCTAssertEqual(completions, 1, "A naturally ending run started by external controls must publish exactly one completion.")
        XCTAssertEqual(session.url, b, "Play-through should advance on the real natural EOF after native external play.")
        XCTAssertTrue(session.isPlaying, "The next media begins playing.")
        XCTAssertEqual(nativeEnds, 1)
    }

    // MARK: - Independent r2 probe 2: newer native seek retires old completion

    @MainActor
    func testExternalSeekAfterNaturalEndRetiresCompletionToken() async throws {
        let a = try fixture("playlist/01-red.mp4")
        let session = PlaybackSession()
        defer { session.close() }
        session.open(a)
        await waitFor("A ready") { session.isReady }
        session.seek(to: 2.4, resumePlayback: false)
        await waitFor("near tail") { !session.isSeeking }
        session.togglePlayback()
        session.setExternalTransportActive(true)
        await waitFor("real EOF completion", seconds: 6) { session.completion != nil }
        guard let event = session.completion else { return }
        XCTAssertTrue(session.isValidCompletion(event))

        session.player.pause()
        let result = await session.player.seek(to: CMTime(seconds: 1.0, preferredTimescale: 600),
                                                toleranceBefore: .zero, toleranceAfter: .zero)
        XCTAssertTrue(result)
        await waitFor("actual external seek to 1.0") { abs(session.confirmedTime - 1) < 0.04 && !session.isPlaying }
        print("BUILD14_R2_EXTERNAL_SEEK_AFTER_EOF|oldGeneration=\(event.transportGeneration)|validOldCompletion=\(session.isValidCompletion(event))|publishedCompletion=\(session.completion != nil)|confirmed=\(session.confirmedTime)|playing=\(session.isPlaying)")
        XCTAssertFalse(session.isValidCompletion(event), "A newer real native external seek must retire the earlier natural completion token.")
        XCTAssertNil(session.completion)
    }

    // MARK: - Lifecycle: pause/resume, handoff, loops, seek while playing

    @MainActor
    func testExternalPauseAndResumePublishesSingleCompletion() async throws {
        let a = try fixture("playlist/01-red.mp4")
        let session = PlaybackSession()
        defer { session.close() }
        session.open(a)
        await waitFor("A ready") { session.isReady }
        var completions = 0
        let completion = session.$completion.compactMap { $0 }.sink { _ in completions += 1 }
        defer { completion.cancel() }

        session.setExternalTransportActive(true)
        session.player.play()
        await waitFor("external playing") { session.isPlaying && session.confirmedTime > 0.15 }
        session.player.pause()
        await waitFor("external paused mid-run") { !session.isPlaying }
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(completions, 0, "An explicit external pause mid-run must not publish a completion.")

        session.player.play()
        await waitFor("external resumes") { session.isPlaying }
        await waitFor("natural end after resume", seconds: 6) { session.completion != nil && !session.isPlaying }
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(completions, 1, "Pause then resume is one new run and publishes one completion at its natural end.")
        if let event = session.completion {
            XCTAssertTrue(session.isValidCompletion(event))
        } else {
            XCTFail("Expected a natural completion event after the resumed run.")
        }
    }

    @MainActor
    func testExternalTransportHandoffKeepsArmedCompletion() async throws {
        let a = try fixture("playlist/01-red.mp4")
        let session = PlaybackSession()
        defer { session.close() }
        session.open(a)
        await waitFor("A ready") { session.isReady }
        session.seek(to: 2.4, resumePlayback: false)
        await waitFor("near tail") { !session.isSeeking && abs(session.confirmedTime - 2.4) < 0.04 }
        var completions = 0
        let completion = session.$completion.compactMap { $0 }.sink { _ in completions += 1 }
        defer { completion.cancel() }

        session.togglePlayback()
        session.setExternalTransportActive(true)
        await waitFor("external transport attached while playing") { session.isPlaying }
        session.setExternalTransportActive(false)
        await waitFor("natural end after handoff", seconds: 6) { session.completion != nil }
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(completions, 1, "Entering and leaving the external transport during a run must not drop or duplicate its completion.")
    }

    @MainActor
    func testExternalSeekDuringPlaybackPublishesOneCompletionForNewPosition() async throws {
        let a = try fixture("playlist/01-red.mp4")
        let session = PlaybackSession()
        defer { session.close() }
        session.open(a)
        await waitFor("A ready") { session.isReady }
        var completions = 0
        let completion = session.$completion.compactMap { $0 }.sink { _ in completions += 1 }
        defer { completion.cancel() }

        session.setExternalTransportActive(true)
        session.player.play()
        await waitFor("external playing") { session.isPlaying && session.confirmedTime > 0.1 }
        let result = await session.player.seek(to: CMTime(seconds: 2.4, preferredTimescale: 600),
                                                toleranceBefore: .zero, toleranceAfter: .zero)
        XCTAssertTrue(result)
        await waitFor("external seek lands at 2.4") { abs(session.confirmedTime - 2.4) < 0.04 }
        await waitFor("natural end after external seek", seconds: 6) { session.completion != nil }
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(completions, 1, "A native seek during external playback opens one new run that publishes one completion.")
        if let event = session.completion {
            XCTAssertTrue(session.isValidCompletion(event))
        } else {
            XCTFail("Expected a natural completion event for the run after the external seek.")
        }
    }

    @MainActor
    func testExternallyStartedRepeatOneReplaysFromStart() async throws {
        let a = try fixture("playlist/01-red.mp4")
        let b = try fixture("playlist/02-green.mp4")
        let (model, domain) = try makeModel("StartRepeatOne")
        defer { cleanup(model, domain) }
        let session = model.session
        model.playbackMode = .repeatOne
        model.open([a, b])
        await waitFor("A ready and paused") { session.url == a && session.isReady && !session.isPlaying }
        guard session.isReady else { return }
        session.seek(to: 2.4, resumePlayback: false)
        await waitFor("confirmed 2.4s paused") { !session.isSeeking && abs(session.confirmedTime - 2.4) < 0.04 }
        var completions = 0
        let completion = session.$completion.compactMap { $0 }.sink { _ in completions += 1 }
        defer { completion.cancel() }

        session.setExternalTransportActive(true)
        session.player.play()
        await waitFor("external native starts") { session.player.rate > 0 && session.isPlaying }
        await waitFor("repeat-one replays the same item", seconds: 6) {
            completions == 1 && session.isPlaying && session.url == a && session.confirmedTime < 2.0
        }
        print("BUILD14_R2_EXTERNAL_REPEAT_ONE|completions=\(completions)|url=\(session.url?.lastPathComponent ?? "nil")|confirmed=\(session.confirmedTime)|playing=\(session.isPlaying)")
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(session.url, a, "Repeat-one keeps the same media on a natural completion started externally.")
        XCTAssertTrue(session.isPlaying, "Repeat-one restarts playback from the beginning.")
        XCTAssertLessThan(session.confirmedTime, 2.0, "Repeat-one must seek back near the start of the item.")
        session.player.pause()
    }

    @MainActor
    func testExternallyStartedRepeatAllWrapsToFirstItem() async throws {
        let a = try fixture("playlist/01-red.mp4")
        let b = try fixture("playlist/02-green.mp4")
        let (model, domain) = try makeModel("StartRepeatAll")
        defer { cleanup(model, domain) }
        let session = model.session
        model.playbackMode = .repeatAll
        model.open([a, b])
        await waitFor("A ready") { session.url == a && session.isReady }
        model.selectVideo(b)
        await waitFor("B ready and paused") { session.url == b && session.isReady && !session.isPlaying }
        guard session.isReady else { return }
        session.seek(to: 3.4, resumePlayback: false)
        await waitFor("confirmed 3.4s paused") { !session.isSeeking && abs(session.confirmedTime - 3.4) < 0.04 }
        var completions = 0
        let completion = session.$completion.compactMap { $0 }.sink { _ in completions += 1 }
        defer { completion.cancel() }

        session.setExternalTransportActive(true)
        session.player.play()
        await waitFor("external native starts") { session.player.rate > 0 && session.isPlaying }
        await waitFor("repeat-all wraps to the first item", seconds: 7) {
            completions == 1 && session.url == a && session.isPlaying
        }
        print("BUILD14_R2_EXTERNAL_REPEAT_ALL|completions=\(completions)|url=\(session.url?.lastPathComponent ?? "nil")|playing=\(session.isPlaying)")
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(session.url, a, "Repeat-all wraps from the last item back to the first.")
        XCTAssertTrue(session.isPlaying)
    }
}
