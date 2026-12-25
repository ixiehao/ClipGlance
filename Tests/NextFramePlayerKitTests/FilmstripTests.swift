import AVFoundation
import XCTest
@testable import NextFramePlayerKit

final class FilmstripTests: XCTestCase {
    func testTimelineRangeRoundTripsAndClampsAtMediaEdges() {
        let axis = TimeAxis(duration: 120, window: 10, center: 42)
        XCTAssertEqual(axis.start, 37)
        XCTAssertEqual(axis.end, 47)
        let marker = 42.7
        let markerX = axis.fraction(for: marker) * 1000
        XCTAssertEqual(axis.time(at: markerX, width: 1000), marker, accuracy: 0.00001)
        XCTAssertEqual(axis.time(at: -2, width: 1000), 37)
        XCTAssertEqual(axis.time(at: 1100, width: 1000), 47)
        XCTAssertFalse(axis.contains(36))
        XCTAssertFalse(axis.contains(48))
        XCTAssertEqual(axis.sampleTimes(count: 16).count, 16)
        XCTAssertEqual(TimeAxis(duration: 120, window: 10, center: 1), TimeAxis(duration: 120, window: 10, center: 5))
        XCTAssertEqual(TimeAxis(duration: 120, window: 10, center: 119).end, 120)
        XCTAssertEqual(TimeAxis(duration: 4, window: 10, center: 3), TimeAxis(duration: 4))
    }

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
        let displayed = sampler.displayedSamples(mediaID: mediaID, axis: axis, count: 6)
        XCTAssertEqual(FilmstripSampler.clickTime(at: 2, width: 600, axis: axis, displayed: displayed), first.actualTime)
        XCTAssertNotEqual(first.actualTime, axis.time(at: 2, width: 600), accuracy: 0.1)
        let visibleDuringResize = axis.sampleTimes(count: 16).compactMap {
            sampler.sample(at: $0, mediaID: mediaID, axis: axis, count: 16)
        }
        XCTAssertGreaterThanOrEqual(visibleDuringResize.count, 13, "Existing thumbnails should fill a resized strip while decoding")
        await sampler.load(asset: asset, mediaID: mediaID, axis: axis, count: 16, priority: 4.5)
        XCTAssertTrue(initialKeys.isSubset(of: sampler.cache.keys))
        XCTAssertEqual(FilmstripSampler.clickTime(at: 2, width: 600, axis: axis, displayed: displayed), first.actualTime)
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
    func testNativeSupersededFilmstripRangeStopsOldDecoders() async throws {
        let asset = AVURLAsset(url: try primaryFixture())
        let duration = try await asset.load(.duration).seconds
        let mediaID = UUID()
        let sampler = FilmstripSampler()
        let firstAxis = TimeAxis(duration: duration, window: duration / 2, center: 0)
        let nextAxis = TimeAxis(duration: duration, window: duration / 2, center: duration)
        let old = Task { await sampler.load(asset: asset, mediaID: mediaID, axis: firstAxis, count: 16, priority: 0) }
        await waitFor { !sampler.cache.isEmpty }
        let previousKeys = Set(sampler.cache.keys)
        let nextKeys = Set(nextAxis.sampleTimes(count: 16).map { SampleKey(mediaID: mediaID, time: $0) })
        await sampler.load(asset: asset, mediaID: mediaID, axis: nextAxis, count: 16, priority: duration)
        await old.value
        XCTAssertEqual(Set(sampler.cache.keys), previousKeys.union(nextKeys),
                       "An obsolete decoder must not publish additional frames after the range changes")
        XCTAssertEqual(sampler.displayedSamples(mediaID: mediaID, axis: nextAxis, count: 16).compactMap { $0 }.count, 16)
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
        let filmstrip = FilmstripSampler()
        let axis = TimeAxis(duration: session.duration)
        let job = Task { await filmstrip.load(asset: session.asset, mediaID: session.mediaID, axis: axis, count: 16, priority: 1) }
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
        await job.value
        XCTAssertEqual(filmstrip.cache.count, 16)
        XCTAssertTrue(session.isPlaying)
        XCTAssertEqual(session.lastCommit, originalCommit)
        hover.clear()
        XCTAssertNil(hover.sample)
    }

