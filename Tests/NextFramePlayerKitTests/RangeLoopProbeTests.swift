import AppKit
import AVFoundation
import XCTest
@testable import NextFramePlayerKit

/// Opt-in real-media probe for the A–B loop (set NEXTFRAMEPLAYER_RANGE_PROBE=1).
/// It measures where each loop lands, how far past B playback ran before the
/// wrap, and checks the decoded frame at every landing time of the yellow scene.
final class RangeLoopProbeTests: XCTestCase {
    private struct Scenario {
        let name: String
        let url: URL
        let start: Double
        let end: Double
        let rate: Float
        let loops: Int
        let checksYellow: Bool
    }

    @MainActor
    func testRangeLoopLandingProbe() async throws {
        guard ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_RANGE_PROBE"] == "1" else { return }
        let environment = ProcessInfo.processInfo.environment
        guard let primaryPath = environment["NEXTFRAMEPLAYER_TEST_VIDEO"],
              let flashPath = environment["NEXTFRAMEPLAYER_TEST_FLASH_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_VIDEO and NEXTFRAMEPLAYER_TEST_FLASH_VIDEO for the range probe.")
        }
        let primary = URL(fileURLWithPath: primaryPath)
        let flash = URL(fileURLWithPath: flashPath)
        let directory = primary.deletingLastPathComponent()
        let longgop = directory.appendingPathComponent("h264-longgop-1280x720-30fps-20s.mp4")
        let vfr = directory.appendingPathComponent("h264-vfr-640x360-8s.mp4")
        var scenarios = [
            Scenario(name: "flash-0.5x", url: flash, start: 42.2, end: 43.2, rate: 0.5, loops: 6, checksYellow: true),
            Scenario(name: "flash-1x", url: flash, start: 42.2, end: 43.2, rate: 1, loops: 10, checksYellow: true),
            Scenario(name: "flash-2x", url: flash, start: 42.2, end: 43.2, rate: 2, loops: 10, checksYellow: true)
        ]
        if FileManager.default.fileExists(atPath: longgop.path) {
            scenarios.append(Scenario(name: "longgop-1x", url: longgop, start: 4.2, end: 4.8, rate: 1, loops: 10, checksYellow: false))
            scenarios.append(Scenario(name: "longgop-2x", url: longgop, start: 4.2, end: 5.2, rate: 2, loops: 10, checksYellow: false))
        }
        if FileManager.default.fileExists(atPath: vfr.path) {
            scenarios.append(Scenario(name: "vfr-1x", url: vfr, start: 2.2, end: 2.8, rate: 1, loops: 10, checksYellow: false))
        }
        print("RANGE_PROBE|scenario|rate|loops|windowMs|frameMs|maxLandingErrMs|meanLandingErrMs|driftMs|maxOvershootMs|meanOvershootMs|yellowFrames")
        var failures: [String] = []
        for scenario in scenarios {
            let session = PlaybackSession()
            defer { session.close() }
            session.open(scenario.url)
            await waitFor(seconds: 8) { session.isReady || session.state != .loading }
            XCTAssertTrue(session.isReady, scenario.name)
            guard session.isReady else { continue }
            session.seek(to: scenario.start)
            await waitFor(seconds: 5) { !session.isSeeking }
            XCTAssertTrue(session.setRangeStart(), "\(scenario.name): point A from confirmed time")
            XCTAssertTrue(session.setRangeEnd(at: scenario.end), "\(scenario.name): point B")
            session.setRate(scenario.rate)
            let window = scenario.end - scenario.start
            session.togglePlayback()
            await waitFor(seconds: Double(scenario.loops) * window / Double(scenario.rate) + 6) {
                session.completedRangeLoops >= scenario.loops
            }
            session.togglePlayback()
            await waitFor(seconds: 3) { !session.isPlaying }
            let samples = Array(session.rangeLoopSamples.prefix(scenario.loops))
            XCTAssertGreaterThanOrEqual(samples.count, scenario.loops, scenario.name)
            guard samples.count >= scenario.loops else { continue }
            let landingErrors = samples.map { ($0.landedTime - scenario.start) * 1000 }
            let overshoots = samples.map { ($0.triggerTime - scenario.end) * 1000 }
            let maxLanding = landingErrors.map(abs).max() ?? 0
            let meanLanding = landingErrors.reduce(0, +) / Double(landingErrors.count)
            let drift = (landingErrors.last ?? 0) - (landingErrors.first ?? 0)
            let maxOver = overshoots.max() ?? 0
            let meanOver = overshoots.reduce(0, +) / Double(overshoots.count)
            var yellowCount = 0
            if scenario.checksYellow {
                for sample in samples where try await isYellowFrame(assetURL: scenario.url, at: sample.landedTime) {
                    yellowCount += 1
                }
            }
            let frameMilliseconds = session.frameDurationSeconds * 1000
            print(String(format: "RANGE_PROBE|%@|%.2fx|%d|%.1f|%.2f|%.3f|%.3f|%.3f|%.3f|%.3f|%d/%d",
                         scenario.name, scenario.rate, samples.count, window * 1000, frameMilliseconds,
                         maxLanding, meanLanding, drift, maxOver, meanOver, yellowCount, samples.count))
            // Pass criteria: landing stays inside the existing 40 ms zero-tolerance
            // seek budget, playback never runs more than about one frame plus a
            // clock tick past B, and every landing decodes the yellow start frame.
            if maxLanding > 40 {
                failures.append("\(scenario.name): landing \(maxLanding) ms > 40 ms")
            }
            if maxOver > frameMilliseconds * 1.5 + 25 {
                failures.append("\(scenario.name): overshoot \(maxOver) ms > \(frameMilliseconds * 1.5 + 25) ms")
            }
            if scenario.checksYellow, yellowCount != samples.count {
                failures.append("\(scenario.name): yellow \(yellowCount)/\(samples.count)")
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "; "))
    }

    private func isYellowFrame(assetURL: URL, at time: Double) async throws -> Bool {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: assetURL))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (image, _) = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 60_000))
        guard let color = NSBitmapImageRep(cgImage: image).colorAt(x: image.width / 2, y: image.height / 2)?
            .usingColorSpace(.deviceRGB) else { return false }
        return color.redComponent > 0.7 && color.greenComponent > 0.6 && color.blueComponent < 0.4
    }

    @MainActor
    private func waitFor(seconds: Double, _ condition: () -> Bool) async {
        let iterations = max(1, Int(seconds * 40))
        for _ in 0..<iterations {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Timed out waiting for playback state")
    }
}
