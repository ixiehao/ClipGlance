import AppKit
import CoreGraphics
import Foundation

public struct PlaybackObservation: Sendable {
    public let source: URL
    public let sourceTime: Double
    public let width: Int
    public let height: Int
    public let pixels: Data
    public let generation: UInt64
    public let targetHostTime: Double?
}

private func image(width: Int, height: Int, pixels: Data) -> CGImage? {
    guard (1...8192).contains(width), (1...8192).contains(height), pixels.count == width*height*4,
          let provider = CGDataProvider(data: pixels as CFData) else { return nil }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width*4, space: CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}
public extension HostFrameSelection {
    func makeImage() -> CGImage? { image(width: width, height: height, pixels: pixels) }
}
public extension FrameCommit {
    func makeImage() -> CGImage? { image(width: width, height: height, pixels: pixelRGBA) }
}

/// Standalone surface for a host to adopt when selecting the optional backend.
/// The app still controls layout, controls, and the transport event loop.
@MainActor public final class OptionalMPVSurface: NSView {
    public private(set) var presentedGeneration: UInt64?
    public private(set) var presentedSource: URL?
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect); configureLayer()
    }
    public required init?(coder: NSCoder) {
        super.init(coder: coder); configureLayer()
    }
    private func configureLayer() {
        wantsLayer = true; layer?.backgroundColor = NSColor.black.cgColor; layer?.contentsGravity = .resizeAspect
    }
    public func present(_ commit: FrameCommit) {
        layer?.contents = commit.makeImage(); presentedGeneration = commit.generation; presentedSource = commit.source
    }
    public func present(_ observation: PlaybackObservation) {
        layer?.contents = image(width: observation.width, height: observation.height, pixels: observation.pixels)
        presentedGeneration = observation.generation; presentedSource = observation.source
    }
    public func clear() { layer?.contents = nil; presentedGeneration = nil; presentedSource = nil }
}
