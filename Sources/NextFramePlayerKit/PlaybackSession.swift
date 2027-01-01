import AVFoundation
import Combine
import Foundation
import NextFrameMediaPlayback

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

/// One-shot natural completion of the current item. Manual seeks, frame steps and
/// scrubbing never produce this event; `mediaID` binds it to the item that ended.
/// `eventID` and `transportGeneration` let a host reject a queued event after a
/// newer user transport request or a duplicate end notification. A playback run
/// started through an external native transport (such as Picture in Picture) opens
/// the same run identity and publishes the same single event; a newer native seek
/// or explicit pause retires it.
public struct PlaybackCompletion: Equatable, Sendable {
    public let mediaID: UUID
    public let url: URL
    /// Identity of this single natural end event.
    public let eventID: UUID
    /// Latest transport request generation when the natural end was observed.
    public let transportGeneration: UInt64
}

/// An A–B interval on the media timeline. It stays as a user setting even while
/// the loop is temporarily inactive (paused, out of range or in Picture in Picture).
public struct PlaybackRange: Equatable, Sendable {
    public let start: Double
    public let end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    public var duration: Double { max(0, end - start) }

    public func contains(_ time: Double, tolerance: Double = 0.0005) -> Bool {
        time.isFinite && time >= start - tolerance && time <= end + tolerance
    }
}

public struct SubtitleTrack: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
}

public struct AudioTrack: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
}

public enum SubtitleSelection: Equatable, Sendable {
    case off, embedded(Int), external
}

/// Owns one native playback item. The requested position is published immediately
/// during a gesture; confirmedTime follows the native player's completed seek.
@MainActor
public final class PlaybackSession: ObservableObject {
    public let player = AVPlayer()
    /// Hosts may provide an installed engine (and obtain consent for an on-demand
    /// installation). Native playback remains first; a nil provider preserves
    /// the original AVFoundation-only behavior for existing embedded hosts.
    public var compatibilityRuntimeProvider: (() async -> CompatibilityRuntime?)?
    @Published public private(set) var usesCompatibilityDecoder = false
    private(set) var compatibilityPlayback: IntegratedCompatibilityPlayback?
    private var compatibilityPlayTask: Task<Void, Never>?
    @Published public private(set) var mediaID = UUID()
    @Published public private(set) var url: URL?
    @Published public private(set) var state: PlaybackState = .empty
    /// Display dimensions reported by AVFoundation, including the presentation transform.
    @Published public private(set) var presentationSize: CGSize?
    @Published public private(set) var rotationQuarterTurns = 0
    @Published public private(set) var audioTracks: [AudioTrack] = []
    @Published public private(set) var selectedAudioTrackID: Int?
    @Published public private(set) var subtitleTracks: [SubtitleTrack] = []
    @Published public private(set) var subtitleSelection: SubtitleSelection = .off
    @Published public private(set) var externalSubtitleURL: URL?
    @Published public private(set) var subtitleDelay = 0.0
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
    /// Published once when playback reaches the natural end of the current item.
    /// The host decides what to do next; the session itself never auto-advances.
    @Published public private(set) var completion: PlaybackCompletion?
    /// Pending A/B points on the confirmed media timeline. Markers appear only
    /// once both points form a valid interval.
    @Published public private(set) var rangeStart: Double?
    @Published public private(set) var rangeEnd: Double?
    @Published public private(set) var isRangeLoopActive = false
    /// Number of completed, confirmed returns to point A. Used by native probes.
    public private(set) var completedRangeLoops = 0
    /// Internal diagnostics for the A–B loop probe; the last 64 landings only.
    struct RangeLoopSample: Equatable {
        let range: PlaybackRange
        let rate: Float
        let triggerTime: Double
        let landedTime: Double
    }
    private(set) var rangeLoopSamples: [RangeLoopSample] = []
    public private(set) var asset: AVURLAsset?
    public let resumesPlaybackAfterScrub: Bool
    public let openTimeout: TimeInterval?
    /// Hosts with their own preview layer may opt out of automatically matching
    /// sidecar subtitles while keeping explicit subtitle selection available.
    public let automaticallyLoadsExternalSubtitles: Bool

    private var frameDuration = 1.0 / 30
    private var rangeBoundaryObserver: Any?
    private var rangeClock: Any?
    private var rangeLoopInFlight = false
    private var rangeLoopSuppressed = false
    private var rangeLoopSuppressedMediaID: UUID?
    private var rangeLoopResumeAfterSuppression = false
    private var completionArmed = false
    private var transportGeneration: UInt64 = 0
    private var resumeAfterScrub = false
    private var requestedScrubTime: Double?
    private var loadTask: Task<Void, Never>?
    private var loadDeadline: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var seekTask: Task<PlaybackMoment?, Never>?
    private var pendingStep: (item: AVPlayerItem, origin: Double, forward: Bool, output: AVPlayerItemVideoOutput?)?
    private var seekID = UUID()
    private var itemObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    private var observers: PlaybackObservations?
    private var audioGroup: AVMediaSelectionGroup?
    private var audioTrackTask: Task<Void, Never>?
    private var externalTransportActive = false
    private var externalRateObservation: NSKeyValueObservation?
    private var externalStatusObservation: NSKeyValueObservation?
    private var subtitleGroup: AVMediaSelectionGroup?
    private var subtitleDocument: SubtitleDocument?
    private var subtitleTrackTask: Task<Void, Never>?
    private var subtitleFileTask: Task<Void, Never>?
    private var subtitleRequest = UUID()
    private var explicitSubtitleChoice = false

    public init(resumesPlaybackAfterScrub: Bool = true, openTimeout: TimeInterval? = 30,
                automaticallyLoadsExternalSubtitles: Bool = true) {
        self.resumesPlaybackAfterScrub = resumesPlaybackAfterScrub
        self.openTimeout = openTimeout.map { $0.isFinite && $0 > 0 ? $0 : 30 }
        self.automaticallyLoadsExternalSubtitles = automaticallyLoadsExternalSubtitles
        player.actionAtItemEnd = .pause
    }
    public var isReady: Bool { state == .ready }
    public var canStep: Bool { isReady && activeScrub == nil && !isSeeking && (compatibilityPlayback?.hasExactTimeline ?? true) }
    public var frameDurationSeconds: Double { frameDuration }
    public var playbackRange: PlaybackRange? {
        guard let start = rangeStart, let end = rangeEnd, end > start else { return nil }
        return PlaybackRange(start: start, end: end)
    }
    /// True while an external transport such as Picture in Picture owns playback;
    /// range looping is suspended and cannot be activated until it ends.
    public var isRangeLoopSuppressed: Bool { rangeLoopSuppressed }

