import Foundation
import CoreGraphics
import NextFramePlayerCompatibilityCore

public enum BackendError: Error, Equatable { case unavailable, invalidTimeline, invalidInput, notReady, superseded, engine, timedOut, unconfirmedFrame }

/// Controlled error for trusted-runtime verification failures. The message is
/// the deterministic rejection token produced by the C verifier.
public struct TrustedRuntimeError: Error, Equatable, CustomStringConvertible {
    public let code: String
    public init(code: String) { self.code = code }
    public var description: String { "Compatibility runtime unavailable: \(code)" }
}

/// Source-clock frame boundaries, supplied by a read-only probe. Unknown or
/// indistinguishable timestamps disable the exact-frame path.
public struct FrameTimeline: Sendable {
    public let starts: [Double]
    public let end: Double
    public init(ticks: [Int64?], numerator: Int64, denominator: Int64, end: Double) throws {
        guard numerator > 0, denominator > 0, !ticks.isEmpty, end.isFinite else { throw BackendError.invalidTimeline }
        var values: [Double] = []
        for tick in ticks {
            guard let tick else { throw BackendError.invalidTimeline }
            let value = Double(tick) * Double(numerator) / Double(denominator)
            guard value.isFinite, values.last.map({ value > $0 }) ?? true else { throw BackendError.invalidTimeline }
            values.append(value)
        }
        guard let last = values.last, end > last else { throw BackendError.invalidTimeline }
        starts = values; self.end = end
    }
    public func frame(at time: Double) -> Int? {
        guard time.isFinite, time >= starts[0], time < end else { return nil }
        var lower = 0, upper = starts.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if starts[mid] <= time { lower = mid + 1 } else { upper = mid }
        }
        return lower - 1
    }
    fileprivate func halfFrameTolerance(_ index: Int) -> Double {
        ((index+1 < starts.count ? starts[index+1] : end) - starts[index]) / 2
    }
}
public struct BackendConfiguration: Sendable {
    public let library: URL
    public var hardware = "videotoolbox-copy"
    public var audioOutput = "null"
    public var audioDevice: String? = nil
    public var initialAudioTrack: String? = nil
    /// A separately measured per-output calibration, zero by default.
    public var audioDelay: Double = 0
    public init(library: URL) { self.library = library }
}
public struct FrameCommit: Sendable {
    public let source: URL
    public let frameIndex: Int
    public let confirmedSourceTime: Double
    public let engineTime: Double
    public let width: Int
    public let height: Int
    public let pixelRGBA: Data
    public let generation: UInt64
}

/// Independent G0 optional playback session. Its core is created only when this
/// backend is selected. Native AVPlayer-based code can continue independently.
@MainActor public final class OptionalMPVSession {
    public private(set) var commit: FrameCommit?
    public private(set) var selectedAudioTrack: String?
    public private(set) var source: URL?
    public private(set) var hardwareDecoder: String?
    public private(set) var isPlaying = false
    public private(set) var duration = 0.0

    public var hasExactTimeline: Bool { timeline != nil }
    var sourceDisplaySize: CGSize? {
        guard let width = try? number("dwidth"), let height = try? number("dheight"),
              width >= 1, height >= 1, width <= 8192, height <= 8192 else { return nil }
        return CGSize(width: width, height: height)
    }
    /// Engine telemetry only, distinct from measured output synchronization.
    public private(set) var internalAVSyncMilliseconds: Double?
    private var hasUncommittedPlayback = false
    private let configuration: BackendConfiguration
    private final class Engine {
        let pointer: OpaquePointer
        init(_ pointer: OpaquePointer) { self.pointer = pointer }
        deinit { nfp_mpv_destroy(pointer) }
    }
    private var engine: Engine?
    private var core: OpaquePointer? { engine?.pointer }
    private(set) var timeline: FrameTimeline?
    private var origin = 0.0
    private var generation: UInt64 = 0
    private let maximumWidth: Int, maximumHeight: Int
    private let fitsDisplayAspect: Bool
    private var width: Int, height: Int
    private let trustedRuntime: OpaquePointer?
    /// The libmpv preview session is created only through a verified trusted
    /// runtime snapshot; there is no environment-selected library fallback.
    public convenience init(configuration: BackendConfiguration, trustedRuntime: OpaquePointer? = nil, width: Int = 320, height: Int = 180) {
        self.init(configuration: configuration, trustedRuntime: trustedRuntime, width: width, height: height, fitsDisplayAspect: false)
    }

