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

    public init(resumesPlaybackAfterScrub: Bool = true, openTimeout: TimeInterval? = 30) {
        self.resumesPlaybackAfterScrub = resumesPlaybackAfterScrub
        self.openTimeout = openTimeout.map { $0.isFinite && $0 > 0 ? $0 : 30 }
        player.actionAtItemEnd = .pause
    }
    public var isReady: Bool { state == .ready }
    public var canStep: Bool { isReady && activeScrub == nil && !isSeeking }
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
        open(file, at: seconds, expectedResumeDuration: nil)
    }

    public func open(_ file: URL, at seconds: Double, expectedResumeDuration: Double?) {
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
                let start: Double
                if let expectedResumeDuration,
                   (!expectedResumeDuration.isFinite || abs(length - expectedResumeDuration) > 0.1 || seconds >= length) {
                    start = 0
                } else { start = seconds }
                self.observe(item, identity: identity, start: start)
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
                    self.loadAudioTracks(for: item, identity: identity)
                    self.loadSubtitleTracks(for: item, identity: identity)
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
                if self.externalTransportActive { self.syncExternalTransport() }
                else { self.updateClockFromPlayer() }
            }
        }, didEnd: { [weak self] in
            Task { @MainActor in
                guard let self, self.mediaID == identity, self.activeScrub == nil, !self.isSeeking,
                      self.player.currentTime().seconds >= self.duration - self.frameDuration else { return }
                self.isPlaying = false
                self.position = self.duration
                self.confirmedTime = self.bounded(self.player.currentTime().seconds)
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
        confirmedTime = bounded(seconds)
        position = confirmedTime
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
        let playing = player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if playing != isPlaying { isPlaying = playing }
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
            self.audioTracks = titles.enumerated().map { index, title in
                let label = title.isEmpty ? "\(index + 1)" : title
                let unique = titles.filter { $0 == title }.count > 1 ? "\(label) (\(index + 1))" : label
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
            guard !self.explicitSubtitleChoice, let url = self.url else { return }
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
        explicitSubtitleChoice = true
        cancelSubtitleFileLoad()
        guard hideNativeSubtitles() else { notice = "This video requires an embedded subtitle track."; return }
        subtitleSelection = .external
        notice = nil
    }

    public func selectEmbeddedSubtitle(_ index: Int) {
        guard isReady, let group = subtitleGroup, group.options.indices.contains(index), let item = player.currentItem else { return }
        explicitSubtitleChoice = true
        cancelSubtitleFileLoad()
        item.select(group.options[index], in: group)
        subtitleSelection = .embedded(index)
        notice = nil
    }

    public func disableSubtitles() {
        guard isReady else { return }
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
    private let selection: NSObjectProtocol
    private let jump: NSObjectProtocol

    init(player: AVPlayer, item: AVPlayerItem, didAdvance: @escaping @Sendable (Double) -> Void,
         didEnd: @escaping @Sendable () -> Void, didSelect: @escaping @Sendable () -> Void) {
        self.player = player
        time = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.10, preferredTimescale: 600), queue: .main) {
            didAdvance($0.seconds)
        }
        end = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { _ in didEnd() }
        selection = NotificationCenter.default.addObserver(forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main) { _ in didSelect() }
        jump = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main) { _ in didAdvance(0) }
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
