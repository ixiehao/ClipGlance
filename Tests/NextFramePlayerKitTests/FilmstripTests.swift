import AVFoundation
import SwiftUI
import XCTest
@testable import NextFramePlayerKit

final class FilmstripTests: XCTestCase {
    func testSampleKeySurvivesTimeConversionWithoutLosingATick() {
        let mediaID = UUID()
        for time in [2.076923076923077, 8.538461538461538, 1.0 / 30, 100.12345] {
            let key = SampleKey(mediaID: mediaID, time: time)
            XCTAssertEqual(SampleKey(mediaID: mediaID, time: key.cmTime.seconds), key)
        }
    }

    func testFrameQualityPrefersDetailOverBlankAndClippedFrames() throws {
        let black = try image(width: 96, height: 96) { context in
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
        }
        let white = try image(width: 96, height: 96) { context in
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
        }
        let flat = try image(width: 96, height: 96) { context in
            context.setFillColor(gray: 0.5, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
        }
        let detailed = try image(width: 96, height: 96) { context in
            for y in stride(from: 0, to: 96, by: 8) {
                for x in stride(from: 0, to: 96, by: 8) {
                    context.setFillColor(gray: (x / 8 + y / 8).isMultiple(of: 2) ? 0.2 : 0.8, alpha: 1)
                    context.fill(CGRect(x: x, y: y, width: 8, height: 8))
                }
            }
        }
        let score = FilmstripFrameQuality.score(detailed)
        XCTAssertGreaterThan(score, FilmstripFrameQuality.refinementThreshold)
        for candidate in [black, white, flat] {
            XCTAssertLessThan(FilmstripFrameQuality.score(candidate), FilmstripFrameQuality.refinementThreshold)
            XCTAssertGreaterThan(score, FilmstripFrameQuality.score(candidate) + 0.04)
        }
    }

    func testFittedFilmstripGeometryUsesWholeTilesAndTheLargestHeight() {
        let axis = TimeAxis(duration: 120, window: 30, center: 60)
        for size in [CGSize(width: 16, height: 9), CGSize(width: 9, height: 16),
                     CGSize(width: 4, height: 1), CGSize(width: 1, height: 4)] {
            let aspect = size.width / size.height
            for viewport in [320.0, 750.0, 800.0, 62 * aspect * 6] {
                let strip = FilmstripGeometry(width: viewport, displaySize: size)
                XCTAssertLessThanOrEqual(strip.height, 62)
                XCTAssertEqual(strip.tileCount, Int(ceil(viewport / (62 * aspect) - 0.000_000_001)))
                XCTAssertEqual(strip.tileWidth * CGFloat(strip.tileCount), viewport, accuracy: 0.000_001)
                XCTAssertEqual(strip.height * aspect, strip.tileWidth, accuracy: 0.000_001)
                if strip.tileCount > 1 {
                    XCTAssertGreaterThan(viewport / CGFloat(strip.tileCount - 1) / aspect, 62)
                }
                let times = axis.sampleTimes(count: strip.sampleCount)
                XCTAssertEqual(times.count, strip.tileCount)
                for (index, time) in times.enumerated() {
                    let rect = strip.rect(for: index)
                    XCTAssertEqual(time, axis.time(at: rect.midX, width: strip.width), accuracy: 0.000_001)
                    XCTAssertEqual(rect.width, strip.tileWidth, accuracy: 0.000_001)
                }
                XCTAssertEqual(strip.rect(for: strip.tileCount - 1).maxX, viewport, accuracy: 0.000_001)
            }
        }
        let landscape = FilmstripGeometry(width: 800, displaySize: CGSize(width: 16, height: 9))
        XCTAssertEqual(landscape.tileCount, 8)
        XCTAssertEqual(landscape.height, 56.25)
        let narrow = FilmstripGeometry(width: 1200, displaySize: CGSize(width: 1, height: 100))
        XCTAssertEqual(narrow.tileWidth / narrow.height, 0.01, accuracy: 0.000_001)
        XCTAssertGreaterThan(narrow.tileCount, 96)
        XCTAssertEqual(narrow.sampleCount, 96)
        XCTAssertEqual(narrow.sampleIndex(for: 0), 0)
        XCTAssertEqual(narrow.sampleIndex(for: narrow.tileCount - 1), 95)
    }

    @MainActor
    func testFilmstripHeightLayoutFitsActualOfferedWidth() throws {
        let size = CGSize(width: 16, height: 9)
        let strip = FilmstripGeometry(width: 800, displaySize: size)
        let renderer = ImageRenderer(content: FilmstripHeightLayout(displaySize: size, displayScale: 2) {
            Rectangle().fill(.red)
        }.frame(width: 800))
        let rendered = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(rendered.width, 800)
        XCTAssertEqual(Double(rendered.height), strip.height, accuracy: 1)
    }

    @MainActor
    func testNaturalFilmstripPreservesImageBordersAtEveryRotation() throws {
        for (width, height) in [(160, 90), (90, 160), (240, 40), (40, 240), (100, 100)] {
            let source = try image(width: width, height: height) { context in
                context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
                context.fill(CGRect(x: CGFloat(width) * 0.2, y: CGFloat(height) * 0.2,
                                    width: CGFloat(width) * 0.6, height: CGFloat(height) * 0.6))
            }
            for rotation in 0..<4 {
                let odd = !rotation.isMultiple(of: 2)
                let size = CGSize(width: odd ? height : width, height: odd ? width : height)
                let stripWidth = Int(ceil(62 * size.width / size.height * 2.5))
                let strip = FilmstripGeometry(width: CGFloat(stripWidth), displaySize: size)
                let tileWidth = strip.tileWidth
                let renderer = ImageRenderer(content: FilmstripImages(geometry: strip,
                    images: Array(repeating: source, count: strip.sampleCount), rotation: rotation, ready: true))
                let rendered = try XCTUnwrap(renderer.cgImage)
                let stripHeight = rendered.height
                XCTAssertEqual(rendered.width, stripWidth)
                XCTAssertEqual(Double(stripHeight), Double(strip.height), accuracy: 1)
                var rgba = [UInt8](repeating: 0, count: stripWidth * stripHeight * 4)
                rgba.withUnsafeMutableBytes { buffer in
                    let context = CGContext(data: buffer.baseAddress, width: stripWidth, height: stripHeight,
                        bitsPerComponent: 8, bytesPerRow: stripWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    context.draw(rendered, in: CGRect(x: 0, y: 0, width: stripWidth, height: stripHeight))
                }
                let label = "\(width)x\(height), rotation \(rotation)"
                for index in 0..<strip.tileCount {
                    let left = CGFloat(index) * tileWidth
                    let middle = stripHeight / 2
                    let redPoints = [(Int(left + tileWidth * 0.1), middle), (Int(left + tileWidth * 0.9), middle),
                                     (Int(left + tileWidth * 0.5), 3), (Int(left + tileWidth * 0.5), stripHeight - 4)]
                    for (x, y) in redPoints {
                        let offset = (y * stripWidth + x) * 4
                        XCTAssertGreaterThan(rgba[offset], 180, label)
                        XCTAssertGreaterThan(rgba[offset + 3], 240, label)
                    }
                    let center = (middle * stripWidth + Int(left + tileWidth * 0.5)) * 4
                    XCTAssertGreaterThan(rgba[center + 1], 200, label)
                }
                // Red borders along the top of every tile also cover the seams
                // and the final pixel, proving the strip has no unused sliver.
                for x in 0..<stripWidth {
                    let offset = (3 * stripWidth + x) * 4
                    XCTAssertGreaterThan(rgba[offset], 180, label)
                }
            }
        }
    }

    private func image(width: Int, height: Int, drawing: (CGContext) -> Void) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        drawing(context)
        return try XCTUnwrap(context.makeImage())
    }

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

    func testFilmstripPointerTimeIsContinuousInEveryRange() {
        for range in FilmstripRange.allCases {
            let axis = TimeAxis(duration: 120, window: range.duration, center: 60)
            for width: CGFloat in [300, 800] {
                let first = axis.time(at: width * 0.02, width: width)
                let second = axis.time(at: width * 0.05, width: width)
                // Both coordinates fall inside the first thumbnail, even with
                // 16 cells. The white guide still represents two distinct times.
                XCTAssertEqual(first, axis.start + axis.span * 0.02, accuracy: 0.000_001)
                XCTAssertEqual(second - first, axis.span * 0.03, accuracy: 0.000_001)
                XCTAssertEqual(axis.time(at: 0, width: width), axis.start)
                XCTAssertEqual(axis.time(at: width, width: width), axis.end)
            }
        }
    }

    @MainActor
    func testNativeFittedFilmstripSamplesFollowEveryWholeTile() async throws {
        let asset = AVURLAsset(url: try primaryFixture())
        let axis = TimeAxis(duration: try await asset.load(.duration).seconds)
        let strip = FilmstripGeometry(width: 750, displaySize: CGSize(width: 9, height: 16))
        let mediaID = UUID()
        let sampler = FilmstripSampler()
        await sampler.load(asset: asset, mediaID: mediaID, axis: axis, count: strip.sampleCount, priority: 6)
        let displayed = sampler.displayedSamples(mediaID: mediaID, axis: axis, count: strip.sampleCount)
        XCTAssertEqual(displayed.compactMap { $0 }.count, strip.tileCount)
        for (index, candidate) in displayed.enumerated() {
            let sample = try XCTUnwrap(candidate)
            let center = axis.time(at: strip.rect(for: index).midX, width: strip.width)
            XCTAssertEqual(sample.requestedTime, center, accuracy: 1.0 / 60_000)
            XCTAssertEqual(sample.coverage, axis.span / Double(strip.sampleCount) / 2, accuracy: 0.000_001)
        }
        _ = sampler.releaseIdleSamples()
        XCTAssertEqual(sampler.displayedSamples(mediaID: mediaID, axis: axis, count: strip.sampleCount).map { $0?.actualTime },
                       displayed.map { $0?.actualTime })
    }

    @MainActor
    func testNativeFilmstripRefinesBlackCentersWithinTheirOwnCells() async throws {
        let url = try primaryFixture().deletingLastPathComponent().appendingPathComponent("h264-filmstrip-quality-320x180-6s.mp4")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("Generate the quality fixture alongside the primary fixture.") }
        let asset = AVURLAsset(url: url)
        let axis = TimeAxis(duration: try await asset.load(.duration).seconds)
        let count = 6
        let mediaID = UUID()
        let sampler = FilmstripSampler()
        let centers = axis.sampleTimes(count: count)
        await sampler.load(asset: asset, mediaID: mediaID, axis: axis, count: count, priority: 3)
        let samples = sampler.displayedSamples(mediaID: mediaID, axis: axis, count: count)
        XCTAssertEqual(samples.compactMap { $0 }.count, count)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 224, height: 144)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for (center, candidate) in zip(centers, samples) {
            let sample = try XCTUnwrap(candidate)
            let original = try await generator.image(at: CMTime(seconds: center, preferredTimescale: 60_000))
            XCTAssertLessThan(FilmstripFrameQuality.score(original.image), 0.05)
            XCTAssertGreaterThan(FilmstripFrameQuality.score(sample.image), 0.25)
            XCTAssertLessThanOrEqual(abs(sample.actualTime - center), axis.span / Double(count) / 2)
            XCTAssertEqual(sample.requestedTime, center, accuracy: 0.000_001)
            XCTAssertFalse(sample.needsRefinement)
        }
        await sampler.load(asset: asset, mediaID: mediaID, axis: axis, count: count, priority: 0)
        for (before, after) in zip(samples, sampler.displayedSamples(mediaID: mediaID, axis: axis, count: count)) {
            XCTAssertTrue(before?.image === after?.image)
        }
    }

    @MainActor
    func testNativeFilmstripReflowKeepsEveryTileFilledAndStableUntilItsOwnFrameArrives() async throws {
        let asset = AVURLAsset(url: try primaryFixture())
        let axis = TimeAxis(duration: try await asset.load(.duration).seconds)
        let mediaID = UUID()
        let sampler = FilmstripSampler()
        await sampler.load(asset: asset, mediaID: mediaID, axis: axis, count: 4, priority: 6)
        XCTAssertEqual(sampler.displayedSamples(mediaID: mediaID, axis: axis, count: 4).compactMap { $0 }.count, 4)
        for count in [6, 31, 8, 24, 5, 26] {
            XCTAssertTrue(sampler.isReflowing(mediaID: mediaID, axis: axis, count: count))
            let visible = sampler.displayedSamples(mediaID: mediaID, axis: axis, count: count)
            XCTAssertEqual(visible.compactMap { $0 }.count, count, "Every slot stays filled during resize to \(count) cells")
        }
        let count = 26
        let fallback = sampler.displayedSamples(mediaID: mediaID, axis: axis, count: count)
        let targets = axis.sampleTimes(count: count)
        let load = Task { await sampler.load(asset: asset, mediaID: mediaID, axis: axis, count: count, priority: 6) }
        for _ in 0..<40 {
            let visible = sampler.displayedSamples(mediaID: mediaID, axis: axis, count: count)
            XCTAssertEqual(visible.compactMap { $0 }.count, count)
            for (index, target) in targets.enumerated() where sampler.cache[SampleKey(mediaID: mediaID, time: target)] == nil {
                XCTAssertTrue(visible[index]?.image === fallback[index]?.image, "A reused tile stays stable until its own frame is decoded")
            }
            if targets.allSatisfy({ sampler.cache[SampleKey(mediaID: mediaID, time: $0)] != nil }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await load.value
        let final = sampler.displayedSamples(mediaID: mediaID, axis: axis, count: count)
        XCTAssertEqual(final.compactMap { $0 }.count, count)
        for (time, sample) in zip(targets, final) {
            XCTAssertEqual(try XCTUnwrap(sample).requestedTime, time, accuracy: 1.0 / 60_000)
        }
    }

    @MainActor
    func testNativeThumbnailCacheReflows() async throws {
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
        XCTAssertNotNil(sampler.sample(at: firstTarget, mediaID: mediaID, axis: axis, count: 6))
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
        // Click at the pointer's time within the short scene, independently of
        // whichever approximate frame the thumbnail cell has cached.
        let width: CGFloat = 1000
        let x = width * CGFloat(axis.fraction(for: 42.6))
        let target = axis.time(at: x, width: width)
        XCTAssertEqual(target, 42.6, accuracy: 0.000_001)
        session.scrub(to: target, surface: .filmstripDrag)
        session.finishScrub(.filmstripDrag)
        await waitFor { !session.isSeeking }
        XCTAssertEqual(try XCTUnwrap(session.lastCommit?.requestedTime), target, accuracy: 0.000_001)
        XCTAssertEqual(session.confirmedTime, target, accuracy: 1.0 / 30)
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
