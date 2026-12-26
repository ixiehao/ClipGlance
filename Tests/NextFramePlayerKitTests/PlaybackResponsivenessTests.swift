import AVFoundation
import Combine
import XCTest
@testable import NextFramePlayerKit

/// Compare identical Release runs on the same machine. Time is diagnostic only.
/// Correct output, independent of the speed of the machine, is the assertion.
@MainActor
final class PlaybackResponsivenessTests: XCTestCase {
    private func fixture() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Provide the generated 12 second, 30 fps H.264 fixture.")
        }
        return URL(fileURLWithPath: path)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw ProbeError.timeout
    }

    private enum ProbeError: Error { case timeout }

    private func report(_ metric: String, _ samples: [Double]) {
        let sorted = samples.sorted()
        print(String(format: "PERF %@ n=%d median=%.3fms p95=%.3fms", metric, sorted.count,
                     sorted[sorted.count / 2], sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]))
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime * 1000 }

    func testSameTargetScrubSupersedesPendingSeek() async throws {
        let session = PlaybackSession()
        defer { session.close() }
        session.open(try fixture())
        try await waitFor { session.isReady }
        for resumes in [false, true] {
            _ = await session.seekAndWait(to: 1)
            session.seek(to: 7, resumePlayback: resumes)
            session.scrub(to: 7, surface: .timelineDrag)
            session.scrub(to: 7, surface: .timelineDrag)
            try await Task.sleep(for: .milliseconds(400))
            print("same-target resume=\(resumes) native=\(session.player.currentTime().seconds) confirmed=\(session.confirmedTime) position=\(session.position) rate=\(session.player.rate)")
            XCTAssertEqual(session.player.currentTime().seconds, 7, accuracy: 0.13)
            XCTAssertEqual(session.confirmedTime, 7, accuracy: 0.13)
            XCTAssertEqual(session.position, 7, accuracy: 0.0001)
            XCTAssertEqual(session.player.rate, 0)
            XCTAssertEqual(session.activeScrub, .timelineDrag)
            session.finishScrub(.timelineDrag)
            try await waitFor { !session.isSeeking }
            XCTAssertNil(session.activeScrub)
            XCTAssertEqual(session.confirmedTime, 7, accuracy: 0.1)
            XCTAssertEqual(session.player.rate > 0, resumes)
            session.pauseAndCancelPendingTransport()
        }
    }

    func testScrubCoalescingCancellationAndMediaReplacement() async throws {
        let video = try fixture()
        let session = PlaybackSession(resumesPlaybackAfterScrub: false)
        defer { session.close() }
        session.open(video)
        try await waitFor { session.isReady }
        _ = await session.seekAndWait(to: 1)
        session.seek(to: 8, resumePlayback: true)
        for target in [8.0, 3, 6, 4, 4] {
            session.scrub(to: target, surface: .timelineDrag)
        }
        try await waitFor { abs(session.confirmedTime - 4) < 0.13 }
        XCTAssertEqual(session.player.currentTime().seconds, 4, accuracy: 0.13)
        XCTAssertEqual(session.position, 4, accuracy: 0.0001)
        XCTAssertEqual(session.player.rate, 0)
        XCTAssertEqual(session.activeScrub, .timelineDrag)
        session.finishScrub(.timelineDrag)
        try await waitFor { !session.isSeeking }
        XCTAssertEqual(session.confirmedTime, 4, accuracy: 0.0001)
        XCTAssertEqual(session.player.currentTime().seconds, 4, accuracy: 0.0001)
        XCTAssertEqual(session.player.rate, 0)
        XCTAssertNil(session.activeScrub)

        session.scrub(to: 9, surface: .timelineDrag)
        session.pauseAndCancelPendingTransport()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(session.activeScrub)
        XCTAssertEqual(session.player.rate, 0)
        XCTAssertFalse(session.isSeeking)

        session.seek(to: 8, resumePlayback: true)
        session.scrub(to: 8, surface: .timelineDrag)
        let oldID = session.mediaID
        session.open(video)
        try await waitFor { session.isReady && session.mediaID != oldID }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(session.activeScrub)
        XCTAssertEqual(session.player.rate, 0)
        XCTAssertEqual(session.position, 0, accuracy: 0.13)
        XCTAssertEqual(session.confirmedTime, 0, accuracy: 0.13)
        XCTAssertEqual(session.player.currentTime().seconds, 0, accuracy: 0.13)
    }

    func testRepeatedOpenSeekStepAndDecodedTimestamps() async throws {
        let video = try fixture()
        let session = PlaybackSession()
        defer { session.close() }
        var openings = [Double](), seeks = [Double](), steps = [Double]()
        for _ in 0..<5 {
            let start = now
            session.open(video)
            try await waitFor { session.isReady }
            openings.append(now - start)
        }
        let item = try XCTUnwrap(session.player.currentItem)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { item.remove(output) }
        for i in 0..<24 {
            let target = Double(1 + (i * 7) % 19) / 2
            let start = now
            let result = await session.seekAndWait(to: target)
            seeks.append(now - start)
            let moment = try XCTUnwrap(result)
            XCTAssertEqual(moment.confirmedTime, target, accuracy: 0.0001)
            let time = CMTime(seconds: target, preferredTimescale: 60_000)
            try await waitFor { output.hasNewPixelBuffer(forItemTime: time) }
            var pts = CMTime.invalid
            XCTAssertNotNil(output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &pts))
            XCTAssertEqual(pts.seconds, target, accuracy: 0.0001)
        }
        for _ in 0..<12 {
            let previous = session.confirmedTime
            let start = now
            session.step(by: 1)
            try await waitFor { !session.isSeeking }
            steps.append(now - start)
            XCTAssertNil(session.notice)
            XCTAssertEqual(session.confirmedTime, previous + 1.0 / 30, accuracy: 0.0001)
        }
        report("open-ready", openings)
        report("seek-confirmed", seeks)
        report("step-confirmed", steps)
    }

    func testDisplayedFramesAndCoalescedScrub() async throws {
        let session = PlaybackSession()
        defer { session.close() }
        session.open(try fixture())
        try await waitFor { session.isReady }
        let sampler = FilmstripSampler()
        let axis = TimeAxis(duration: session.duration)
        let media = session.mediaID
        await sampler.load(asset: session.asset, mediaID: media, axis: axis, count: 16, priority: 3)
        let start = now
        var total = 0
        for _ in 0..<2000 {
            let samples = sampler.displayedSamples(mediaID: media, axis: axis, count: 16)
            total += samples.compactMap { $0 }.count
        }
        print(String(format: "PERF layouts-2000 %.3fms", now - start))
        XCTAssertEqual(total, 32_000)
        var changes = 0
        let observer = session.objectWillChange.sink { changes += 1 }
        for i in 1...600 { session.scrub(to: Double(i) / 100, surface: .timelineDrag) }
        print("PERF scrub-600 changes=\(changes)")
        XCTAssertLessThan(changes, 620, "A drag should not republish its unchanged surface on every movement")
        observer.cancel()
        session.finishScrub(.timelineDrag)
        try await waitFor { !session.isSeeking }
        XCTAssertEqual(session.confirmedTime, 6, accuracy: 0.0001)
        XCTAssertEqual(session.lastCommit?.requestedTime, 6)
    }

    func testCancellingHostRequestCannotResumeOrRetireNewerSeek() async throws {
        let session = PlaybackSession()
        defer { session.close() }
        session.open(try fixture())
        try await waitFor { session.isReady }
        _ = await session.seekAndWait(to: 1)
        let original = session.lastCommit
        // Cancel synchronously at the beginning of the request, before the
        // native seek can run. No arbitrary sleeps or decoder timing races.
        var pending: Task<PlaybackMoment?, Never>?
        let observation = session.$isSeeking.filter { $0 }.first().sink { _ in pending?.cancel() }
        pending = Task { await session.seekAndWait(to: 8, resumePlayback: true) }
        let cancelled = await pending?.value
        observation.cancel()
        XCTAssertNil(cancelled)
        try await waitFor { !session.isSeeking }
        XCTAssertEqual(session.lastCommit, original)
        XCTAssertFalse(session.hasPlaybackIntent)
        XCTAssertEqual(session.player.rate, 0)

        let old = Task { await session.seekAndWait(to: 9, resumePlayback: true) }
        await Task.yield()
        old.cancel()
        let latest = await session.seekAndWait(to: 3.5)
        let abandoned = await old.value
        XCTAssertNil(abandoned)
        XCTAssertEqual(latest?.confirmedTime, 3.5)
        XCTAssertEqual(session.lastCommit, latest)
        XCTAssertFalse(session.hasPlaybackIntent)
    }

    func testExplicitDisableDuringSuppressionSurvivesReturn() async throws {
        let session = PlaybackSession()
        defer { session.close() }
        session.open(try fixture())
        try await waitFor { session.isReady }
        _ = await session.seekAndWait(to: 2)
        XCTAssertTrue(session.setRangeStart(at: 1))
        XCTAssertTrue(session.setRangeEnd(at: 4))
        session.setRangeLoopSuppressed(true)
        session.setRangeLoopActive(false)
        session.setRangeLoopSuppressed(false)
        XCTAssertFalse(session.isRangeLoopActive)
        XCTAssertEqual(session.playbackRange, PlaybackRange(start: 1, end: 4))
    }

    func testFrameStepOnVFRMatchesSourcePresentationTimestamps() async throws {
        let url = try fixture().deletingLastPathComponent().appendingPathComponent("h264-vfr-640x360-8s.mp4")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("Generate the VFR fixture.") }
        let session = PlaybackSession()
        defer { session.close() }
        session.open(url)
        try await waitFor { session.isReady }
        let asset = try XCTUnwrap(session.asset)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        // Map the compressed track's presentation samples through the MP4
        // edits. This fixture starts with an empty edit and includes B-frames.
        let track = try XCTUnwrap(tracks.first)
        let segments = try await track.load(.segments)
        let mapping = try XCTUnwrap(segments.first { !$0.isEmpty }?.timeMapping)
        let cursor = try XCTUnwrap(track.makeSampleCursor(presentationTimeStamp: mapping.source.start))
        var pts: [Double] = []
        repeat {
            let fraction = (cursor.presentationTimeStamp.seconds - mapping.source.start.seconds) / mapping.source.duration.seconds
            pts.append(mapping.target.start.seconds + fraction * mapping.target.duration.seconds)
        } while cursor.stepInPresentationOrder(byCount: 1) == 1
        let gap = try XCTUnwrap(pts.indices.dropFirst().first { pts[$0 - 1] > 0.1 && pts[$0] - pts[$0 - 1] > 0.05 })
        print("VFR interior gap: \(pts[gap - 1])..\(pts[gap])")
        let first = max(0, min(gap - 12, pts.count - 26))
        guard pts.count > first + 25 else { return XCTFail("Missing source timestamps") }
        let forward = ((first + 1)...(first + 25)).map { ($0, 1) }
        let reverse = (first..<(first + 25)).reversed().map { ($0, -1) }
        let item = try XCTUnwrap(session.player.currentItem)
        let hostOutput = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        for attached in [false, true] {
            if attached { item.add(hostOutput) }
            defer { if attached { item.remove(hostOutput) } }
            _ = await session.seekAndWait(to: pts[first])
            for (index, direction) in forward + reverse {
                session.step(by: direction)
                try await waitFor { !session.isSeeking }
                XCTAssertNil(session.notice)
                XCTAssertEqual(session.confirmedTime, pts[index], accuracy: 0.00001)
                XCTAssertEqual(item.outputs.count, attached ? 1 : 0)
                if attached {
                    XCTAssertTrue(item.outputs.first === hostOutput)
                    let time = CMTime(seconds: pts[index] + 0.001, preferredTimescale: 60_000)
                    var displayed = CMTime.invalid
                    try await waitFor {
                        hostOutput.hasNewPixelBuffer(forItemTime: time) &&
                        hostOutput.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &displayed) != nil &&
                        abs(displayed.seconds - pts[index]) < 0.00001
                    }
                    XCTAssertEqual(session.confirmedTime, displayed.seconds, accuracy: 0.00001)
                }
            }
        }
        session.step(by: 5)
        session.pauseAndCancelPendingTransport()
        XCTAssertTrue(item.outputs.isEmpty)
        XCTAssertFalse(session.isSeeking)
    }

    func testCacheBudgetResetAndSingleDecoderReplacement() async throws {
        let asset = AVURLAsset(url: try fixture())
        let budget = 512 * 1024
        let sampler = FilmstripSampler(budget: budget, maximumConcurrentDecoders: 1)
        let media = UUID()
        let axis = TimeAxis(duration: try await asset.load(.duration).seconds)
        for count in [6, 16, 8, 16] {
            await sampler.load(asset: asset, mediaID: media, axis: axis, count: count, priority: 3)
            XCTAssertGreaterThan(sampler.cachedBytes, 0)
            XCTAssertLessThanOrEqual(sampler.cachedBytes, budget)
            XCTAssertEqual(sampler.cachedBytes, sampler.cache.values.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height })
            let displayed = sampler.displayedSamples(mediaID: media, axis: axis, count: count)
            XCTAssertEqual(displayed.count, count)
            for case let sample? in displayed {
                let key = SampleKey(mediaID: media, time: sample.requestedTime)
                XCTAssertTrue(sampler.cache[key]?.image === sample.image)
            }
        }
        sampler.reset(for: UUID())
        XCTAssertEqual(sampler.cachedBytes, 0)
        XCTAssertTrue(sampler.displayedSamples(mediaID: media, axis: axis, count: 16).compactMap { $0 }.isEmpty)
    }

    func testLargeSubtitleFileAndAlternatingHostLanguages() throws {
        let data = Data(String(repeating: "1\n00:00:01,000 --> 00:00:02,000\n示例 caption\n\n", count: 3000).utf8)
        let start = now
        let doc = try SubtitleDocument(data: data, format: "srt")
        print(String(format: "PERF srt-3000 %.3fms", now - start))
        XCTAssertEqual(doc.cues.count, 3000)
        let lookup = now
        var matches = 0
        for _ in 0..<5000 {
            if PlayerText.string("Play", language: .simplifiedChinese) == "播放",
               PlayerText.string("Play", language: .english) == "Play" { matches += 1 }
        }
        print(String(format: "PERF strings-10000 %.3fms", now - lookup))
        XCTAssertEqual(matches, 5000)
    }
}
