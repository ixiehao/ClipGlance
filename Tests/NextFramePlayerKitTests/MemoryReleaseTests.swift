import AVFoundation
import XCTest
@testable import NextFramePlayerKit

@MainActor
final class MemoryReleaseTests: XCTestCase {
    private func fixture() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Provide the generated 12 second, 30 fps H.264 fixture.")
        }
        return URL(fileURLWithPath: path)
    }

    func testEmptyCacheHasNothingToRelease() {
        let sampler = FilmstripSampler()
        let revision = sampler.cacheRevision
        XCTAssertEqual(sampler.releaseSamples(outside: nil), 0)
        XCTAssertEqual(sampler.releaseSamples(outside: 0...10), 0)
        XCTAssertEqual(sampler.cachedBytes, 0)
        XCTAssertEqual(sampler.cacheRevision, revision)
    }

    func testIdleReleaseKeepsTheVisibleWindowOnly() async throws {
        let asset = AVURLAsset(url: try fixture())
        let sampler = FilmstripSampler(maximumConcurrentDecoders: 1)
        let media = UUID()
        let axis = TimeAxis(duration: try await asset.load(.duration).seconds)
        await sampler.load(asset: asset, mediaID: media, axis: axis, count: 24, priority: axis.span / 2)
        let full = sampler.cachedBytes
        let revision = sampler.cacheRevision
        XCTAssertGreaterThan(full, 0)
        let center = axis.span / 2
        let window = (center - axis.span / 10)...(center + axis.span / 10)

        let residentBefore = PlayerFootprint.residentBytes ?? 0
        let released = sampler.releaseSamples(outside: window)
        _ = PlayerMemory.releaseFreePages()
        let residentAfter = PlayerFootprint.residentBytes ?? 0
        print(String(format: "MEM cache %.1f MiB released %.1f MiB rss %.1f -> %.1f MiB",
                     Double(full) / 1_048_576, Double(released) / 1_048_576,
                     Double(residentBefore) / 1_048_576, Double(residentAfter) / 1_048_576))
        XCTAssertGreaterThan(released, 0)
        XCTAssertLessThan(released, full)
        XCTAssertEqual(sampler.cachedBytes, full - released)
        XCTAssertEqual(sampler.cachedBytes,
                       sampler.cache.values.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height })
        XCTAssertGreaterThan(sampler.cacheRevision, revision)
        for sample in sampler.cache.values { XCTAssertTrue(window.contains(sample.actualTime)) }

        // The cells around the playhead survive, so an idle player still shows
        // its strip without decoding anything again.
        let displayed = sampler.displayedSamples(mediaID: media, axis: axis, count: 24).compactMap { $0 }
        XCTAssertFalse(displayed.isEmpty)
        XCTAssertTrue(displayed.allSatisfy { window.contains($0.actualTime) })

        // A second pass has nothing left to drop.
        XCTAssertEqual(sampler.releaseSamples(outside: window), 0)
        XCTAssertEqual(sampler.cachedBytes, full - released)

        // A hidden strip keeps nothing at all.
        XCTAssertEqual(sampler.releaseSamples(outside: nil), full - released)
        XCTAssertEqual(sampler.cachedBytes, 0)
        XCTAssertTrue(sampler.cache.isEmpty)
        XCTAssertTrue(sampler.displayedSamples(mediaID: media, axis: axis, count: 24).compactMap { $0 }.isEmpty)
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
