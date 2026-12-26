import AVFoundation
import XCTest
@testable import NextFramePlayerKit

@MainActor
final class MemoryReleaseTests: XCTestCase {
    /// 120 s synthetic short-scene video. Its length keeps the whole, 10 s and
    /// 30 s filmstrip windows three distinct layouts.
    private func flashFixture() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_FLASH_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_FLASH_VIDEO to the synthetic 120 s fixture.")
        }
        return URL(fileURLWithPath: path)
    }

    private func clickTargets(count: Int, width: CGFloat, axis: TimeAxis, displayed: [FilmstripSample?]) -> [Double] {
        let step = (width + CGFloat(count - 1)) / CGFloat(count)
        return (0..<count).map { index in
            FilmstripSampler.clickTime(at: (CGFloat(index) + 0.5) * step, width: width, axis: axis, displayed: displayed)
        }
    }

    func testEmptyCacheHasNothingToRelease() {
        let sampler = FilmstripSampler()
        XCTAssertEqual(sampler.releaseSamples(outside: nil), 0)
        XCTAssertEqual(sampler.releaseSamples(outside: 0...10), 0)
        XCTAssertEqual(sampler.releaseIdleSamples(), 0)
        XCTAssertEqual(sampler.cachedBytes, 0)
        sampler.resume()
        XCTAssertEqual(sampler.reloadToken, 0, "Resuming a strip that was never suspended must not rebuild it")
        XCTAssertEqual(sampler.suspend(), 0)
        sampler.resume()
        XCTAssertEqual(sampler.reloadToken, 1)
    }

    /// The P1 regression: an idle strip must keep every cell it is showing for
    /// the whole, 10 s and 30 s ranges, while frames from an older wider layout
    /// are reclaimed and clicks still land on the frame each cell displays.
    func testIdleReleaseKeepsEveryVisibleCellInWholeTenAndThirtySecondRanges() async throws {
        let asset = AVURLAsset(url: try flashFixture())
        let duration = try await asset.load(.duration).seconds
        let media = UUID()
        let count = 16
        let width: CGFloat = 800
        let cases: [(FilmstripRange, Double)] = [
            (.whole, 0),
            (.tenSeconds, duration / 2),
            (.thirtySeconds, duration / 2)
        ]
        for (range, center) in cases {
            let sampler = FilmstripSampler(maximumConcurrentDecoders: 2)
            let whole = TimeAxis(duration: duration)
            // A wider, older layout first, so reclamation has something to drop.
            await sampler.load(asset: asset, mediaID: media, axis: whole, count: 24, priority: 0)
            let olderBytes = sampler.cachedBytes
            XCTAssertGreaterThan(olderBytes, 0)
            let axis = TimeAxis(duration: duration, window: range.duration, center: center)
            await sampler.load(asset: asset, mediaID: media, axis: axis, count: count, priority: center)
            let before = sampler.displayedSamples(mediaID: media, axis: axis, count: count)
            XCTAssertEqual(before.compactMap { $0 }.count, count, "\(range.rawValue): every cell must be filled before idling")
            let bytesBefore = sampler.cachedBytes
            XCTAssertGreaterThan(bytesBefore, olderBytes, "\(range.rawValue): the old layout and the new cells share the cache")
            let clicksBefore = clickTargets(count: count, width: width, axis: axis, displayed: before)

            let released = sampler.releaseIdleSamples()
            let after = sampler.displayedSamples(mediaID: media, axis: axis, count: count)
            let afterTimes = after.map { $0?.actualTime }
            let beforeTimes = before.map { $0?.actualTime }
            print("IDLE_KEEP range=\(range.rawValue) cells=\(after.compactMap { $0 }.count)/\(count) "
                  + "bytes=\(bytesBefore)->\(sampler.cachedBytes) released=\(released)")

            XCTAssertEqual(after.compactMap { $0 }.count, count,
                           "\(range.rawValue): idle reclamation must keep every visible cell")
            XCTAssertEqual(afterTimes, beforeTimes, "\(range.rawValue): visible frames must not move")
            XCTAssertEqual(after.map { $0?.requestedTime }, before.map { $0?.requestedTime })
            XCTAssertGreaterThan(released, 0, "\(range.rawValue): frames of the older layout must be reclaimed")
            XCTAssertEqual(sampler.cachedBytes, bytesBefore - released)
            XCTAssertEqual(sampler.cachedBytes,
                           sampler.cache.values.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height })
            XCTAssertEqual(sampler.cache.count, count, "\(range.rawValue): only the frames on screen stay cached")

            let clicksAfter = clickTargets(count: count, width: width, axis: axis, displayed: after)
            XCTAssertEqual(clicksAfter, clicksBefore, "\(range.rawValue): clicks must target the same frames")
            for index in 0..<count {
                XCTAssertEqual(clicksAfter[index], after[index]?.actualTime,
                               "\(range.rawValue): click on cell \(index) must seek to its real frame")
            }

            // A second pass has nothing left to drop and does not disturb the strip.
            XCTAssertEqual(sampler.releaseIdleSamples(), 0)
            XCTAssertEqual(sampler.displayedSamples(mediaID: media, axis: axis, count: count).map { $0?.actualTime }, beforeTimes)
        }
    }

    /// The low-level API keeps its explicit range semantics: a caller that
    /// passes a narrow window really loses the cells outside it. Only the
    /// visible-set policy used by idle reclamation keeps the strip intact.
    func testExplicitRangeReleaseHonoursItsWindow() async throws {
        let asset = AVURLAsset(url: try flashFixture())
        let duration = try await asset.load(.duration).seconds
        let axis = TimeAxis(duration: duration)
        let media = UUID()
        let sampler = FilmstripSampler(maximumConcurrentDecoders: 2)
        await sampler.load(asset: asset, mediaID: media, axis: axis, count: 16, priority: 0)
        XCTAssertEqual(sampler.displayedSamples(mediaID: media, axis: axis, count: 16).compactMap { $0 }.count, 16)

        let center = duration / 2
        let window = (center - duration / 10)...(center + duration / 10)
        let released = sampler.releaseSamples(outside: window)
        XCTAssertGreaterThan(released, 0, "A narrow window must trim the frames outside it")
        XCTAssertFalse(sampler.cache.isEmpty)
        for sample in sampler.cache.values { XCTAssertTrue(window.contains(sample.actualTime)) }
        let remaining = sampler.displayedSamples(mediaID: media, axis: axis, count: 16).compactMap { $0 }
        XCTAssertLessThan(remaining.count, 16, "The explicit range must not be ignored")

        let cachedBeforeClear = sampler.cachedBytes
        XCTAssertEqual(sampler.releaseSamples(outside: nil), cachedBeforeClear)
        XCTAssertEqual(sampler.cachedBytes, 0)
        XCTAssertTrue(sampler.cache.isEmpty)
        XCTAssertTrue(sampler.displayedSamples(mediaID: media, axis: axis, count: 16).compactMap { $0 }.isEmpty)
    }

    /// Hiding cancels a generation still in flight; its late results must not
    /// land in the cache, a request that starts while hidden must not decode,
    /// and showing the window again restarts the same request exactly once.
    func testSuspendCancelsGenerationAndResumeReloadsSameRequest() async throws {
        let asset = AVURLAsset(url: try flashFixture())
        let duration = try await asset.load(.duration).seconds
        let axis = TimeAxis(duration: duration, window: 10, center: duration / 2)
        let media = UUID()
        let count = 16
        let sampler = FilmstripSampler(maximumConcurrentDecoders: 2)
        await sampler.load(asset: asset, mediaID: media, axis: axis, count: count, priority: duration / 2)
        let original = sampler.displayedSamples(mediaID: media, axis: axis, count: count).map { $0?.actualTime }
        XCTAssertEqual(original.compactMap { $0 }.count, count)
        let token = sampler.reloadToken

        // Hide while another request for the same layout is still running.
        let inFlight = Task { @MainActor in
            await sampler.load(asset: asset, mediaID: media, axis: axis, count: count, priority: 0)
        }
        let released = sampler.suspend()
        await inFlight.value
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertGreaterThan(released, 0)
        XCTAssertEqual(sampler.cachedBytes, 0)
        XCTAssertTrue(sampler.cache.isEmpty, "A generation cancelled by hiding must not write back")
        XCTAssertTrue(sampler.displayedSamples(mediaID: media, axis: axis, count: count).compactMap { $0 }.isEmpty)
        XCTAssertEqual(sampler.reloadToken, token, "Hiding alone does not restart the strip")

        // A task that reaches `load` after the hide must not decode or store.
        await sampler.load(asset: asset, mediaID: media, axis: axis, count: count, priority: duration / 2)
        XCTAssertTrue(sampler.cache.isEmpty)
        XCTAssertEqual(sampler.cachedBytes, 0)

        sampler.resume()
        XCTAssertEqual(sampler.reloadToken, token + 1, "Showing the window again requests one rebuild")
        sampler.resume()
        XCTAssertEqual(sampler.reloadToken, token + 1, "Resuming while already visible is a no-op")

        await sampler.load(asset: asset, mediaID: media, axis: axis, count: count, priority: duration / 2)
        let restored = sampler.displayedSamples(mediaID: media, axis: axis, count: count)
        XCTAssertEqual(restored.compactMap { $0 }.count, count)
        XCTAssertEqual(restored.map { $0?.actualTime }, original, "The restored strip shows the same real frames")
    }

    /// Switching media drops every sample of the previous video and never
    /// offers a foreign frame to the new strip.
    func testMediaSwitchDropsOldSamplesAndNeverShowsForeignFrames() async throws {
        let asset = AVURLAsset(url: try flashFixture())
        let duration = try await asset.load(.duration).seconds
        let axis = TimeAxis(duration: duration)
        let count = 16
        let first = UUID()
        let second = UUID()
        let sampler = FilmstripSampler(maximumConcurrentDecoders: 2)
        await sampler.load(asset: asset, mediaID: first, axis: axis, count: count, priority: 0)
        let firstBytes = sampler.cachedBytes
        XCTAssertEqual(sampler.displayedSamples(mediaID: first, axis: axis, count: count).compactMap { $0 }.count, count)

        await sampler.load(asset: asset, mediaID: second, axis: axis, count: count, priority: 0)
        XCTAssertEqual(sampler.cachedBytes, firstBytes)
        XCTAssertTrue(sampler.cache.values.allSatisfy { $0.mediaID == second })
        let shown = sampler.displayedSamples(mediaID: second, axis: axis, count: count)
        XCTAssertEqual(shown.compactMap { $0 }.count, count)
        XCTAssertTrue(shown.compactMap { $0 }.allSatisfy { $0.mediaID == second })
        XCTAssertTrue(sampler.displayedSamples(mediaID: first, axis: axis, count: count).compactMap { $0 }.isEmpty)
        XCTAssertTrue(sampler.displayedSamples(mediaID: second, axis: axis, count: count)
            .compactMap { $0 }.allSatisfy { $0.image.width <= 224 && $0.image.height <= 144 })
    }

    /// Idle means no playback, no seek or scrub, no time or volume popover and
    /// no menu tracking. Each of those changes the key, so the countdown
    /// restarts; a new media, range or visible anchor also gets a fresh window.
    func testIdlePolicyTreatsPopoversMenusAndScrubsAsActivity() {
        let media = UUID()
        func snapshot(mediaID: UUID? = nil, playing: Bool = false, seeking: Bool = false, scrubbing: Bool = false,
                      timeEntry: Bool = false, volume: Bool = false, menu: Bool = false,
                      filmstrip: Bool = true, range: FilmstripRange = .whole, anchor: Double = 0) -> PlayerIdleSnapshot {
            PlayerIdleSnapshot(mediaID: mediaID ?? media, isPlaying: playing, isSeeking: seeking,
                               isScrubbing: scrubbing, showsTimeEntry: timeEntry, showsVolume: volume,
                               tracksMenu: menu, showsFilmstrip: filmstrip, range: range, anchor: anchor)
        }
        let idle = snapshot()
        XCTAssertTrue(idle.isIdle)
        let active: [(String, PlayerIdleSnapshot)] = [
            ("playing", snapshot(playing: true)),
            ("seeking", snapshot(seeking: true)),
            ("scrubbing", snapshot(scrubbing: true)),
            ("time entry", snapshot(timeEntry: true)),
            ("volume popover", snapshot(volume: true)),
            ("menu tracking", snapshot(menu: true))
        ]
        for (name, state) in active {
            XCTAssertFalse(state.isIdle, "\(name) must block idle reclamation")
            XCTAssertNotEqual(state.key, idle.key, "\(name) must restart the idle countdown")
        }
        XCTAssertNotEqual(snapshot(mediaID: UUID()).key, idle.key, "A new video gets its own idle interval")
        XCTAssertNotEqual(snapshot(range: .tenSeconds).key, idle.key, "A new range gets its own idle interval")
        XCTAssertNotEqual(snapshot(anchor: 12).key, idle.key, "A panned window gets its own idle interval")
        XCTAssertNotEqual(snapshot(filmstrip: false).key, idle.key, "Showing the strip again restarts the countdown")
        XCTAssertNotEqual(snapshot(anchor: 1).key, snapshot(anchor: 2).key, "The anchored window is part of the key")
        XCTAssertEqual(snapshot(playing: true, anchor: 1).key, snapshot(playing: true, anchor: 9).key,
                       "Playback ticks must not churn the idle key")
        XCTAssertEqual(PlayerView.idleReleaseDelay, 20)
    }

    func testFootprintAndPressureReliefAreObservable() throws {
        let before = try XCTUnwrap(PlayerFootprint.residentBytes, "resident size must be readable")
        XCTAssertGreaterThan(before, 0)
        let released = PlayerMemory.releaseFreePages()
        XCTAssertGreaterThanOrEqual(released, 0)
        let after = try XCTUnwrap(PlayerFootprint.residentBytes)
        XCTAssertLessThanOrEqual(after, before + 16 * 1024 * 1024)
    }
}