    /// True only while `completion` is still the session's latest unconsumed
    /// natural end for the current media, item and transport request. Any newer
    /// seek, step, scrub, pause, restart, range replay or file switch invalidates it,
    /// including a native seek, play or pause issued through an external transport.
    public func isValidCompletion(_ completion: PlaybackCompletion) -> Bool {
        completion == self.completion
            && completion.mediaID == mediaID
            && completion.transportGeneration == transportGeneration
            && url?.standardizedFileURL == completion.url.standardizedFileURL
            && isReady
            && (player.currentItem != nil || compatibilityPlayback != nil)
    }
    public var displaySize: CGSize? {
        guard let size = presentationSize else { return nil }
        return rotationQuarterTurns.isMultiple(of: 2) ? size : CGSize(width: size.height, height: size.width)
    }
    public var externalSubtitleText: String? {
        subtitleSelection == .external ? subtitleDocument?.text(at: confirmedTime - subtitleDelay) : nil
    }

    public func rotateVideo(by turns: Int) {
        guard isReady else { return }
        rotationQuarterTurns = (rotationQuarterTurns + turns % 4 + 4) % 4
    }

    public func resetVideoRotation() { rotationQuarterTurns = 0 }
    /// Keep playback presentation stable during a gesture or seek that resumes playing.
    public var hasPlaybackIntent: Bool {
        isPlaying || (activeScrub != nil && resumeAfterScrub && resumesPlaybackAfterScrub) || (isSeeking && pendingPlaybackResume)
    }

    public func open(_ file: URL, at seconds: Double = 0) {
        open(file, at: seconds, expectedResumeDuration: nil, autoplay: false)
    }

    public func open(_ file: URL, at seconds: Double, expectedResumeDuration: Double?) {
        open(file, at: seconds, expectedResumeDuration: expectedResumeDuration, autoplay: false)
    }

    /// `autoplay` is opt-in so embedded hosts keep the pause-after-open default.
    public func open(_ file: URL, at seconds: Double, expectedResumeDuration: Double?, autoplay: Bool) {
        close()
        guard file.isFileURL else {
            state = .failed("Please open a local video file.")
            return
        }
        url = file.standardizedFileURL
        state = .loading
        let identity = mediaID
        // AVFoundation can report transport streams as playable while its
        // normalized timestamps disagree with the source video frame clock.
        // The optional engine uses the original frame timeline for these containers.
        if compatibilityRuntimeProvider != nil, ["ts", "mts", "m2ts"].contains(file.pathExtension.lowercased()) {
            nativeFailed("Unable to open this video.", file: file, start: seconds,
                         expectedDuration: expectedResumeDuration, autoplay: autoplay)
            return
        }
        let asset = AVURLAsset(url: file)
        loadTask = Task { [weak self] in
            do {
                let (duration, playable) = try await asset.load(.duration, .isPlayable)
                try Task.checkCancellation()
                let length = duration.seconds
                let tracks = try await asset.loadTracks(withMediaType: .video)
                guard !Task.isCancelled, let self, self.mediaID == identity else { return }
                guard playable, length.isFinite, length > 0, let track = tracks.first else {
                    self.nativeFailed("This video cannot be played by macOS.", file: file, start: seconds, expectedDuration: expectedResumeDuration, autoplay: autoplay)
                    return
                }
                let nominalRate = (try? await track.load(.nominalFrameRate)) ?? 0
                // A playable item can still have no decodable picture (for
                // example AVI/MJPEG on newer macOS). Standalone playback needs
                // a real frame for both displaying video and building the filmstrip.
                if self.compatibilityRuntimeProvider != nil {
                    let trackRange = try await track.load(.timeRange)
                    let target = trackRange.start.isNumeric ? trackRange.start : .zero
                    try await Self.verifyNativeImageDecodes(asset, at: target)
                }
                guard !Task.isCancelled, self.mediaID == identity else { return }
                self.frameDuration = nominalRate > 0 && nominalRate.isFinite ? 1 / Double(nominalRate) : 1.0 / 30
                self.asset = asset
                self.duration = length
                let item = AVPlayerItem(asset: asset)
                self.player.replaceCurrentItem(with: item)
                let start: Double
                if let expectedResumeDuration,
                   (!expectedResumeDuration.isFinite || abs(length - expectedResumeDuration) > 0.1 || seconds >= length) {
                    start = 0
                } else { start = seconds }
                self.observe(item, identity: identity, start: start, autoplay: autoplay)
            } catch {
                guard !Task.isCancelled, let self, self.mediaID == identity else { return }
                self.nativeFailed("Unable to open this video.", file: file, start: seconds, expectedDuration: expectedResumeDuration, autoplay: autoplay)
            }
        }
        if let openTimeout {
            loadDeadline = Task { [weak self] in
                try? await Task.sleep(for: .seconds(openTimeout))
                guard !Task.isCancelled, let self, self.mediaID == identity, self.state == .loading else { return }
                self.nativeFailed("Opening this video timed out.", file: file, start: seconds, expectedDuration: expectedResumeDuration, autoplay: autoplay)
            }
        }
    }