    @MainActor
    func testNativeShortSceneCanBeFoundAndClickedInLocalRange() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_FLASH_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_FLASH_VIDEO to the synthetic 120s short-scene fixture.")
        }
        let session = PlaybackSession()
        defer { session.close() }
        session.open(URL(fileURLWithPath: path))
        await waitFor { session.isReady }
        let asset = try XCTUnwrap(session.asset)
        let sampler = FilmstripSampler()
        let axis = TimeAxis(duration: session.duration, window: 10, center: 42)
        let times = axis.sampleTimes(count: 16)
        await sampler.load(asset: asset, mediaID: session.mediaID, axis: axis, count: 16, priority: 42)
        let samples = times.compactMap { sampler.sample(at: $0, mediaID: session.mediaID, axis: axis, count: 16) }
        XCTAssertEqual(samples.count, 16)
        let index = try XCTUnwrap(samples.firstIndex(where: { isYellow($0.image) }))
        let sample = samples[index]
        XCTAssertTrue((42.2...43.2).contains(sample.actualTime))
        let x = (CGFloat(index) + 0.5) * 1000 / 16
        let target = FilmstripSampler.clickTime(at: x, width: 1000, axis: axis,
                                               displayed: sampler.displayedSamples(mediaID: session.mediaID, axis: axis, count: 16))
        XCTAssertEqual(target, sample.actualTime)
        session.scrub(to: target, surface: .filmstripDrag)
        session.finishScrub(.filmstripDrag)
        await waitFor { !session.isSeeking }
        XCTAssertEqual(session.lastCommit?.requestedTime, sample.actualTime)
        XCTAssertEqual(session.confirmedTime, sample.actualTime, accuracy: 1.0 / 30)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let confirmed = try await generator.image(at: CMTime(seconds: session.confirmedTime, preferredTimescale: 60_000))
        XCTAssertTrue(isYellow(confirmed.image))
        print("Local filmstrip yellow frames: \(samples.filter { isYellow($0.image) }.count)/16; clicked \(target)s, confirmed \(session.confirmedTime)s")
    }

    @MainActor
    func testNativeVFRThumbnailsUseActualPresentationTimestamps() async throws {
        let url = try primaryFixture().deletingLastPathComponent().appendingPathComponent("h264-vfr-640x360-8s.mp4")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("Generate the VFR fixture alongside the primary fixture.") }
        let asset = AVURLAsset(url: url)
        let videoTrack = try await asset.loadTracks(withMediaType: .video).first
        let track = try XCTUnwrap(videoTrack)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        XCTAssertTrue(reader.canAdd(output))
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var timestamps = [Double]()
        while let buffer = output.copyNextSampleBuffer() {
            timestamps.append(CMSampleBufferGetPresentationTimeStamp(buffer).seconds)
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertFalse(timestamps.isEmpty)
        let duration = try await asset.load(.duration).seconds
        let media = UUID()
        let axis = TimeAxis(duration: duration)
        let sampler = FilmstripSampler()
        await sampler.load(asset: asset, mediaID: media, axis: axis, count: 16, priority: 4)
        XCTAssertEqual(sampler.cache.count, 16)
        for sample in sampler.cache.values {
            let nearest = try XCTUnwrap(timestamps.map { abs($0 - sample.actualTime) }.min())
            XCTAssertLessThan(nearest, 0.001, "Thumbnail timestamp must correspond to an actual VFR frame")
        }
    }

    @MainActor
    func testNativeLocalFilmstripCacheHitOnLongGOPAnd4K() async throws {
        let directory = try primaryFixture().deletingLastPathComponent()
        let fixtures = ["h264-longgop-1280x720-30fps-20s.mp4", "h264-uhd-3840x2160-30fps-4s.mp4"]
        for name in fixtures {
            let url = directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("Generate the long GOP and 4K fixtures.") }
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            let axis = TimeAxis(duration: duration, window: 10, center: duration / 2)
            let mediaID = UUID()
            let sampler = FilmstripSampler()
            let start = Date()
            let job = Task { await sampler.load(asset: asset, mediaID: mediaID, axis: axis, count: 16, priority: duration / 2) }
            await waitFor { !sampler.cache.isEmpty }
            let first = Date().timeIntervalSince(start)
            await job.value
            let total = Date().timeIntervalSince(start)
            XCTAssertEqual(sampler.cache.count, 16)
            let cached = sampler.cache.mapValues(\.image)
            let warmStart = Date()
            await sampler.load(asset: asset, mediaID: mediaID, axis: axis, count: 16, priority: duration / 2)
            let warm = Date().timeIntervalSince(warmStart)
            XCTAssertEqual(Set(sampler.cache.keys), Set(cached.keys))
            XCTAssertTrue(sampler.cache.allSatisfy { cached[$0.key] === $0.value.image })
            print(String(format: "Local filmstrip %@ first %.1fms, 16 frames %.1fms, cache hit %.1fms", name, first * 1000, total * 1000, warm * 1000))
        }
    }

    private func isYellow(_ image: CGImage) -> Bool {
        var rgba = [UInt8](repeating: 0, count: 4)
        return rgba.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let color = buffer.bindMemory(to: UInt8.self)
            return color[0] > 180 && color[1] > 140 && color[2] < 100
        }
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
