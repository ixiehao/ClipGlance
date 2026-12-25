import AVFoundation
import XCTest
@testable import NextFramePlayerKit

final class AudioTrackTests: XCTestCase {
    @MainActor
    func testNativeAudioTrackSelectionPreservesTransportAndClearsOnSwitch() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["NEXTFRAMEPLAYER_TEST_AUDIO_VIDEO"],
              let primary = environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set the audio and primary synthetic fixtures.")
        }
        let session = PlaybackSession()
        defer { session.close() }
        session.open(URL(fileURLWithPath: path))
        try await waitFor { session.isReady && session.audioTracks.count == 2 && session.selectedAudioTrackID != nil }
        let item = try XCTUnwrap(session.player.currentItem)
        let identity = session.mediaID
        let loadedGroup = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let group = try XCTUnwrap(loadedGroup)
        let selected = try XCTUnwrap(session.selectedAudioTrackID)
        XCTAssertEqual(session.audioTracks.count, 2)
        XCTAssertNotEqual(session.audioTracks[0].title, session.audioTracks[1].title)
        let alternate = try XCTUnwrap(session.audioTracks.first { $0.id != selected })
        session.seek(to: 3.5)
        try await waitFor { !session.isSeeking }
        let commit = session.lastCommit
        session.selectAudioTrack(alternate.id)
        try await waitFor { session.selectedAudioTrackID == alternate.id }
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: group), group.options[alternate.id])
        XCTAssertFalse(session.isPlaying)
        XCTAssertEqual(session.confirmedTime, 3.5, accuracy: 0.04)
        XCTAssertEqual(session.lastCommit, commit)
        session.togglePlayback()
        session.selectAudioTrack(selected)
        try await waitFor { session.selectedAudioTrackID == selected && session.confirmedTime > 3.5 }
        XCTAssertTrue(session.isPlaying)
        XCTAssertEqual(session.mediaID, identity)
        XCTAssertTrue(session.player.currentItem === item)
        XCTAssertEqual(session.lastCommit, commit)
        XCTAssertFalse(session.isSeeking)
        session.open(URL(fileURLWithPath: primary))
        try await waitFor { session.isReady }
        XCTAssertTrue(session.audioTracks.isEmpty)
        XCTAssertNil(session.selectedAudioTrackID)
        session.open(URL(fileURLWithPath: path))
        session.open(URL(fileURLWithPath: primary))
        try await waitFor { session.isReady }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(session.audioTracks.isEmpty)
        XCTAssertNil(session.selectedAudioTrackID)
    }

    @MainActor
    func testExternalTransportUsesNativeRateAndPositionWithoutAffectingScrub() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set the primary synthetic fixture.")
        }
        let session = PlaybackSession()
        defer { session.close() }
        session.open(URL(fileURLWithPath: path))
        try await waitFor { session.isReady }
        session.setExternalTransportActive(true)
        session.player.play()
        try await waitFor { session.isPlaying && session.confirmedTime > 0 }
        session.player.pause()
        try await waitFor { !session.isPlaying }
        _ = await session.player.seek(to: CMTime(seconds: 3.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try await waitFor { abs(session.confirmedTime - 3.5) < 0.04 }
        XCTAssertEqual(session.position, 3.5, accuracy: 0.04)
        session.player.play()
        try await waitFor { session.isPlaying }
        session.scrub(to: 4.5, surface: .filmstripDrag)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(session.isPlaying)
        XCTAssertTrue(session.hasPlaybackIntent)
        session.finishScrub(.filmstripDrag)
        try await waitFor { !session.isSeeking && session.isPlaying }
        session.setExternalTransportActive(false)
        XCTAssertTrue(session.isPlaying)
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for audio playback state")
        throw NSError(domain: "NextFramePlayer.AudioTrackTests", code: 1)
    }
}
