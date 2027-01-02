// AVFoundation owns asynchronous decoding and accepts cancellation of pending image requests.
@preconcurrency import AVFoundation
import Combine
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum FrameCaptureError: LocalizedError {
    case unavailable, decodingFailed, encodingFailed

    public var errorDescription: String? {
        switch self {
        case .unavailable: return "No confirmed video frame is available."
        case .decodingFailed: return "Could not capture the current frame."
        case .encodingFailed: return "Could not encode the captured frame."
        }
    }
}

public struct CapturedVideoFrame: Sendable {
    public let mediaID: UUID
    public let url: URL
    /// The confirmed playhead when the command was invoked.
    public let requestedTime: Double
    /// Presentation timestamp returned by the exact-tolerance decoder.
    public let actualTime: Double
    public let image: CGImage

    public func pngData() throws -> Data {
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw FrameCaptureError.encodingFailed
        }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw FrameCaptureError.encodingFailed }
        return data as Data
    }
}

@MainActor
public extension PlaybackSession {
    // Use the same cancellation-safe AVFoundation boundary as frame capture.
    internal static func verifyNativeImageDecodes(_ asset: AVURLAsset, at target: CMTime) async throws {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 96, height: 96)
        _ = try await withTaskCancellationHandler(operation: {
            try await generator.image(at: target)
        }, onCancel: {
            generator.cancelAllCGImageGeneration()
        })
    }

    var canCaptureCurrentFrame: Bool {
        isReady && (asset != nil || (compatibilityPlayback?.hasExactTimeline == true && compatibilityPlayback?.decoder.sourceDisplaySize != nil)) && confirmedTime.isFinite && activeScrub == nil && !isSeeking
    }

    /// Captures the confirmed position without touching the player or changing its transport state.
    /// The result has the source's display orientation and the user's additional rotation, at full resolution.
    func captureCurrentFrame() async throws -> CapturedVideoFrame {
        guard canCaptureCurrentFrame, let url else { throw FrameCaptureError.unavailable }
        if let playback = compatibilityPlayback {
            let identity = mediaID
            let rotation = rotationQuarterTurns
            let requested = confirmedTime
            let frame = try await playback.capture(at: requested)
            try Task.checkCancellation()
            guard mediaID == identity, isReady, rotationQuarterTurns == rotation,
                  let image = IntegratedCompatibilityPlayback.image(frame) else { throw FrameCaptureError.unavailable }
            return CapturedVideoFrame(mediaID: identity, url: url, requestedTime: requested,
                                      actualTime: frame.confirmedSourceTime - playback.origin,
                                      image: try Self.rotatedFrame(image, quarterTurns: rotation))
        }
        guard let asset else { throw FrameCaptureError.unavailable }
        try Task.checkCancellation()
        let identity = mediaID
        let rotation = rotationQuarterTurns
        let requested = confirmedTime
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // At end of playback the playhead may be on the exclusive end of the last sample.
        let target = SampleKey(mediaID: identity, time: min(requested, max(0, duration - 1.0 / 60_000))).cmTime

        // Cancel obsolete decode work immediately when the item, readiness or orientation changes.
        var obsolete = false
        let changes = $mediaID.combineLatest($state, $rotationQuarterTurns).sink { media, state, turns in
            if media != identity || state != .ready || turns != rotation {
                obsolete = true
                generator.cancelAllCGImageGeneration()
            }
        }
        defer { changes.cancel() }

        do {
            let result = try await withTaskCancellationHandler(operation: {
                try await generator.image(at: target)
            }, onCancel: {
                generator.cancelAllCGImageGeneration()
            })
            try Task.checkCancellation()
            guard !obsolete, mediaID == identity, self.asset === asset, isReady,
                  rotationQuarterTurns == rotation else { throw CancellationError() }
            guard result.actualTime.seconds.isFinite else { throw FrameCaptureError.decodingFailed }
            let image = try Self.rotatedFrame(result.image, quarterTurns: rotation)
            return CapturedVideoFrame(mediaID: identity, url: url, requestedTime: requested,
                                      actualTime: result.actualTime.seconds, image: image)
        } catch {
            if obsolete || Task.isCancelled || mediaID != identity || self.asset !== asset || !isReady ||
                rotationQuarterTurns != rotation { throw CancellationError() }
            if let captureError = error as? FrameCaptureError { throw captureError }
            throw FrameCaptureError.decodingFailed
        }
    }

    internal static func rotatedFrame(_ image: CGImage, quarterTurns: Int) throws -> CGImage {
        let turns = (quarterTurns % 4 + 4) % 4
        guard turns != 0 else { return image }
        let width = turns.isMultiple(of: 2) ? image.width : image.height
        let height = turns.isMultiple(of: 2) ? image.height : image.width
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        let alpha = CGImageAlphaInfo.premultipliedLast.rawValue
        let sourceContext = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace, bitmapInfo: alpha)
        guard let context = sourceContext ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                       bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: alpha) else {
            throw FrameCaptureError.decodingFailed
        }
        context.interpolationQuality = .none
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        // Match NativePlayerSurface's clockwise rotation in the graphics coordinate system.
        context.rotate(by: -CGFloat(turns) * .pi / 2)
        context.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        guard let rotated = context.makeImage() else { throw FrameCaptureError.decodingFailed }
        return rotated
    }
}
