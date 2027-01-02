import AppKit
import AVFoundation
import ImageIO
import XCTest
@testable import ClipGlanceKit

final class FrameCaptureTests: XCTestCase {
    @MainActor
    func testCaptureUnavailableWithoutConfirmedFrame() async throws {
        let session = PlaybackSession()
        XCTAssertFalse(session.canCaptureCurrentFrame)
        do {
            _ = try await session.captureCurrentFrame()
            XCTFail("An empty session cannot capture a video frame")
        } catch FrameCaptureError.unavailable { }
    }

    @MainActor
    func testCapturePreservesConfirmedTimeAndFullResolution() async throws {
        let session = PlaybackSession()
        let url = try fixture("NEXTFRAMEPLAYER_TEST_VIDEO")
        defer { session.close() }
        session.open(url)
        await waitFor { session.isReady }
        session.seek(to: 3.5)
        XCTAssertFalse(session.canCaptureCurrentFrame)
        await waitFor { !session.isSeeking }
        let requested = session.confirmedTime
        let commit = session.lastCommit
        let frame = try await session.captureCurrentFrame()
        XCTAssertEqual(frame.mediaID, session.mediaID)
        XCTAssertEqual(frame.url, url.standardizedFileURL)
        XCTAssertEqual(frame.requestedTime, requested)
        XCTAssertEqual(frame.actualTime, requested, accuracy: 1.0 / 30)
        let size = try XCTUnwrap(session.presentationSize)
        XCTAssertEqual(frame.image.width, Int(size.width))
        XCTAssertEqual(frame.image.height, Int(size.height))
        // The App encodes captured immutable frames off the main actor.
        let png = try await Task.detached(priority: .userInitiated) { try frame.pngData() }.value
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, frame.image.width)
        XCTAssertEqual(decoded.height, frame.image.height)
        XCTAssertEqual(session.confirmedTime, requested)
        XCTAssertEqual(session.lastCommit, commit)

        session.rotateVideo(by: 1)
        let rotated = try await session.captureCurrentFrame()
        XCTAssertEqual(rotated.image.width, frame.image.height)
        XCTAssertEqual(rotated.image.height, frame.image.width)
        XCTAssertEqual(rotated.actualTime, frame.actualTime)
        XCTAssertEqual(session.lastCommit, commit)
    }

    @MainActor
    func testCapturePlayingShortSceneUsesConfirmedFrameWithoutSeeking() async throws {
        let session = PlaybackSession()
        defer { session.close() }
        session.open(try fixture("NEXTFRAMEPLAYER_TEST_FLASH_VIDEO"))
        await waitFor { session.isReady }
        session.seek(to: 42.3)
        await waitFor { !session.isSeeking }
        let commit = session.lastCommit
        session.togglePlayback()
        let requested = session.confirmedTime
        let frame = try await session.captureCurrentFrame()
        XCTAssertEqual(frame.requestedTime, requested)
        XCTAssertEqual(frame.actualTime, requested, accuracy: 1.0 / 30)
        let color = NSBitmapImageRep(cgImage: frame.image).colorAt(x: frame.image.width / 2, y: frame.image.height / 2)
        let rgb = try XCTUnwrap(color?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(rgb.redComponent, 0.7)
        XCTAssertGreaterThan(rgb.greenComponent, 0.6)
        XCTAssertLessThan(rgb.blueComponent, 0.4)
        XCTAssertTrue(session.isPlaying)
        XCTAssertEqual(session.lastCommit, commit)
    }

    @MainActor
    func testCaptureClockwiseRotationPreservesPixelOrder() throws {
        let bytes = Data([255, 0, 0, 255, 0, 0, 255, 255])
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let source = try XCTUnwrap(CGImage(width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                                           bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let rotated = try PlaybackSession.rotatedFrame(source, quarterTurns: 1)
        XCTAssertEqual(rotated.width, 1)
        XCTAssertEqual(rotated.height, 2)
        let bitmap = NSBitmapImageRep(cgImage: rotated)
        let top = try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        let bottom = try XCTUnwrap(bitmap.colorAt(x: 0, y: 1)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(top.redComponent, 0.9)
        XCTAssertGreaterThan(bottom.blueComponent, 0.9)
    }

    @MainActor
    func testCancelledCaptureDoesNotPublishAnImage() async throws {
        let session = PlaybackSession()
        defer { session.close() }
        session.open(try fixture("NEXTFRAMEPLAYER_TEST_VIDEO"))
        await waitFor { session.isReady }
        let job = Task { try await session.captureCurrentFrame() }
        job.cancel()
        do {
            _ = try await job.value
            XCTFail("Cancelled captures must not publish a frame")
        } catch is CancellationError { }
    }

    private func fixture(_ variable: String) throws -> URL {
        guard let path = ProcessInfo.processInfo.environment[variable] else {
            throw XCTSkip("Set \(variable) to the corresponding locally generated fixture.")
        }
        return URL(fileURLWithPath: path)
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for native video")
    }
}
