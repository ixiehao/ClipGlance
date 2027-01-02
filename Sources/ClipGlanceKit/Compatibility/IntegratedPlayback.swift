import AppKit
import SwiftUI

/// The optional decoder used by the normal PlaybackSession. It owns the
/// verified runtime for as long as a decoder or its display surface needs it.
@MainActor
final class IntegratedCompatibilityPlayback {
    let runtime: CompatibilityRuntime
    let source: URL
    private(set) var timeline: FrameTimeline?
    let decoder: OptionalMPVSession
    let surface = ScheduledMetalSurface(frame: .zero)

    var origin: Double { timeline?.starts[0] ?? 0 }
    var duration: Double { decoder.duration }
    var hasExactTimeline: Bool { timeline != nil }

    init(runtime: CompatibilityRuntime, source: URL, timeline: FrameTimeline? = nil) {
        self.runtime = runtime
        self.source = source
        self.timeline = timeline
        decoder = OptionalMPVSession(configuration: runtime.configuration, trustedRuntime: runtime.trustedHandle,
                                     width: 640, height: 360, fitsDisplayAspect: true)
    }

    func open() async throws -> FrameCommit {
        if let timeline {
            return try await decoder.open(source, timeline: timeline)
        }
        let identity = try FileIdentity(source.resolvingSymlinksInPath())
        let commit = try await decoder.open(source, probingTimelineWith: runtime.ffprobe)
        guard (try? FileIdentity(source.resolvingSymlinksInPath())) == identity else {
            decoder.close()
            throw BackendError.superseded
        }
        timeline = decoder.timeline
        return commit
    }

    func seek(relative seconds: Double) async throws -> FrameCommit {
        let end = timeline?.end.nextDown ?? max(0, duration - 0.001)
        return try await decoder.seek(to: min(end, max(origin, origin + seconds)))
    }

    func frameTime(relative seconds: Double, offset count: Int) -> Double? {
        guard let timeline,
              let index = timeline.frame(at: min(timeline.end.nextDown, max(origin, origin + seconds))) else { return nil }
        let next = min(timeline.starts.count - 1, max(0, index + count))
        return timeline.starts[next] - origin
    }

    func thumbnailDecoder() async throws -> OptionalMPVSession {
        var configuration = runtime.configuration
        configuration.audioOutput = "null"
        configuration.audioDevice = nil
        let thumbnail = OptionalMPVSession(configuration: configuration, trustedRuntime: runtime.trustedHandle,
                                           width: 224, height: 126, fitsDisplayAspect: true)
        _ = try await thumbnail.open(source, timeline: timeline)
        return thumbnail
    }

    func thumbnail(at seconds: Double, decoder thumbnail: OptionalMPVSession) async throws -> FrameCommit {
        let end = timeline?.end.nextDown ?? max(0, duration - 0.001)
        return try await thumbnail.seek(to: min(end, max(origin, origin + seconds)))
    }

    func capture(at seconds: Double) async throws -> FrameCommit {
        guard let timeline, let size = decoder.sourceDisplaySize else { throw BackendError.invalidInput }
        var configuration = runtime.configuration
        configuration.audioOutput = "null"
        configuration.audioDevice = nil
        let capture = OptionalMPVSession(configuration: configuration, trustedRuntime: runtime.trustedHandle,
                                         width: Int(size.width), height: Int(size.height))
        defer { capture.close() }
        var frame = try await capture.open(source, timeline: timeline)
        let target = min(timeline.end.nextDown, max(origin, origin + seconds))
        if timeline.frame(at: target) != 0 { frame = try await capture.seek(to: target) }
        return frame
    }

    static func image(_ frame: FrameCommit) -> CGImage? {
        guard let provider = CGDataProvider(data: frame.pixelRGBA as CFData) else { return nil }
        return CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: frame.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    func close() {
        surface.resetTiming()
        decoder.close()
    }
}

@MainActor
struct IntegratedCompatibilitySurface: NSViewRepresentable {
    let playback: IntegratedCompatibilityPlayback
    let displaySize: CGSize?
    let rotationQuarterTurns: Int

    func makeNSView(context: Context) -> Container {
        let view = Container(frame: .zero)
        view.update(playback: playback, displaySize: displaySize, rotation: rotationQuarterTurns)
        return view
    }

    func updateNSView(_ nsView: Container, context: Context) {
        nsView.update(playback: playback, displaySize: displaySize, rotation: rotationQuarterTurns)
    }

    final class Container: NSView {
        private weak var playback: IntegratedCompatibilityPlayback?
        private weak var displayedSurface: ScheduledMetalSurface?
        private var videoSize: CGSize?
        private var rotation = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(playback: IntegratedCompatibilityPlayback, displaySize: CGSize?, rotation: Int) {
            guard self.playback !== playback || videoSize != displaySize || self.rotation != rotation else { return }
            if displayedSurface !== playback.surface {
                displayedSurface?.removeFromSuperview()
                addSubview(playback.surface)
                displayedSurface = playback.surface
            }
            self.playback = playback
            videoSize = displaySize
            self.rotation = rotation
            needsLayout = true
            layoutSubtreeIfNeeded()
        }

        override func setFrameSize(_ newSize: NSSize) {
            let changed = frame.size != newSize
            super.setFrameSize(newSize)
            if changed { needsLayout = true }
        }

        override func layout() {
            super.layout()
            guard let playback, let videoSize, videoSize.width > 0, videoSize.height > 0 else { return }
            let rotated = rotation.isMultiple(of: 2) ? videoSize : CGSize(width: videoSize.height, height: videoSize.width)
            let scale = min(bounds.width / rotated.width, bounds.height / rotated.height)
            guard scale.isFinite, scale > 0 else { return }
            let fittedSize = CGSize(width: rotated.width * scale, height: rotated.height * scale)
            let surface = playback.surface
            let previousSize = surface.bounds.size
            let rotationChanged = surface.videoRotationQuarterTurns != rotation
            surface.setVideoRotation(rotation)
            let fitted = CGRect(x: bounds.midX - fittedSize.width / 2, y: bounds.midY - fittedSize.height / 2,
                                width: fittedSize.width, height: fittedSize.height)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // The layer stays axis-aligned. Rotating its AppKit backing layer
            // around the lower-left anchor can move the drawable offscreen.
            surface.frame = fitted
            CATransaction.commit()
            if (previousSize != fittedSize || rotationChanged), previousSize.width > 0, previousSize.height > 0,
               surface.window != nil, let commit = playback.decoder.captureConfirmedFrame() {
                // Preserve the paused frame across a drawable-size change. A running
                // decoder continues feeding the same surface on its original clock.
                surface.layoutSubtreeIfNeeded()
                _ = surface.present(commit)
            }
        }
    }
}
