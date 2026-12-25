import AVFoundation
import XCTest
@testable import NextFramePlayerKit

final class PictureInPictureTests: XCTestCase {
    @MainActor
    func testNoMediaCannotEnterPictureInPicture() {
        let session = PlaybackSession()
        let pictureInPicture = PlaybackPictureInPicture(session: session)
        XCTAssertFalse(pictureInPicture.canToggle)
        XCTAssertFalse(pictureInPicture.isActive)
        XCTAssertFalse(pictureInPicture.toggle())
        pictureInPicture.stop()
        XCTAssertFalse(pictureInPicture.isTransitioning)
        XCTAssertEqual(pictureInPicture.unavailabilityReason,
                       pictureInPicture.isSupported ? "Open a video before entering Picture in Picture." :
                           "Picture in Picture is unavailable on this Mac.")
        XCTAssertNil(pictureInPicture.lastError)
    }

    @MainActor
    func testRotationAndCloseUpdatePictureInPictureEligibility() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Generate and provide the native playback fixture.")
        }
        let session = PlaybackSession()
        let pictureInPicture = PlaybackPictureInPicture(session: session)
        session.open(URL(fileURLWithPath: path))
        defer { session.close() }
        for _ in 0..<200 {
            if session.state != .loading { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(session.isReady)
        session.rotateVideo(by: 1)
        XCTAssertFalse(pictureInPicture.canToggle)
        XCTAssertEqual(pictureInPicture.unavailabilityReason,
                       pictureInPicture.isSupported ? "Reset video rotation to enter Picture in Picture." :
                           "Picture in Picture is unavailable on this Mac.")
        session.resetVideoRotation()
        XCTAssertFalse(pictureInPicture.canToggle, "No actual player layer is attached")
        XCTAssertEqual(pictureInPicture.unavailabilityReason,
                       pictureInPicture.isSupported ? "Picture in Picture is not currently available." :
                           "Picture in Picture is unavailable on this Mac.")
        session.close()
        XCTAssertEqual(pictureInPicture.unavailabilityReason,
                       pictureInPicture.isSupported ? "Open a video before entering Picture in Picture." :
                           "Picture in Picture is unavailable on this Mac.")
    }
}
