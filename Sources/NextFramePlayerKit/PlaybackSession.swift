import AVFoundation
import Combine
import Foundation
import MediaPlayback

public struct PlaybackMarker: Identifiable, Hashable, Sendable {
    public let id: String
    public let time: Double
    public let label: String

    public init(id: String, time: Double, label: String) {
        self.id = id
        self.time = time
        self.label = label
    }
}

public enum PlaybackState: Equatable {
    case empty, loading, ready, failed(String)
}

public enum ScrubSurface: Equatable {
    case videoWheel, filmstripWheel, timelineWheel, filmstripDrag, timelineDrag

    var isDrag: Bool { self == .filmstripDrag || self == .timelineDrag }
}

public struct PlaybackMoment: Equatable, Sendable {
    public let mediaID: UUID
    public let url: URL
    public let requestedTime: Double?
    public let confirmedTime: Double
}

/// Owns one native playback item. The requested position is published immediately
/// during a gesture; confirmedTime follows the native player's completed seek.
@MainActor
public final class PlaybackSession: ObservableObject {
    public let player = AVPlayer()
    @Published public private(set) var mediaID = UUID()
    @Published public private(set) var url: URL?
    @Published public private(set) var state: PlaybackState = .empty
    /// Display dimensions reported by AVFoundation, including the presentation transform.
    @Published public private(set) var presentationSize: CGSize?
    @Published public private(set) var duration = 0.0
    @Published public private(set) var position = 0.0
    @Published public private(set) var confirmedTime = 0.0
    @Published public private(set) var isPlaying = false
    @Published public private(set) var isSeeking = false
    @Published public private(set) var rate: Float = 1
    @Published public private(set) var volume: Float = 1
    @Published public private(set) var isMuted = false
    @Published public private(set) var notice: String?
    @Published public private(set) var activeScrub: ScrubSurface?
    @Published public private(set) var lastCommit: PlaybackMoment?
    public private(set) var asset: AVURLAsset?
    public let resumesPlaybackAfterScrub: Bool
    public let openTimeout: TimeInterval?

    private var frameDuration = 1.0 / 30
    private var resumeAfterScrub = false
    private var requestedScrubTime: Double?
    private var loadTask: Task<Void, Never>?
    private var loadDeadline: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var seekTask: Task<Void, Never>?
    private var seekID = UUID()
    private var itemObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    private var observers: PlaybackObservations?

    public init(resumesPlaybackAfterScrub: Bool = true, openTimeout: TimeInterval? = 30) {
        self.resumesPlaybackAfterScrub = resumesPlaybackAfterScrub
        self.openTimeout = openTimeout.map { $0.isFinite && $0 > 0 ? $0 : 30 }
        player.actionAtItemEnd = .pause
    }
    public var isReady: Bool { state == .ready }
    public var canStep: Bool { isReady && activeScrub == nil && !isSeeking }
    /// Keep playback presentation stable during a gesture or seek that resumes playing.
    public var hasPlaybackIntent: Bool {
        isPlaying || (activeScrub != nil && resumeAfterScrub && resumesPlaybackAfterScrub) || (isSeeking && pendingPlaybackResume)
    }

    public func open(_ file: URL, at seconds: Double = 0) {
        close()
        guard file.isFileURL else {
            state = .failed("Please open a local video file.")
            return
        }
        url = file.standardizedFileURL
        state = .loading
        let identity = mediaID
        let asset = AVURLAsset(url: file)
        loadTask = Task { [weak self] in
            do {
                let length = try await asset.load(.duration).seconds
                let playable = try await asset.load(.isPlayable)
                let tracks = try await asset.loadTracks(withMediaType: .video)
                guard !Task.isCancelled, let self, self.mediaID == identity else { return }
                guard playable, length.isFinite, length > 0, let track = tracks.first else {
                    self.fail("This video cannot be played by macOS.")
                    return
                }
                let nominalRate = (try? await track.load(.nominalFrameRate)) ?? 0
                guard !Task.isCancelled, self.mediaID == identity else { return }
                self.frameDuration = nominalRate > 0 && nominalRate.isFinite ? 1 / Double(nominalRate) : 1.0 / 30
                self.asset = asset
                self.duration = length
                let item = AVPlayerItem(asset: asset)
                self.player.replaceCurrentItem(with: item)
                self.observe(item, identity: identity, start: seconds)
            } catch {
                guard !Task.isCancelled, let self, self.mediaID == identity else { return }
                self.fail("Unable to open this video.")
            }
        }
        if let openTimeout {
            loadDeadline = Task { [weak self] in
                try? await Task.sleep(for: .seconds(openTimeout))
                guard !Task.isCancelled, let self, self.mediaID == identity, self.state == .loading else { return }
                self.fail("Opening this video timed out.")
            }
        }
    }