    private func observe(_ item: AVPlayerItem, identity: UUID, start: Double, autoplay: Bool) {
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
                    self.loadAudioTracks(for: item, identity: identity)
                    self.loadSubtitleTracks(for: item, identity: identity)
                    if start > 0 { self.seek(to: start, resumePlayback: autoplay) }
                    else if autoplay { self.startPlayback() }
                case .failed:
                    guard let file = self.url else { return }
                    self.nativeFailed("This video cannot be played by macOS.", file: file,
                                      start: self.isReady ? self.confirmedTime : start, expectedDuration: nil,
                                      autoplay: self.isPlaying || autoplay)
                case .unknown: break
                @unknown default: break
                }
            }
        }
    }

    private func nativeFailed(_ message: String, file: URL, start: Double, expectedDuration: Double?, autoplay: Bool) {
        guard let provider = compatibilityRuntimeProvider, FileManager.default.isReadableFile(atPath: file.path) else {
            fail(message)
            return
        }
        releaseItem()
        duration = 0
        position = 0
        confirmedTime = 0
        lastCommit = nil
        state = .loading
        let identity = mediaID
        loadTask = Task { [weak self] in
            guard let runtime = await provider(), runtime.trustedAvailable,
                  !Task.isCancelled, let self, self.mediaID == identity else {
                if let self, !Task.isCancelled, self.mediaID == identity { self.fail(message) }
                return
            }
            do {
                // Irregular or missing source timestamps must not prevent normal
                // playback. They only disable the exact-frame path.
                let timeline = try? await SourceTimelineProbe.read(file, ffprobe: runtime.ffprobe)
                try Task.checkCancellation()
                guard self.mediaID == identity else { return }
                let playback = IntegratedCompatibilityPlayback(runtime: runtime, source: file, timeline: timeline)
                var commit = try await playback.open()
                guard !Task.isCancelled, self.mediaID == identity else { playback.close(); return }
                let length = playback.duration
                if start > 0, start < length,
                   expectedDuration.map({ $0.isFinite && abs($0 - length) <= 0.1 }) ?? true {
                    commit = try await playback.seek(relative: start)
                }
                guard !Task.isCancelled, self.mediaID == identity else { playback.close(); return }
                self.compatibilityPlayback = playback
                self.usesCompatibilityDecoder = true
                self.duration = length
                self.presentationSize = playback.decoder.sourceDisplaySize ?? CGSize(width: commit.width, height: commit.height)
                if let timeline, timeline.starts.count > 1 { self.frameDuration = timeline.starts[1] - timeline.starts[0] }
                else { self.frameDuration = 1 / 30 }
                self.audioTracks = playback.decoder.audioTracks()
                self.subtitleTracks = playback.decoder.subtitleTracks()
                self.selectedAudioTrackID = playback.decoder.selectedAudioTrack.flatMap(Int.init)
                try? playback.decoder.setVolume(self.volume, muted: self.isMuted)
                try? playback.decoder.setRate(self.rate)
                self.acceptCompatibility(commit, requested: nil)
                self.state = .ready
                if self.automaticallyLoadsExternalSubtitles,
                   let sidecar = SubtitleDocument.extensions.map({ file.deletingPathExtension().appendingPathExtension($0) }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                    self.loadExternalSubtitle(sidecar, explicit: false)
                }
                if autoplay { self.startPlayback() }
            } catch {
                guard !Task.isCancelled, self.mediaID == identity else { return }
                self.fail("Unable to open this video.")
            }
        }
    }

    private func acceptCompatibility(_ commit: FrameCommit, requested: Double?) {
        guard let playback = compatibilityPlayback, let url else { return }
        _ = playback.surface.present(commit)
        confirmedTime = bounded(commit.confirmedSourceTime - playback.origin)
        position = confirmedTime
        lastCommit = PlaybackMoment(mediaID: mediaID, url: url, requestedTime: requested, confirmedTime: confirmedTime)
    }

    private func issueCompatibilitySeek(to seconds: Double, resumePlayback: Bool) {
        guard let playback = compatibilityPlayback else { return }
        invalidateCompletion()
        cancelTransport()
        position = bounded(seconds)
        deactivateRangeLoopIfOutside(position)
        notice = nil
        isSeeking = true
        pendingPlaybackResume = resumePlayback
        let requested = position
        let identity = mediaID
        let request = seekID
        seekTask = Task { [weak self] in
            guard let self else { return nil }
            do {
                let commit = try await playback.seek(relative: requested)
                guard !Task.isCancelled, self.mediaID == identity, self.seekID == request else { return nil }
                self.isSeeking = false
                self.pendingPlaybackResume = false
                self.seekTask = nil
                self.acceptCompatibility(commit, requested: requested)
                if resumePlayback && requested < self.duration { self.startPlayback() }
                return self.lastCommit
            } catch {
                guard !Task.isCancelled, self.mediaID == identity, self.seekID == request else { return nil }
                self.isSeeking = false
                self.pendingPlaybackResume = false
                self.seekTask = nil
                self.position = self.confirmedTime
                self.notice = "Could not reach the requested time."
                return nil
            }
        }
    }

    private func startCompatibilityPlayback(_ playback: IntegratedCompatibilityPlayback) {
        do { try playback.decoder.startPlayback() }
        catch { notice = "Unable to open this video."; isPlaying = false; return }
        beginPlaybackRun()
        isPlaying = true
        let identity = mediaID
        compatibilityPlayTask = Task { [weak self] in
            while !Task.isCancelled, let self, self.mediaID == identity, self.isPlaying {
                do {
                    if let frame = try playback.decoder.pumpPlaybackFrame(scheduled: true) {
                        _ = playback.surface.present(frame)
                        self.position = self.bounded(frame.sourceTime - playback.origin)
                        self.confirmedTime = self.position
                        if self.isRangeLoopActive, let range = self.playbackRange, self.position >= range.end {
                            self.issueCompatibilitySeek(to: range.start, resumePlayback: true)
                            return
                        }
                    }
                    if !playback.decoder.isPlaying {
                        self.isPlaying = false
                        self.position = self.duration
                        if self.completionArmed, let url = self.url {
                            self.completionArmed = false
                            self.completion = PlaybackCompletion(mediaID: identity, url: url, eventID: UUID(),
                                                                 transportGeneration: self.transportGeneration)
                        }
                        return
                    }
                } catch {
                    try? playback.decoder.pause()
                    self.isPlaying = false
                    self.notice = "Unable to open this video."
                    return
                }
                try? await Task.sleep(for: .milliseconds(4))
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
                if self.externalTransportActive { self.syncExternalTransport() }
                else { self.updateClockFromPlayer() }
            }
        }, didJump: { [weak self] in
            Task { @MainActor in
                guard let self, self.mediaID == identity, self.activeScrub == nil, self.isReady else { return }
                if self.isSeeking {
                    self.confirmPendingStep()
                    return
                }
                self.handleExternalTimeJump()
            }
        }, didEnd: { [weak self] in
            Task { @MainActor in
                guard let self, self.mediaID == identity, self.activeScrub == nil, !self.isSeeking,
                      self.completionArmed,
                      self.player.currentTime().seconds >= self.duration - self.frameDuration else { return }
                // Consume the one-shot event before scheduling any follow-up so
                // duplicate or delayed end notifications for the same item are ignored.
                self.completionArmed = false
                // A range loop owns the end of the interval, even when B is the last frame.
                if self.isRangeLoopActive, let range = self.playbackRange {
                    self.loopRange(to: range)
                    return
                }
                self.isPlaying = false
                self.position = self.duration
                self.confirmedTime = self.bounded(self.player.currentTime().seconds)
                if let url = self.url {
                    self.completion = PlaybackCompletion(mediaID: identity, url: url,
                                                         eventID: UUID(),
                                                         transportGeneration: self.transportGeneration)
                }
            }
        }, didSelect: { [weak self] in
            Task { @MainActor in
                guard let self, self.mediaID == identity else { return }
                self.updateSelectedAudioTrack()
            }
        })
    }

    private func updateClockFromPlayer() {
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        let current = bounded(seconds)
        if confirmedTime != current { confirmedTime = current }
        if position != current { position = current }
    }

    /// A native picture-in-picture controller can change AVPlayer transport
    /// directly. Observe it only during the external controls' lifetime.
    public func setExternalTransportActive(_ active: Bool) {
        if !active {
            if externalTransportActive { syncExternalTransport() }
            externalTransportActive = false
            externalRateObservation = nil
            externalStatusObservation = nil
            return
        }
        guard isReady, !externalTransportActive else { return }
        externalTransportActive = true
        let identity = mediaID
        externalRateObservation = player.observe(\.rate, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.externalTransportActive, self.mediaID == identity else { return }
                self.syncExternalTransport()
            }
        }
        externalStatusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.externalTransportActive, self.mediaID == identity else { return }
                self.syncExternalTransport()
            }
        }
    }

    private func syncExternalTransport() {
        guard isReady, activeScrub == nil, !isSeeking else { return }
        updateClockFromPlayer()
        invalidateRangeResumeIntentIfOutside(confirmedTime)
        let playing = player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if playing && !isPlaying {
            // An external transport that starts playback shares the session transport
            // lifecycle: it opens a fresh run identity and arms one natural completion.
            // Buffering and clock callbacks of the same run keep playing == isPlaying.
            beginPlaybackRun()
        } else if !playing && isPlaying && !isAtNaturalEnd {
            // An explicit external pause retires the run's completion claim. A stop at
            // the natural end is left to its end notification so it publishes once.
            invalidateCompletion()
        } else if !playing && completion != nil && !isAtNaturalEnd {
            // The playhead left the natural end while stopped: a newer external seek
            // retires the published token even if its jump notification is late.
            invalidateCompletion()
        }
        if playing != isPlaying { isPlaying = playing }
    }

    /// A native transport such as Picture in Picture can jump the playhead directly.
    /// A user-initiated jump is a newer transport request: it retires the earlier
    /// natural completion and, when playback continues, opens a fresh run identity.
    private func handleExternalTimeJump() {
        guard externalTransportActive else {
            updateClockFromPlayer()
            return
        }
        updateClockFromPlayer()
        invalidateRangeResumeIntentIfOutside(confirmedTime)
        let playing = player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if isAtNaturalEnd {
            // Reaching the natural end posts a time-jump notification as well; the
            // end notification owns that single completion, so leave it armed.
            if playing != isPlaying { isPlaying = playing }
            return
        }
        invalidateCompletion(rearm: playing)
        if playing != isPlaying { isPlaying = playing }
    }

    /// True while the native playhead sits on the final frame, which is where a
    /// playback run stops on its own. Like `didEnd`, this distinguishes a natural
    /// end from an explicit pause that happens to stop playback.
    private var isAtNaturalEnd: Bool {
        guard duration > 0 else { return false }
        let seconds = player.currentTime().seconds
        return seconds.isFinite && seconds >= duration - frameDuration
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
        completion = nil
        completionArmed = false
        transportGeneration &+= 1
        resetRangeState()
        externalTransportActive = false
        externalRateObservation = nil
        externalStatusObservation = nil
        audioTrackTask?.cancel()
        audioTrackTask = nil
        audioGroup = nil
        audioTracks = []
        selectedAudioTrackID = nil
        subtitleTrackTask?.cancel()
        subtitleTrackTask = nil
        cancelSubtitleFileLoad()
        subtitleGroup = nil
        subtitleDocument = nil
        subtitleTracks = []
        subtitleSelection = .off
        externalSubtitleURL = nil
        subtitleDelay = 0
        explicitSubtitleChoice = false
        rotationQuarterTurns = 0
        itemObservation?.invalidate()
        itemObservation = nil
        sizeObservation?.invalidate()
        sizeObservation = nil
        observers = nil
        player.pause()
        player.cancelPendingPrerolls()
        player.replaceCurrentItem(with: nil)
        compatibilityPlayTask?.cancel()
        compatibilityPlayTask = nil
        compatibilityPlayback?.close()
        compatibilityPlayback = nil
        usesCompatibilityDecoder = false
        asset = nil
        presentationSize = nil
        isPlaying = false
    }

    private func loadAudioTracks(for item: AVPlayerItem, identity: UUID) {
        audioTrackTask?.cancel()
        audioTrackTask = Task { @MainActor [weak self, weak item] in
            guard let item else { return }
            let group = try? await item.asset.loadMediaSelectionGroup(for: .audible)
            guard !Task.isCancelled, let self, self.mediaID == identity, self.player.currentItem === item else { return }
            self.audioGroup = group
            self.audioTrackTask = nil
            guard let group else { return }
            let titles = group.options.map(\.displayName)
            var seen = Set<String>(), repeated = Set<String>()
            for title in titles where !seen.insert(title).inserted { repeated.insert(title) }
            self.audioTracks = titles.enumerated().map { index, title in
                let label = title.isEmpty ? "\(index + 1)" : title
                let unique = repeated.contains(title) ? "\(label) (\(index + 1))" : label
                return AudioTrack(id: index, title: unique)
            }
            self.updateSelectedAudioTrack()
        }
    }

    private func updateSelectedAudioTrack() {
        guard let group = audioGroup, let item = player.currentItem,
              let option = item.currentMediaSelection.selectedMediaOption(in: group) else {
            selectedAudioTrackID = nil
            return
        }
        let selection = group.options.firstIndex(of: option)
        if selectedAudioTrackID != selection { selectedAudioTrackID = selection }
    }

    public func selectAudioTrack(_ id: Int) {
        if let playback = compatibilityPlayback {
            guard isReady, !isSeeking, audioTracks.contains(where: { $0.id == id }) else { return }
            let resume = isPlaying
            cancelTransport()
            isSeeking = true
            let identity = mediaID
            let request = seekID
            seekTask = Task { [weak self] in
                guard let self else { return nil }
                do {
                    let commit = try await playback.decoder.selectAudioTrack(String(id))
                    guard !Task.isCancelled, self.mediaID == identity, self.seekID == request else { return nil }
                    self.selectedAudioTrackID = id
                    self.acceptCompatibility(commit, requested: nil)
                    self.isSeeking = false
                    self.seekTask = nil
                    if resume { self.startPlayback() }
                    return self.lastCommit
                } catch {
                    guard !Task.isCancelled, self.mediaID == identity, self.seekID == request else { return nil }
                    self.isSeeking = false
                    self.seekTask = nil
                    return nil
                }
            }
            return
        }
        guard isReady, let group = audioGroup, let item = player.currentItem, group.options.indices.contains(id) else { return }
        item.select(group.options[id], in: group)
        updateSelectedAudioTrack()
    }

    private func loadSubtitleTracks(for item: AVPlayerItem, identity: UUID) {
        subtitleTrackTask?.cancel()
        subtitleTrackTask = Task { @MainActor [weak self, weak item] in
            guard let item else { return }
            let group = try? await item.asset.loadMediaSelectionGroup(for: .legible)
            guard !Task.isCancelled, let self, self.mediaID == identity, self.player.currentItem === item else { return }
            self.subtitleGroup = group
            if let group {
                self.subtitleTracks = group.options.enumerated().map { SubtitleTrack(id: $0.offset, title: $0.element.displayName) }
                if self.explicitSubtitleChoice || self.subtitleSelection == .external {
                    if self.subtitleSelection == .off || self.subtitleSelection == .external {
                        if !self.hideNativeSubtitles() { self.updateNativeSubtitleSelection() }
                    }
                } else {
                    self.updateNativeSubtitleSelection()
                }
            }
            guard self.automaticallyLoadsExternalSubtitles, !self.explicitSubtitleChoice, let url = self.url else { return }
            let matching = await Task.detached(priority: .utility) {
                SubtitleDocument.extensions.map { url.deletingPathExtension().appendingPathExtension($0) }
                    .first { FileManager.default.fileExists(atPath: $0.path) }
            }.value
            guard !Task.isCancelled, self.mediaID == identity, !self.explicitSubtitleChoice, let matching else { return }
            self.loadExternalSubtitle(matching, explicit: false)
        }
    }

    private func updateNativeSubtitleSelection() {
        if let group = subtitleGroup, let option = player.currentItem?.currentMediaSelection.selectedMediaOption(in: group),
           let index = group.options.firstIndex(of: option) {
            subtitleSelection = .embedded(index)
        } else { subtitleSelection = .off }
    }

    private func hideNativeSubtitles() -> Bool {
        guard let group = subtitleGroup, let item = player.currentItem else { return true }
        guard group.allowsEmptySelection else { return item.currentMediaSelection.selectedMediaOption(in: group) == nil }
        item.select(nil, in: group)
        return true
    }

    private func cancelSubtitleFileLoad() {
        subtitleFileTask?.cancel()
        subtitleFileTask = nil
        subtitleRequest = UUID()
    }

    public func loadSubtitleFile(_ url: URL) { loadExternalSubtitle(url, explicit: true) }

    private func loadExternalSubtitle(_ url: URL, explicit: Bool) {
        guard isReady, url.isFileURL else { return }
        if explicit { explicitSubtitleChoice = true }
        cancelSubtitleFileLoad()
        let request = subtitleRequest
        let identity = mediaID
        subtitleFileTask = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                try SubtitleDocument(data: Data(contentsOf: url, options: .mappedIfSafe), format: url.pathExtension)
            }
            let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, self.mediaID == identity, self.subtitleRequest == request, self.isReady else { return }
            self.subtitleFileTask = nil
            switch result {
            case .success(let document):
                self.subtitleDocument = document
                self.externalSubtitleURL = url
                self.subtitleDelay = 0
                self.selectExternalSubtitle()
            case .failure:
                if explicit { self.notice = "Unable to read subtitle file." }
            }
        }
    }

    public func selectExternalSubtitle() {
        guard isReady, subtitleDocument != nil else { return }
        if let playback = compatibilityPlayback { try? playback.decoder.setSubtitleTrack(nil) }
        explicitSubtitleChoice = true
        cancelSubtitleFileLoad()
        guard hideNativeSubtitles() else { notice = "This video requires an embedded subtitle track."; return }
        subtitleSelection = .external
        notice = nil
    }

    public func selectEmbeddedSubtitle(_ index: Int) {
        if let playback = compatibilityPlayback {
            guard isReady, subtitleTracks.contains(where: { $0.id == index }) else { return }
            try? playback.decoder.setSubtitleTrack(index)
            explicitSubtitleChoice = true
            cancelSubtitleFileLoad()
            subtitleSelection = .embedded(index)
            if !isPlaying { issueCompatibilitySeek(to: position, resumePlayback: false) }
            return
        }
        guard isReady, let group = subtitleGroup, group.options.indices.contains(index), let item = player.currentItem else { return }
        explicitSubtitleChoice = true
        cancelSubtitleFileLoad()
        item.select(group.options[index], in: group)
        subtitleSelection = .embedded(index)
        notice = nil
    }

    public func disableSubtitles() {
        guard isReady else { return }
        if let playback = compatibilityPlayback { try? playback.decoder.setSubtitleTrack(nil) }
        explicitSubtitleChoice = true
        cancelSubtitleFileLoad()
        guard hideNativeSubtitles() else { notice = "This video requires an embedded subtitle track."; return }
        subtitleSelection = .off
        notice = nil
    }

    public func adjustSubtitleDelay(by seconds: Double) {
        guard subtitleSelection == .external, seconds.isFinite else { return }
        subtitleDelay = min(60, max(-60, ((subtitleDelay + seconds) * 1000).rounded() / 1000))
    }

    public func resetSubtitleDelay() { subtitleDelay = 0 }

    private func bounded(_ seconds: Double) -> Double { PlaybackTime.bounded(seconds, duration: duration) }

    public func togglePlayback() {
        guard isReady, activeScrub == nil, !isSeeking else { return }
        if isPlaying {
            if compatibilityPlayback != nil {
                issueCompatibilitySeek(to: position, resumePlayback: false)
                return
            }
            invalidateCompletion()
            player.pause()
            isPlaying = false
        } else if position >= duration - frameDuration / 2 {
            seek(to: 0, resumePlayback: true)
        } else {
            startPlayback()
        }
    }

    /// A host can pause and retire an unfinished seek or gesture before changing
    /// its own selection. Keep the last position actually presented by AVPlayer.
    public func pauseAndCancelPendingTransport() {
        guard isReady else { return }
        if compatibilityPlayback != nil {
            invalidateCompletion()
            cancelTransport()
            position = confirmedTime
            return
        }
        invalidateCompletion()
        cancelTransport()
        player.pause()
        isPlaying = false
        updateClockFromPlayer()
    }

    private func startPlayback() {
        if let playback = compatibilityPlayback { startCompatibilityPlayback(playback); return }
        beginPlaybackRun()
        isPlaying = true
        player.playImmediately(atRate: rate)
    }

    /// Opens a new playback run identity and arms its single natural completion.
    private func beginPlaybackRun() {
        transportGeneration &+= 1
        completion = nil
        completionArmed = true
    }

    /// Every explicit transport request retires any queued natural completion
    /// event so a later consumer can verify it is still current. `rearm` is used
    /// when an external seek continues an already playing run.
    private func invalidateCompletion(rearm: Bool = false) {
        transportGeneration &+= 1
        completionArmed = rearm
        if completion != nil { completion = nil }
    }

    // MARK: - Range loop (A–B)

    /// Set point A from the confirmed time (or an explicit time). Setting A never
    /// seeks; a valid existing B is kept and the interval is reactivated.
    @discardableResult
    public func setRangeStart(at time: Double? = nil) -> Bool {
        guard isReady else { return false }
        let raw = time ?? confirmedTime
        guard raw.isFinite else { return false }
        let start = bounded(raw)
        notice = nil
        rangeStart = start
        if let end = rangeEnd, end - start >= frameDuration - 0.000_001 {
            activateRangeLoop()
        } else {
            rangeEnd = nil
            deactivateRangeLoop()
        }
        return true
    }

    /// Set point B. B must be later than A by at least one nominal frame.
    @discardableResult
    public func setRangeEnd(at time: Double? = nil) -> Bool {
        guard isReady else { return false }
        let raw = time ?? confirmedTime
        guard raw.isFinite else { return false }
        guard let start = rangeStart else {
            notice = "Set point A first."
            return false
        }
        let end = bounded(raw)
        guard end > start, end - start >= frameDuration - 0.000_001 else {
            notice = "Point B must be later than point A by at least one frame."
            return false
        }
        notice = nil
        rangeEnd = end
        activateRangeLoop()
        return true
    }

    public func setRangeLoopActive(_ active: Bool) {
        if !active && rangeLoopSuppressed { rangeLoopResumeAfterSuppression = false }
        guard isRangeLoopActive != active else { return }
        guard active else {
            deactivateRangeLoop()
            return
        }
        guard playbackRange != nil, isReady else { return }
        guard !rangeLoopSuppressed else {
            // Remember the user's intent so leaving Picture in Picture enables it.
            rangeLoopResumeAfterSuppression = true
            notice = "Range loop is unavailable in Picture in Picture."
            return
        }
        notice = nil
        activateRangeLoop()
    }

    /// The native Picture in Picture window has its own transport; suspend the
    /// range loop there and restore the user's intent when the floating window ends.
    public func setRangeLoopSuppressed(_ suppressed: Bool) {
        guard suppressed != rangeLoopSuppressed else { return }
        rangeLoopSuppressed = suppressed
        if suppressed {
            rangeLoopSuppressedMediaID = mediaID
            rangeLoopResumeAfterSuppression = isRangeLoopActive
            if isRangeLoopActive { deactivateRangeLoop(keepingResumeIntent: true) }
            if playbackRange != nil { notice = "Range loop is unavailable in Picture in Picture." }
        } else {
            let shouldResume = rangeLoopResumeAfterSuppression
            let media = rangeLoopSuppressedMediaID
            rangeLoopResumeAfterSuppression = false
            rangeLoopSuppressedMediaID = nil
            if notice == "Range loop is unavailable in Picture in Picture." { notice = nil }
            if shouldResume, canRestoreRangeLoopAfterSuppression(media: media) {
                activateRangeLoop()
            }
        }
    }

    /// Restores the remembered loop only when the same media is still loaded and
    /// the confirmed position is inside the current A–B interval. A user or
    /// native PiP seek outside the interval keeps its new position and leaves the
    /// loop off while preserving the A/B points.
    private func canRestoreRangeLoopAfterSuppression(media: UUID?) -> Bool {
        guard media == mediaID, isReady, let range = playbackRange, player.currentItem != nil else { return false }
        guard range.contains(confirmedTime) else { return false }
        let playerTime = player.currentTime().seconds
        if playerTime.isFinite, !range.contains(playerTime) { return false }
        return true
    }

    private func invalidateRangeResumeIntentIfOutside(_ time: Double) {
        guard rangeLoopSuppressed, rangeLoopResumeAfterSuppression,
              let range = playbackRange, !range.contains(time) else { return }
        rangeLoopResumeAfterSuppression = false
    }

    public func clearPlaybackRange() {
        notice = nil
        rangeStart = nil
        rangeEnd = nil
        isRangeLoopActive = false
        rangeLoopResumeAfterSuppression = false
        rangeLoopSamples.removeAll()
        if rangeLoopInFlight {
            cancelTransport()
            player.pause()
            isPlaying = false
        }
        removeRangeObservers()
    }

    private func activateRangeLoop() {
        guard let range = playbackRange, isReady, player.currentItem != nil || compatibilityPlayback != nil else { return }
        guard !rangeLoopSuppressed else {
            // Setting A/B during Picture in Picture must not bypass the suspension.
            rangeLoopResumeAfterSuppression = true
            notice = "Range loop is unavailable in Picture in Picture."
            return
        }
        notice = nil
        isRangeLoopActive = true
        rangeLoopResumeAfterSuppression = false
        if compatibilityPlayback == nil { installRangeObservers(for: range) }
    }

    private func deactivateRangeLoop(keepingResumeIntent: Bool = false) {
        guard isRangeLoopActive || rangeBoundaryObserver != nil || rangeClock != nil || rangeLoopInFlight else { return }
        isRangeLoopActive = false
        if !keepingResumeIntent { rangeLoopResumeAfterSuppression = false }
        if rangeLoopInFlight {
            cancelTransport()
            player.pause()
            isPlaying = false
        }
        removeRangeObservers()
    }

    private func deactivateRangeLoopIfOutside(_ time: Double) {
        guard isRangeLoopActive, let range = playbackRange, !range.contains(time) else { return }
        deactivateRangeLoop()
    }

    private func resetRangeState() {
        rangeStart = nil
        rangeEnd = nil
        isRangeLoopActive = false
        rangeLoopInFlight = false
        rangeLoopSuppressed = false
        rangeLoopSuppressedMediaID = nil
        rangeLoopResumeAfterSuppression = false
        rangeLoopSamples.removeAll()
        removeRangeObservers()
    }

    private func removeRangeObservers() {
        if let rangeBoundaryObserver {
            player.removeTimeObserver(rangeBoundaryObserver)
            self.rangeBoundaryObserver = nil
        }
        if let rangeClock {
            player.removeTimeObserver(rangeClock)
            self.rangeClock = nil
        }
        player.currentItem?.forwardPlaybackEndTime = .invalid
    }

    private func installRangeObservers(for range: PlaybackRange) {
        removeRangeObservers()
        guard let item = player.currentItem else { return }
        let endTime = CMTime(seconds: range.end, preferredTimescale: 60_000)
        item.forwardPlaybackEndTime = endTime
        let identity = mediaID
        // Three independent signals: the native end time stops playback, the
        // boundary observer reports the crossing, and a 10 ms clock catches any
        // missed boundary (for example when B is the very last frame).
        rangeBoundaryObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: endTime)], queue: .main) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.mediaID == identity else { return }
                self.handleRangeBoundary()
            }
        }
        rangeClock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 100), queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.mediaID == identity else { return }
                self.handleRangeBoundary()
            }
        }
    }

    private func handleRangeBoundary() {
        guard isRangeLoopActive, !isSeeking, !rangeLoopInFlight, activeScrub == nil,
              isPlaying, let range = playbackRange else { return }
        let current = player.currentTime().seconds
        guard current.isFinite, current >= range.end - 0.0005 else { return }
        loopRange(to: range)
    }

    private func loopRange(to range: PlaybackRange) {
        guard isReady, let item = player.currentItem, activeScrub == nil, !rangeLoopInFlight else { return }
        let identity = mediaID
        let triggerTime = player.currentTime().seconds
        let triggerRate = rate
        cancelTransport()
        let request = seekID
        player.pause()
        isPlaying = false
        notice = nil
        rangeLoopInFlight = true
        isSeeking = true
        pendingPlaybackResume = true
        position = range.start
        seekTask = Task { [weak self, weak item] in
            guard let self else { return nil }
            let completed = await PlaybackSeek.to(self.player, seconds: range.start)
            guard !Task.isCancelled, self.mediaID == identity, self.seekID == request else { return nil }
            self.seekTask = nil
            self.rangeLoopInFlight = false
            self.isSeeking = false
            self.pendingPlaybackResume = false
            guard let item, self.player.currentItem === item else { return nil }
            self.confirmedTime = self.bounded(self.player.currentTime().seconds)
            self.position = self.confirmedTime
            if completed {
                self.completedRangeLoops += 1
                self.rangeLoopSamples.append(RangeLoopSample(range: range, rate: triggerRate,
                                                             triggerTime: triggerTime, landedTime: self.confirmedTime))
                if self.rangeLoopSamples.count > 64 {
                    self.rangeLoopSamples.removeFirst(self.rangeLoopSamples.count - 64)
                }
                if let url = self.url {
                    self.lastCommit = PlaybackMoment(mediaID: identity, url: url, requestedTime: range.start,
                                                     confirmedTime: self.confirmedTime)
                }
                if self.isRangeLoopActive, self.playbackRange == range, self.activeScrub == nil {
                    self.startPlayback()
                }
            } else {
                self.notice = "Could not return to point A."
            }
            return nil
        }
    }

    public func adjustVolume(by delta: Float) {
        guard delta.isFinite else { return }
        let next = ((volume + delta) * 100).rounded() / 100
        setVolume(min(1, max(0, next)))
    }

    public func setRate(_ newRate: Float) {
        guard newRate.isFinite else { return }
        rate = min(2, max(0.5, newRate))
        if let playback = compatibilityPlayback { try? playback.decoder.setRate(rate) }
        else if isPlaying { player.rate = rate }
    }

    public func setVolume(_ newVolume: Float) {
        guard newVolume.isFinite else { return }
        volume = min(1, max(0, newVolume))
        player.volume = volume
        if volume > 0, isMuted { setMuted(false) }
        else if let playback = compatibilityPlayback { try? playback.decoder.setVolume(volume, muted: isMuted) }
    }

    public func setMuted(_ muted: Bool) {
        isMuted = muted
        player.isMuted = muted
        if let playback = compatibilityPlayback { try? playback.decoder.setVolume(volume, muted: isMuted) }
    }

    public func scrubByWheel(_ delta: Double, surface: ScrubSurface) {
        guard isReady, delta.isFinite, delta != 0, activeScrub == nil || activeScrub == surface else { return }
        scrub(to: position + delta, surface: surface)
    }

    public func scrub(to seconds: Double, surface: ScrubSurface) {
        guard isReady, seconds.isFinite else { return }
        let beginsScrub = activeScrub == nil
        if beginsScrub {
            invalidateCompletion()
            let previous = isPlaying || pendingPlaybackResume
            cancelTransport()
            resumeAfterScrub = previous
            player.pause()
            isPlaying = false
            notice = nil
        }
        if activeScrub != surface { activeScrub = surface }
        let target = bounded(seconds)
        // A cancelled seek may have published its target to position without
        // ever moving the player. The first preview must establish its own target.
        guard beginsScrub || target != position else { return }
        position = target
        requestedScrubTime = target
        schedulePreview()
    }

    private func schedulePreview() {
        guard previewTask == nil else { return }
        let identity = mediaID
        previewTask = Task { [weak self] in
            // Seek on the leading edge so the first frame after a gesture
            // arrives immediately, then keep a fixed cadence from a deadline
            // instead of sleeping a full interval after every seek.
            var next = ContinuousClock.now
            while !Task.isCancelled {
                guard let self, !Task.isCancelled, self.mediaID == identity, self.activeScrub != nil else { return }
                guard let requested = self.requestedScrubTime else {
                    self.previewTask = nil
                    return
                }
                self.requestedScrubTime = nil
                if let playback = self.compatibilityPlayback {
                    let commit = try? await playback.seek(relative: requested)
                    guard !Task.isCancelled, self.mediaID == identity, self.activeScrub != nil else { return }
                    if let commit {
                        _ = playback.surface.present(commit)
                        self.confirmedTime = self.bounded(commit.confirmedSourceTime - playback.origin)
                    }
                } else {
                    let success = await PlaybackSeek.to(self.player, seconds: self.visibleTarget(requested), tolerance: 0.12)
                    guard !Task.isCancelled, self.mediaID == identity, self.activeScrub != nil else { return }
                    if success { self.confirmedTime = self.bounded(self.player.currentTime().seconds) }
                }
                next = next.advanced(by: .milliseconds(33))
                if next < ContinuousClock.now { next = ContinuousClock.now }
                try? await Task.sleep(until: next, clock: .continuous)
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
        issueSeek(to: seconds, resumePlayback: resumePlayback, tolerance: 0)
    }

    private func issueSeek(to seconds: Double, resumePlayback: Bool, tolerance: Double) {
        guard isReady, seconds.isFinite else { return }
        if compatibilityPlayback != nil { issueCompatibilitySeek(to: seconds, resumePlayback: resumePlayback); return }
        invalidateCompletion()
        cancelTransport()
        player.pause()
        isPlaying = false
        position = bounded(seconds)
        deactivateRangeLoopIfOutside(position)
        invalidateRangeResumeIntentIfOutside(position)
        notice = nil
        isSeeking = true
        pendingPlaybackResume = resumePlayback
        let request = seekID
        let identity = mediaID
        let requested = position
        let target = visibleTarget(position)
        seekTask = Task { [weak self] in
            guard let self else { return nil }
            let completed = await PlaybackSeek.to(self.player, seconds: target, tolerance: tolerance)
            guard !Task.isCancelled, self.mediaID == identity, self.seekID == request else { return nil }
            self.seekTask = nil
            self.isSeeking = false
            self.pendingPlaybackResume = false
            self.confirmedTime = self.bounded(self.player.currentTime().seconds)
            self.position = self.confirmedTime
            guard completed, let url = self.url else {
                self.notice = "Could not reach the requested time."
                return nil
            }
            let moment = PlaybackMoment(mediaID: identity, url: url, requestedTime: requested, confirmedTime: self.confirmedTime)
            self.lastCommit = moment
            // An explicit resume within the last half-frame still runs to EOF.
            if resumePlayback && requested < self.duration { self.startPlayback() }
            return moment
        }
    }

    /// Await this exact seek without accepting a newer request or a different media item.
    public func seekAndWait(to seconds: Double, resumePlayback: Bool = false, tolerance: Double = 0) async -> PlaybackMoment? {
        guard isReady, seconds.isFinite, !Task.isCancelled else { return nil }
        issueSeek(to: seconds, resumePlayback: resumePlayback, tolerance: tolerance.isFinite ? max(0, tolerance) : 0)
        let request = seekID
        let identity = mediaID
        guard let task = seekTask else { return nil }
        // Await the exact native operation. A previous lastCommit remains available
        // to the UI on failure but must never satisfy a newer host request.
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            Task { @MainActor [weak self] in
                guard let self, self.mediaID == identity, self.seekID == request, self.isSeeking else { return }
                self.pauseAndCancelPendingTransport()
            }
        }
        guard !Task.isCancelled, seekID == request, mediaID == identity else { return nil }
        return result
    }

    private func visibleTarget(_ requested: Double) -> Double {
        requested >= duration ? max(0, duration - frameDuration / 2) : bounded(requested)
    }

    public func step(by count: Int) {
        guard canStep, count != 0 else { return }
        if let playback = compatibilityPlayback {
            if let target = playback.frameTime(relative: confirmedTime, offset: count) {
                issueCompatibilitySeek(to: target, resumePlayback: false)
            }
            return
        }
        guard let item = player.currentItem else { return }
        invalidateCompletion()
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
        // Without a video consumer AVPlayerItem can step by 250 ms instead
        // of one sample. Borrow the host output, or supply one only for the
        // duration of this step. Never remove an output owned by the host.
        let output = item.outputs.contains { $0 is AVPlayerItemVideoOutput }
            ? nil : AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        if let output { item.add(output) }
        pendingStep = (item, previous, count > 0, output)
        item.step(byCount: count)
        // The item's jump notification normally confirms the step immediately.
        // Retain a bounded fallback for decoders that do not post a jump.
        seekTask = Task { [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(25))
                guard !Task.isCancelled, let self, self.mediaID == identity, self.seekID == request else { return nil }
                self.confirmPendingStep()
                if self.pendingStep == nil { return nil }
            }
            self?.completeFrameStep(nil)
            return nil
        }
    }

    private func confirmPendingStep() {
        guard let pendingStep, pendingStep.item === player.currentItem else { return }
        let current = pendingStep.item.currentTime().seconds
        let distance = (current - pendingStep.origin) * (pendingStep.forward ? 1 : -1)
        if current.isFinite, distance > 0.000_001 { completeFrameStep(current) }
    }

    private func releaseStepOutput() {
        if let step = pendingStep, let output = step.output { step.item.remove(output) }
        pendingStep = nil
    }

    func completeFrameStep(_ observedTime: Double?) {
        releaseStepOutput()
        seekTask?.cancel()
        isSeeking = false
        seekTask = nil
        guard let observedTime, observedTime.isFinite else {
            notice = "Could not confirm the frame step."
            return
        }
        confirmedTime = bounded(observedTime)
        position = confirmedTime
        deactivateRangeLoopIfOutside(confirmedTime)
        invalidateRangeResumeIntentIfOutside(confirmedTime)
        if let url {
            lastCommit = PlaybackMoment(mediaID: mediaID, url: url, requestedTime: nil, confirmedTime: confirmedTime)
        }
    }

    private func cancelTransport() {
        if let playback = compatibilityPlayback {
            compatibilityPlayTask?.cancel()
            compatibilityPlayTask = nil
            try? playback.decoder.pause()
            isPlaying = false
        }
        seekID = UUID()
        seekTask?.cancel()
        seekTask = nil
        releaseStepOutput()
        previewTask?.cancel()
        previewTask = nil
        player.currentItem?.cancelPendingSeeks()
        requestedScrubTime = nil
        if activeScrub != nil { activeScrub = nil }
        resumeAfterScrub = false
        pendingPlaybackResume = false
        rangeLoopInFlight = false
        if isSeeking { isSeeking = false }
    }
}

