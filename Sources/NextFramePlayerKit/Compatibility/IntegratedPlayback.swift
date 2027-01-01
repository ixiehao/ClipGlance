import AppKit
import SwiftUI

/// The optional decoder used by the normal PlaybackSession. It owns the
/// verified runtime for as long as a decoder or its display surface needs it.
@MainActor
final class IntegratedCompatibilityPlayback {
    let runtime: CompatibilityRuntime
    let source: URL
    let timeline: FrameTimeline?
    let decoder: OptionalMPVSession
    let surface = ScheduledMetalSurface(frame: .zero)

    var origin: Double { timeline?.starts[0] ?? 0 }
    var duration: Double { decoder.duration }
    var hasExactTimeline: Bool { timeline != nil }

    init(runtime: CompatibilityRuntime, source: URL, timeline: FrameTimeline?) {
        self.runtime = runtime
        self.source = source
        self.timeline = timeline
        decoder = OptionalMPVSession(configuration: runtime.configuration, trustedRuntime: runtime.trustedHandle,
                                     width: 640, height: 360)
    }

    func open() async throws -> FrameCommit {
        try await decoder.open(source, timeline: timeline)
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
                                           width: 224, height: 126)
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

    func makeNSView(context: Context) -> ScheduledMetalSurface { playback.surface }
    func updateNSView(_ nsView: ScheduledMetalSurface, context: Context) {}
}