    private func observe(_ item: AVPlayerItem, identity: UUID, start: Double) {
        sizeObservation = item.observe(\.presentationSize, options: [.initial, .new]) { [weak self, weak item] _, _ in
            Task { @MainActor [weak self, weak item] in
                guard let self, let item, self.mediaID == identity, self.player.currentItem === item else { return }
                self.updatePresentationSize(item.presentationSize)
            }
        }
        itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self, weak item] _, _ in
            Task { @MainActor [weak self, weak item] in
                guard let self, let item, self.mediaID == identity, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    guard self.state == .loading else { return }
                    self.loadDeadline?.cancel()
                    self.updatePresentationSize(item.presentationSize)
                    self.state = .ready
                    self.attachClock(item, identity: identity)
                    if start > 0 { self.seek(to: start) }
                case .failed:
                    self.fail("This video cannot be played by macOS.")
                case .unknown: break
                @unknown default: break
                }
            }
        }
    }

    private func updatePresentationSize(_ size: CGSize) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              presentationSize != size else { return }
        presentationSize = size
    }

    private func attachClock(_ item: AVPlayerItem, identity: UUID) {
        observers = PlaybackObservations(player: player, item: item, didAdvance: { [weak self] _ in
            Task { @MainActor in
                guard let self, self.mediaID == identity, self.activeScrub == nil, !self.isSeeking,
                      self.state == .ready else { return }
                let seconds = self.player.currentTime().seconds
                guard seconds.isFinite else { return }
                self.confirmedTime = self.bounded(seconds)
                self.position = self.confirmedTime
            }
        }, didEnd: { [weak self] in
            Task { @MainActor in
                guard let self, self.mediaID == identity, self.activeScrub == nil, !self.isSeeking,
                      self.player.currentTime().seconds >= self.duration - self.frameDuration else { return }
                self.isPlaying = false
                self.position = self.duration
                self.confirmedTime = self.bounded(self.player.currentTime().seconds)
            }
        })
    }

    public func close() {
        releaseItem()
        mediaID = UUID()
        url = nil
        duration = 0
        position = 0
        confirmedTime = 0
        lastCommit = nil
        notice = nil
        state = .empty
    }

    private func fail(_ message: String) {
        releaseItem()
        duration = 0
        position = 0
        confirmedTime = 0
        lastCommit = nil
        state = .failed(message)
    }

    private func releaseItem() {
        loadTask?.cancel()
        loadTask = nil
        loadDeadline?.cancel()
        loadDeadline = nil
        cancelTransport()
        itemObservation?.invalidate()
        itemObservation = nil
        sizeObservation?.invalidate()
        sizeObservation = nil
        observers = nil
        player.pause()
        player.cancelPendingPrerolls()
        player.replaceCurrentItem(with: nil)
        asset = nil
        presentationSize = nil
        isPlaying = false
    }

    private func bounded(_ seconds: Double) -> Double { PlaybackTime.bounded(seconds, duration: duration) }

    public func togglePlayback() {
        guard isReady, activeScrub == nil, !isSeeking else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else if position >= duration - frameDuration / 2 {
            seek(to: 0, resumePlayback: true)
        } else {
            startPlayback()
        }
    }

    private func startPlayback() {
        isPlaying = true
        player.playImmediately(atRate: rate)
    }

    public func setRate(_ newRate: Float) {
        guard newRate.isFinite else { return }
        rate = min(2, max(0.5, newRate))
        if isPlaying { player.rate = rate }
    }

    public func setVolume(_ newVolume: Float) {
        guard newVolume.isFinite else { return }
        volume = min(1, max(0, newVolume))
        player.volume = volume
        if volume > 0, isMuted { setMuted(false) }
    }

    public func setMuted(_ muted: Bool) {
        isMuted = muted
        player.isMuted = muted
    }

    public func scrubByWheel(_ delta: Double, surface: ScrubSurface) {
        guard isReady, delta.isFinite, delta != 0, activeScrub == nil || activeScrub == surface else { return }
        scrub(to: position + delta, surface: surface)
    }

    public func scrub(to seconds: Double, surface: ScrubSurface) {
        guard isReady, seconds.isFinite else { return }
        if activeScrub == nil {
            let previous = isPlaying || pendingPlaybackResume
            cancelTransport()
            resumeAfterScrub = previous
            player.pause()
            isPlaying = false
            notice = nil
        }
        activeScrub = surface
        position = bounded(seconds)
        requestedScrubTime = position
        schedulePreview()
    }

    private func schedulePreview() {
        guard previewTask == nil else { return }
        let identity = mediaID
        previewTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 33_000_000)
                guard !Task.isCancelled, let self, self.mediaID == identity, self.activeScrub != nil else { return }
                guard let requested = self.requestedScrubTime else {
                    self.previewTask = nil
                    return
                }
                self.requestedScrubTime = nil
                let success = await PlaybackSeek.to(self.player, seconds: self.visibleTarget(requested), tolerance: 0.12)
                guard !Task.isCancelled, self.mediaID == identity, self.activeScrub != nil else { return }
                if success { self.confirmedTime = self.bounded(self.player.currentTime().seconds) }
                if self.requestedScrubTime == nil {
                    self.previewTask = nil
                    return
                }
            }
        }
    }

    public func finishScrub(_ surface: ScrubSurface) {
        guard activeScrub == surface else { return }
        let resumes = resumeAfterScrub && resumesPlaybackAfterScrub
        seek(to: position, resumePlayback: resumes)
    }

    private var pendingPlaybackResume = false

    public func skip(by seconds: Double) {
        guard isReady, seconds.isFinite else { return }
        seek(to: position + seconds, resumePlayback: isPlaying || pendingPlaybackResume || resumeAfterScrub)
    }

    public func seek(to seconds: Double, resumePlayback: Bool = false) {
        guard isReady, seconds.isFinite else { return }
        cancelTransport()
        player.pause()
        isPlaying = false
        position = bounded(seconds)
        notice = nil
        isSeeking = true
        pendingPlaybackResume = resumePlayback
        let request = seekID
        let identity = mediaID
        let requested = position
        let target = visibleTarget(position)
        seekTask = Task { [weak self] in
            guard let self else { return }
            let completed = await PlaybackSeek.to(self.player, seconds: target)
            guard !Task.isCancelled, self.mediaID == identity, self.seekID == request else { return }
            self.seekTask = nil
            self.isSeeking = false
            self.pendingPlaybackResume = false
            self.confirmedTime = self.bounded(self.player.currentTime().seconds)
            self.position = self.confirmedTime
            if completed {
                if let url = self.url {
                    self.lastCommit = PlaybackMoment(mediaID: identity, url: url, requestedTime: requested, confirmedTime: self.confirmedTime)
                }
                if resumePlayback && target < self.duration - self.frameDuration / 2 { self.startPlayback() }
            } else {
                self.notice = "Could not reach the requested time."
            }
        }
    }

    private func visibleTarget(_ requested: Double) -> Double {
        requested >= duration ? max(0, duration - frameDuration / 2) : bounded(requested)
    }

    public func step(by count: Int) {
        guard canStep, count != 0, let item = player.currentItem else { return }
        let previous = item.currentTime().seconds
        guard previous.isFinite else { return }
        if (count < 0 && previous <= 0.000_001) || (count > 0 && previous >= duration - frameDuration / 2) { return }
        cancelTransport()
        player.pause()
        isPlaying = false
        guard count > 0 ? item.canStepForward : item.canStepBackward else {
            notice = "Frame stepping is unavailable for this video."
            return
        }
        notice = nil
        isSeeking = true
        let identity = mediaID
        let request = seekID
        item.step(byCount: count)
        seekTask = Task { [weak self, weak item] in
            var observedTime: Double?
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 25_000_000)
                guard !Task.isCancelled, let self, let item, self.mediaID == identity,
                      self.seekID == request, self.player.currentItem === item else { return }
                let current = item.currentTime().seconds
                if current.isFinite, abs(current - previous) > 0.000_001 {
                    observedTime = current
                    break
                }
            }
            guard !Task.isCancelled, let self, self.mediaID == identity, self.seekID == request else { return }
            self.completeFrameStep(observedTime)
        }
    }

    func completeFrameStep(_ observedTime: Double?) {
        isSeeking = false
        seekTask = nil
        guard let observedTime, observedTime.isFinite else {
            notice = "Could not confirm the frame step."
            return
        }
        confirmedTime = bounded(observedTime)
        position = confirmedTime
        if let url {
            lastCommit = PlaybackMoment(mediaID: mediaID, url: url, requestedTime: nil, confirmedTime: confirmedTime)
        }
    }

    private func cancelTransport() {
        seekID = UUID()
        seekTask?.cancel()
        seekTask = nil
        previewTask?.cancel()
        previewTask = nil
        player.currentItem?.cancelPendingSeeks()
        requestedScrubTime = nil
        activeScrub = nil
        resumeAfterScrub = false
        pendingPlaybackResume = false
        isSeeking = false
    }
}

private final class PlaybackObservations {
    private let player: AVPlayer
    private let time: Any
    private let end: NSObjectProtocol

    init(player: AVPlayer, item: AVPlayerItem, didAdvance: @escaping @Sendable (Double) -> Void,
         didEnd: @escaping @Sendable () -> Void) {
        self.player = player
        time = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.10, preferredTimescale: 600), queue: .main) {
            didAdvance($0.seconds)
        }
        end = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { _ in didEnd() }
    }

    deinit {
        player.removeTimeObserver(time)
        NotificationCenter.default.removeObserver(end)
    }
}

public enum PlayerTime {
    public static func code(_ seconds: Double) -> String { PlaybackTime.timecode(seconds) }

    public static func time(at x: Double, width: Double, duration: Double) -> Double {
        guard x.isFinite, width.isFinite, width > 0 else { return 0 }
        return PlaybackTime.bounded(x / width * duration, duration: duration)
    }
}