private final class PlaybackObservations {
    private let player: AVPlayer
    private let time: Any
    private let end: NSObjectProtocol
    private let selection: NSObjectProtocol
    private let jump: NSObjectProtocol

    init(player: AVPlayer, item: AVPlayerItem, didAdvance: @escaping @Sendable (Double) -> Void,
         didJump: @escaping @Sendable () -> Void,
         didEnd: @escaping @Sendable () -> Void, didSelect: @escaping @Sendable () -> Void) {
        self.player = player
        time = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.10, preferredTimescale: 600), queue: .main) {
            didAdvance($0.seconds)
        }
        end = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { _ in didEnd() }
        selection = NotificationCenter.default.addObserver(forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main) { _ in didSelect() }
        jump = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main) { _ in didJump() }
    }

    deinit {
        player.removeTimeObserver(time)
        NotificationCenter.default.removeObserver(end)
        NotificationCenter.default.removeObserver(selection)
        NotificationCenter.default.removeObserver(jump)
    }
}

public enum PlayerTime {
    public static func code(_ seconds: Double) -> String { PlaybackTime.timecode(seconds) }

    public static func time(at x: Double, width: Double, duration: Double) -> Double {
        guard x.isFinite, width.isFinite, width > 0 else { return 0 }
        return PlaybackTime.bounded(x / width * duration, duration: duration)
    }
}