    init(configuration: BackendConfiguration, trustedRuntime: OpaquePointer?, width: Int, height: Int, fitsDisplayAspect: Bool) {
        self.configuration = configuration; self.trustedRuntime = trustedRuntime
        self.maximumWidth = width; self.maximumHeight = height
        self.width = width; self.height = height; self.fitsDisplayAspect = fitsDisplayAspect
    }
    public func close() {
        generation &+= 1
        engine = nil; source = nil; timeline = nil; duration = 0; commit = nil; hardwareDecoder = nil; selectedAudioTrack = nil; isPlaying = false; hasUncommittedPlayback = false; internalAVSyncMilliseconds = nil
        width = maximumWidth; height = maximumHeight
    }
    private func requireCore() throws -> OpaquePointer { guard let core else { throw BackendError.notReady }; return core }
    private func command(_ a: String, _ b: String? = nil, _ c: String? = nil) throws {
        guard nfp_mpv_command(try requireCore(), a, b, c) >= 0 else { throw BackendError.engine }
    }
    private func number(_ key: String) throws -> Double {
        var value: Double = 0
        guard nfp_mpv_number(try requireCore(), key, &value) >= 0, value.isFinite else { throw BackendError.engine }
        return value
    }
    private func string(_ key: String) -> String? {
        guard let core else { return nil }
        var buffer = [CChar](repeating: 0, count: 512)
        guard nfp_mpv_string(core, key, &buffer, buffer.count) >= 0 else { return nil }
        return String(cString: buffer)
    }
    private func awaitFrame(token: UInt64) async throws -> (Double, Data) {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        var restart = false, rendered = false
        while ContinuousClock.now < deadline {
            guard token == generation, !Task.isCancelled else { throw BackendError.superseded }
            let core = try requireCore(); var r: Int32 = 0, e: Int32 = 0
            let result = nfp_mpv_pump(core, &r, &e)
            guard result >= 0 else { throw BackendError.engine }
            restart = restart || r != 0; rendered = rendered || result > 0
            if restart && rendered, let pixels = nfp_mpv_pixels(core) {
                return (try number("time-pos"), Data(bytes: pixels, count: width * height * 4))
            }
            if e != 0 && !rendered { throw BackendError.engine }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw BackendError.timedOut
    }
    @discardableResult public func open(_ url: URL, timeline: FrameTimeline) async throws -> FrameCommit {
        try await open(url, timeline: Optional(timeline))
    }
    @discardableResult func open(_ url: URL, timeline: FrameTimeline?) async throws -> FrameCommit {
        try await open(url, timeline: timeline, ffprobe: nil)
    }
    @discardableResult func open(_ url: URL, probingTimelineWith ffprobe: URL) async throws -> FrameCommit {
        try await open(url, timeline: nil, ffprobe: ffprobe)
    }
    private nonisolated static func probeTimeline(_ url: URL, ffprobe: URL?) async -> FrameTimeline? {
        guard let ffprobe else { return nil }
        // Missing or irregular source timestamps disable exact stepping, not playback.
        return try? await SourceTimelineProbe.read(url, ffprobe: ffprobe)
    }
    private func open(_ url: URL, timeline: FrameTimeline?, ffprobe: URL?) async throws -> FrameCommit {
        guard url.isFileURL, FileManager.default.isReadableFile(atPath: url.path),
              (1...8192).contains(maximumWidth), (1...8192).contains(maximumHeight), let w = Int32(exactly: maximumWidth), let h = Int32(exactly: maximumHeight),
              configuration.audioDelay.isFinite, abs(configuration.audioDelay) <= 1 else { throw BackendError.invalidInput }
        try Task.checkCancellation()
        // The paused first frame and the complete source timeline can be prepared
        // independently. Publish a commit only after both are available.
        async let probedTimeline = Self.probeTimeline(url, ffprobe: ffprobe)
        guard let trustedRuntime,
              let handle = nfp_mpv_create_trusted(trustedRuntime, configuration.audioOutput, configuration.audioDevice, configuration.hardware, configuration.initialAudioTrack, configuration.audioDelay, w, h) else { throw BackendError.unavailable }
        close()
        engine = Engine(handle); source = url; self.timeline = timeline; let token = generation
        do {
            try command("loadfile", url.path)
            let (actual, firstPixels) = try await awaitFrame(token: token)
            var pixels = firstPixels
            if fitsDisplayAspect, let size = sourceDisplaySize {
                let scale = min(CGFloat(maximumWidth) / size.width, CGFloat(maximumHeight) / size.height)
                let fittedWidth = max(1, Int((size.width * scale).rounded()))
                let fittedHeight = max(1, Int((size.height * scale).rounded()))
                if fittedWidth != width || fittedHeight != height {
                    let core = try requireCore()
                    guard nfp_mpv_resize(core, Int32(fittedWidth), Int32(fittedHeight)) == 0,
                          let fittedPixels = nfp_mpv_pixels(core) else { throw BackendError.engine }
                    width = fittedWidth; height = fittedHeight
                    pixels = Data(bytes: fittedPixels, count: width * height * 4)
                }
            }
            if ffprobe != nil {
                let result = await probedTimeline
                guard token == generation, !Task.isCancelled else { throw BackendError.superseded }
                self.timeline = result
            }
            let timeline = self.timeline
            origin = timeline.map { $0.starts[0] - actual } ?? 0
            duration = try timeline.map { $0.end - $0.starts[0] } ?? number("duration")
            guard duration.isFinite, duration > 0 else { throw BackendError.invalidInput }
            hardwareDecoder = string("hwdec-current"); selectedAudioTrack = string("aid")
            let result = FrameCommit(source: url, frameIndex: timeline == nil ? -1 : 0,
                                     confirmedSourceTime: timeline?.starts[0] ?? actual, engineTime: actual,
                                     width: width, height: height, pixelRGBA: pixels, generation: token)
            commit = result; hasUncommittedPlayback = false; return result
        } catch { if token == generation { close() }; throw error }
    }
    @discardableResult public func seek(to sourceTime: Double) async throws -> FrameCommit {
        guard let source, sourceTime.isFinite else { throw BackendError.invalidInput }
        let index: Int
        let target: Double
        if let timeline {
            guard let frame = timeline.frame(at: sourceTime) else { throw BackendError.invalidInput }
            index = frame
            target = timeline.starts[frame] - origin
        } else {
            index = -1
            target = min(max(0, sourceTime), max(0, duration - 0.001))
        }
        generation &+= 1; let token = generation; isPlaying = false; hasUncommittedPlayback = true
        try command("set", "pause", "yes")
        try command("seek", String(format: "%.17g", locale: Locale(identifier: "en_US_POSIX"), target), "absolute+exact")
        let (actual, pixels) = try await awaitFrame(token: token)
        if let timeline, abs(actual-target) >= timeline.halfFrameTolerance(index) { throw BackendError.unconfirmedFrame }
        let result = FrameCommit(source: source, frameIndex: index, confirmedSourceTime: timeline.map { $0.starts[index] } ?? actual, engineTime: actual, width: width, height: height, pixelRGBA: pixels, generation: token)
        commit = result; hasUncommittedPlayback = false; hardwareDecoder = string("hwdec-current"); return result
    }
    @discardableResult public func step(_ direction: Int) async throws -> FrameCommit {
        guard !hasUncommittedPlayback, let timeline, let commit, direction == -1 || direction == 1 else { throw BackendError.invalidInput }
        let next = commit.frameIndex + direction
        guard timeline.starts.indices.contains(next) else { throw BackendError.invalidInput }
        return try await seek(to: timeline.starts[next])
    }
    public func sourceAudioTrackOrdinal() throws -> Int {
        guard let selectedAudioTrack else{throw BackendError.invalidInput}
        let count=try number("track-list/count")
        guard count>=0,count<=1024,count.rounded()==count else{throw BackendError.engine}
        let sourceIDs=(0..<Int(count)).compactMap { index -> String? in
            guard string("track-list/\(index)/type")=="audio",
                  string("track-list/\(index)/external") != "yes" else{return nil}
            return string("track-list/\(index)/id")
        }
        guard let index=sourceIDs.firstIndex(of:selectedAudioTrack) else{throw BackendError.invalidInput}
        return index
    }
    @discardableResult public func selectAudioTrack(_ id: String) async throws -> FrameCommit {
        guard commit != nil, Int(id).map({ $0 > 0 }) == true else { throw BackendError.invalidInput }
        let trackCount = try number("track-list/count")
        guard trackCount >= 0, trackCount <= 1024, trackCount.rounded() == trackCount else { throw BackendError.engine }
        let audioIDs = (0..<Int(trackCount)).compactMap { index in
            string("track-list/\(index)/type") == "audio" ? string("track-list/\(index)/id") : nil
        }
        guard audioIDs.contains(id) else { throw BackendError.invalidInput }
        let anchor: FrameCommit
        if hasUncommittedPlayback { anchor = try await pauseAndConfirm() }
        else { guard let commit else { throw BackendError.notReady }; anchor = commit }
        try command("set", "pause", "yes"); isPlaying = false
        try command("set", "aid", id)
        let result = try await seek(to: anchor.confirmedSourceTime)
        guard string("aid") == id else { throw BackendError.engine }
        selectedAudioTrack = id; return result
    }
    public func setVolume(_ volume: Float, muted: Bool) throws {
        try command("set", "volume", String(Double(volume) * 100))
        try command("set", "mute", muted ? "yes" : "no")
    }

    public func setRate(_ rate: Float) throws {
        try command("set", "speed", String(rate))
    }

    func subtitleTracks() -> [SubtitleTrack] {
        guard let count = try? number("track-list/count"), count >= 0, count <= 1024 else { return [] }
        return (0..<Int(count)).compactMap { index in
            guard string("track-list/\(index)/type") == "sub",
                  let raw = string("track-list/\(index)/id"), let id = Int(raw) else { return nil }
            let title = string("track-list/\(index)/title") ?? string("track-list/\(index)/lang") ?? "Subtitle \(id)"
            return SubtitleTrack(id: id, title: title)
        }
    }

    func setSubtitleTrack(_ id: Int?) throws {
        try command("set", "sid", id.map(String.init) ?? "no")
        try command("set", "sub-visibility", id == nil ? "no" : "yes")
    }

    public func audioTracks() -> [AudioTrack] {
        guard let count = try? number("track-list/count"), count >= 0, count <= 1024 else { return [] }
        return (0..<Int(count)).compactMap { index in
            guard string("track-list/\(index)/type") == "audio",
                  let raw = string("track-list/\(index)/id"), let id = Int(raw) else { return nil }
            let title = string("track-list/\(index)/title") ?? string("track-list/\(index)/lang") ?? "Audio \(id)"
            return AudioTrack(id: id, title: title)
        }
    }

    public func pause() throws { try command("set", "pause", "yes"); isPlaying = false }
    @discardableResult public func pauseAndConfirm() async throws -> FrameCommit {
        try pause()
        if !hasUncommittedPlayback, let commit { return commit }
        let time = try number("time-pos") + origin
        guard let timeline, let lastFrame = timeline.starts.last else { return try await seek(to: time) }
        guard time.isFinite else { throw BackendError.invalidInput }
        // The observed playback clock can reach the exclusive media end.
        // A pause must confirm the actual last frame, not seek outside the timeline.
        let target = min(lastFrame, max(timeline.starts[0], time))
        return try await seek(to: target)
    }
    public func startPlayback() throws {
        guard commit != nil else { throw BackendError.notReady }
        try command("set", "pause", "no"); isPlaying = true; hasUncommittedPlayback = true
    }
    private func sampleInternalAVSync() {
        internalAVSyncMilliseconds = (try? number("avsync")).map { $0 * 1000 }
    }
    /// Host render loop pumps the active session. Playback position during
    /// continuous playback is observational; exact commits require seek confirmation.
    public func pumpPlayback() throws -> Double? {
        guard isPlaying else { return nil }
        let core = try requireCore(); var restart: Int32 = 0, ended: Int32 = 0
        guard nfp_mpv_pump(core, &restart, &ended) >= 0 else { throw BackendError.engine }
        if ended != 0 { isPlaying = false }
        sampleInternalAVSync()
        return try number("time-pos") + origin
    }
    public func pumpPlaybackFrame(scheduled: Bool = false) throws -> PlaybackObservation? {
        guard isPlaying, let source else { return nil }
        let core = try requireCore(); var restart: Int32 = 0, ended: Int32 = 0
        var target: UInt64 = 0
        let rendered = scheduled ? nfp_mpv_pump_scheduled(core, &restart, &ended, &target) : nfp_mpv_pump(core, &restart, &ended)
        guard rendered >= 0 else { throw BackendError.engine }
        if ended != 0 { isPlaying = false }
        sampleInternalAVSync()
        guard rendered > 0, let pixels = nfp_mpv_pixels(core) else { return nil }
        return PlaybackObservation(source: source, sourceTime: try number("time-pos") + origin,
                                   width: width, height: height, pixels: Data(bytes: pixels, count: width*height*4), generation: generation, targetHostTime: target > 0 ? Double(target)/1e9 : nil)
    }
    public func captureConfirmedFrame() -> FrameCommit? { hasUncommittedPlayback ? nil : commit }
}
