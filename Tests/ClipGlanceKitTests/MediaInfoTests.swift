import Foundation
import XCTest
import ClipGlanceKit

final class MediaInfoTests: XCTestCase {
    func testFormatNamesFourCCAndAspectRatios() {
        func code(_ text: String) -> FourCharCode {
            text.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
        }
        XCTAssertEqual(MediaInfo.formatName(for: code("avc1")), "H.264 (avc1)")
        XCTAssertEqual(MediaInfo.formatName(for: code("hvc1")), "HEVC (hvc1)")
        XCTAssertEqual(MediaInfo.formatName(for: code("mp4a")), "AAC (mp4a)")
        XCTAssertEqual(MediaInfo.formatName(for: code("alac")), "Apple Lossless (alac)")
        XCTAssertEqual(MediaInfo.formatName(for: code("zzzz")), "zzzz", "Unknown codecs keep their native FourCC")
        XCTAssertEqual(MediaInfo.fourCC(code("avc1")), "avc1")
        XCTAssertNil(MediaInfo.formatName(for: 0))

        XCTAssertEqual(MediaInfo.aspectRatioText(width: 1920, height: 1080), "16:9")
        XCTAssertEqual(MediaInfo.aspectRatioText(width: 1080, height: 1920), "9:16")
        XCTAssertEqual(MediaInfo.aspectRatioText(width: 640, height: 360), "16:9")
        XCTAssertEqual(MediaInfo.aspectRatioText(width: 1080, height: 1080), "1:1")
        XCTAssertEqual(MediaInfo.aspectRatioText(width: 1000, height: 625), "8:5")
        XCTAssertEqual(MediaInfo.aspectRatioText(width: 1000, height: 432), "2.31:1")
        XCTAssertEqual(MediaInfo.aspectRatioText(width: 1001, height: 433), "2.31:1")
        XCTAssertNil(MediaInfo.aspectRatioText(width: 0, height: 100))
        XCTAssertNil(MediaInfo.aspectRatioText(width: .nan, height: 100))
    }

    func testAspectRatioRejectsUnrepresentablePixelDimensions() {
        for value in [Double.nan, .infinity, -.infinity, 0, -1, 0.25, Double(Int.max), .greatestFiniteMagnitude] {
            XCTAssertNil(MediaInfo.aspectRatioText(width: value, height: 1080))
            XCTAssertNil(MediaInfo.aspectRatioText(width: 1920, height: value))
        }
        XCTAssertNil(MediaInfo.aspectRatioText(width: .greatestFiniteMagnitude, height: .leastNonzeroMagnitude))
        XCTAssertEqual(MediaInfo.aspectRatioText(width: 1919.6, height: 1079.6), "16:9")
    }

    @MainActor
    func testMediaInfoReadsLocalFixtureAndReportsMissingFiles() async throws {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nfp-missing-\(UUID().uuidString).mp4")
        let missing = await MediaInfo.read(from: missingURL)
        XCTAssertEqual(missing.error, "Unable to read media information.")
        XCTAssertEqual(missing.fileExtension, "mp4")
        XCTAssertNil(missing.duration)
        XCTAssertNil(missing.encodedResolution)
        XCTAssertNil(missing.videoCodec)
        XCTAssertEqual(missing.url, missingURL.standardizedFileURL)

        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_VIDEO to a locally generated H.264 sample.")
        }
        let url = URL(fileURLWithPath: path)
        let info = await MediaInfo.read(from: url)
        XCTAssertNil(info.error)
        XCTAssertEqual(info.fileExtension, "mp4")
        XCTAssertGreaterThan(info.fileSizeBytes ?? 0, 0)
        XCTAssertEqual(try XCTUnwrap(info.duration), 12, accuracy: 0.2)
        XCTAssertEqual(info.encodedResolution, CGSize(width: 640, height: 360))
        XCTAssertEqual(info.displayResolution, CGSize(width: 640, height: 360))
        XCTAssertEqual(info.videoCodec, "H.264 (avc1)")
        XCTAssertEqual(try XCTUnwrap(info.nominalFrameRate), 30, accuracy: 0.5)
        XCTAssertEqual(info.videoTrackCount, 1)
        XCTAssertEqual(info.audioTrackCount, 0)
        XCTAssertNil(info.audio)
        XCTAssertEqual(info.subtitleTrackCount ?? 0, 0)

        // The VFR fixture reports a nominal frame rate only, never a proof of CFR.
        let vfrURL = url.deletingLastPathComponent().appendingPathComponent("h264-vfr-640x360-8s.mp4")
        if FileManager.default.fileExists(atPath: vfrURL.path) {
            let vfr = await MediaInfo.read(from: vfrURL)
            XCTAssertNil(vfr.error)
            XCTAssertNotNil(vfr.nominalFrameRate)
            XCTAssertEqual(vfr.encodedResolution, CGSize(width: 640, height: 360))
        }
    }

    @MainActor
    func testCancelledReadStopsWithoutClaimingSuccess() async {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            return
        }
        let task = Task { await MediaInfo.read(from: URL(fileURLWithPath: path)) }
        task.cancel()
        let info = await task.value
        // A cancelled read either finishes normally or reports failure; it never
        // leaves a partially populated struct without an error.
        if info.duration == nil {
            XCTAssertEqual(info.error, "Unable to read media information.")
        }
    }
}
