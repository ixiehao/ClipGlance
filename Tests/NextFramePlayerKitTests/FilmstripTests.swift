import AVFoundation
import XCTest
@testable import NextFramePlayerKit

final class FilmstripTests: XCTestCase {
    @MainActor
    func testNativeThumbnailCacheReflowsAndClickUsesDisplayedFrame() async throws {
        let url = try primaryFixture()
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let axis = TimeAxis(duration: duration)
        let mediaID = UUID()
        let sampler = FilmstripSampler()
        await sampler.load(asset: asset, mediaID: mediaID, axis: axis, count: 6, priority: 4.5)
        XCTAssertEqual(sampler.cache.count, 6)
        let initialKeys = Set(sampler.cache.keys)
        let firstTarget = axis.sampleTimes(count: 6)[0]
        let first = try XCTUnwrap(sampler.sample(at: firstTarget, mediaID: mediaID, axis: axis, count: 6))
        XCTAssertEqual(sampler.clickTime(at: 2, width: 600, mediaID: mediaID, axis: axis, count: 6), first.actualTime)
        XCTAssertNotEqual(first.actualTime, axis.time(at: 2, width: 600), accuracy: 0.1)
        let visibleDuringResize = axis.sampleTimes(count: 16).compactMap {
            sampler.sample(at: $0, mediaID: mediaID, axis: axis, count: 16)
        }
        XCTAssertGreaterThanOrEqual(visibleDuringResize.count, 13, "Existing thumbnails should fill a resized strip while decoding")
        await sampler.load(asset: asset, mediaID: mediaID, axis: axis, count: 16, priority: 4.5)
        XCTAssertTrue(initialKeys.isSubset(of: sampler.cache.keys))
        XCTAssertEqual(axis.sampleTimes(count: 16).compactMap { sampler.sample(at: $0, mediaID: mediaID, axis: axis, count: 16) }.count, 16)

        let newID = UUID()
        let old = Task { await sampler.load(asset: asset, mediaID: mediaID, axis: axis, count: 12, priority: 4.5) }
        await Task.yield()
        old.cancel()
        sampler.reset(for: newID)
        await sampler.load(asset: asset, mediaID: newID, axis: axis, count: 6, priority: 1)
        await old.value
        XCTAssertEqual(sampler.cache.count, 6)
        XCTAssertTrue(sampler.cache.values.allSatisfy { $0.mediaID == newID })
        XCTAssertNil(sampler.sample(at: firstTarget, mediaID: mediaID, axis: axis, count: 6))
    }

    @MainActor
    func testNativeHoverPreviewDoesNotSeekPlayback() async throws {
        let session = PlaybackSession()
        defer { session.close() }
        session.open(try primaryFixture())
        await waitFor { session.isReady }
        session.seek(to: 1)
        await waitFor { !session.isSeeking }
        let originalCommit = session.lastCommit
        session.togglePlayback()
        let hover = HoverFrameSampler()
        defer { hover.clear() }
        hover.request(asset: session.asset, mediaID: session.mediaID, time: 9)
        await waitFor { hover.sample != nil && session.position > 1 }
        let sample = try XCTUnwrap(hover.sample)
        XCTAssertEqual(sample.actualTime, 9, accuracy: 0.04)
        XCTAssertTrue(session.isPlaying)
        XCTAssertEqual(session.lastCommit, originalCommit)
        XCTAssertGreaterThan(session.position, 1)
        XCTAssertLessThan(session.position, 8, "Hover must not move the playing item to the preview frame")
        hover.clear()
        XCTAssertNil(hover.sample)
    }

    private func primaryFixture() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_VIDEO to a silent video fixture.")
        }
        return URL(fileURLWithPath: path)
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for native playback or frame extraction")
    }
}
