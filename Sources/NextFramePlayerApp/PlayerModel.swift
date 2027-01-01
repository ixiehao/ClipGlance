import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import VideoLocatorBridge
import NextFramePlayerKit

@MainActor
final class PlayerModel: ObservableObject {
    static let playbackModeKey = "playback.mode"
    static let autoplayOnOpenKey = "playback.autoplayOnOpen"
    static let timeDisplayKey = "view.timeDisplay"
    static let alwaysOnTopKey = "window.alwaysOnTop"
    static let savesHistoryKey = "privacy.saveHistory"

    let session = PlaybackSession()
    @Published private(set) var compatibilityPreparing = false
    @Published private(set) var compatibilityEngineStatus: StandaloneCompatibility.EngineStatus = .unchecked
    @Published private(set) var compatibilitySourceStatus: StandaloneCompatibility.EngineStatus = .unchecked
    @Published private(set) var compatibilitySourcePreparing = false
    @Published var settingsSection: SettingsSection = .components
    let compatibilityAsset: CompatibilityEngineAsset?
    private let componentInstallRoot: URL?
    let engineInstallation = ComponentInstallationProgress()
    let sourceInstallation = ComponentInstallationProgress()
    private let defaults: UserDefaults
    private let playbackPositions: PlaybackPositionStore
    private let recentStore: RecentVideosStore
    @Published var playbackMode: PlaybackMode {
        didSet { defaults.set(playbackMode.rawValue, forKey: Self.playbackModeKey) }
    }
    @Published var autoplayOnOpen: Bool {
        didSet { defaults.set(autoplayOnOpen, forKey: Self.autoplayOnOpenKey) }
    }
    @Published var timeDisplay: TimeDisplayMode {
        didSet { defaults.set(timeDisplay.rawValue, forKey: Self.timeDisplayKey) }
    }
    @Published var windowAlwaysOnTop: Bool {
        didSet { defaults.set(windowAlwaysOnTop, forKey: Self.alwaysOnTopKey) }
    }
    @Published private(set) var recentVideos: [URL] = []
    @Published var savesHistory: Bool {
        didSet {
            defaults.set(savesHistory, forKey: Self.savesHistoryKey)
            if !savesHistory { clearHistory() }
        }
    }
    var canRememberPlaybackPosition: Bool { savesHistory && remembersPlaybackPosition }
    @Published private(set) var timeEntryRequest = 0
    @Published var remembersPlaybackPosition: Bool {
        didSet {
            defaults.set(remembersPlaybackPosition, forKey: PlaybackPositionStore.preferenceKey)
            if !remembersPlaybackPosition { historyResumeRecord = nil }
        }
    }
    @Published private(set) var catalogURL: URL?
    @Published private(set) var markers: [PlaybackMarker] = [] {
        didSet {
            labels = Set(markers.map(\.label)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            updateVisibleMarkers()
        }
    }
    @Published private(set) var catalogStatus = ""
    @Published private(set) var hiddenLabels: Set<String> = [] {
        didSet { if oldValue != hiddenLabels { updateVisibleMarkers() } }
    }
    private(set) var labels: [String] = []
    private(set) var visibleMarkers: [PlaybackMarker] = []
    @Published var showTimelineMarkers: Bool {
        didSet { defaults.set(showTimelineMarkers, forKey: "view.timelineMarkers") }
    }
    @Published var showSidebar: Bool {
        didSet { defaults.set(showSidebar, forKey: "view.sidebar") }
    }
    @Published var showFilmstrip: Bool {
        didSet { defaults.set(showFilmstrip, forKey: "view.filmstrip") }
    }
    @Published var filmstripRange: FilmstripRange = .whole
    @Published private(set) var showPlaylistSection: Bool {
        didSet { defaults.set(showPlaylistSection, forKey: "view.playlistSection") }
    }
    @Published private(set) var showMarkerSection: Bool {
        didSet { defaults.set(showMarkerSection, forKey: "view.markerSection") }
    }
    @Published var fullscreen = false
    @Published var language = PlayerText.language {
        didSet { PlayerText.setLanguage(language) }
    }
    @Published private(set) var playlist: [URL] = []
    private(set) var currentPlaylistIndex: Int?
    @Published private(set) var isLoadingPlaylist = false
    @Published var fileStatus: String?

    private var directoryTask: Task<Void, Never>?
    private var directoryRequest = UUID()
    private var playlistEditedManually = false
    private var catalogTask: Task<Void, Never>?
    private var catalogRequest = UUID()
    private var playerState: AnyCancellable?
    private var openedIdentity: VideoFileIdentity?
    private var recordsCurrentMedia = false
    private var historyIdentity: PlaybackPositionIdentity?
    private var historyResumeRecord: PlaybackPositionRecord?
    private var historyTimer: Task<Void, Never>?
    private var sessionObservers: Set<AnyCancellable> = []
    private var forgottenPosition: Double?

    init(defaults: UserDefaults = .standard, compatibilityAsset: CompatibilityEngineAsset? = CompatibilityEngineAsset.bundled, componentInstallRoot: URL? = nil) {
        self.defaults = defaults
        self.compatibilityAsset = compatibilityAsset
        self.componentInstallRoot = componentInstallRoot
        self.playbackPositions = PlaybackPositionStore(defaults: defaults)
        let recentStore = RecentVideosStore(defaults: defaults)
        self.recentStore = recentStore
        playbackMode = PlaybackMode(rawValue: defaults.string(forKey: Self.playbackModeKey) ?? "") ?? .stopAtEnd
        autoplayOnOpen = defaults.bool(forKey: Self.autoplayOnOpenKey)
        timeDisplay = TimeDisplayMode(rawValue: defaults.string(forKey: Self.timeDisplayKey) ?? "") ?? .elapsed
        windowAlwaysOnTop = defaults.object(forKey: Self.alwaysOnTopKey) as? Bool ?? false
        savesHistory = defaults.object(forKey: Self.savesHistoryKey) as? Bool ?? false
        remembersPlaybackPosition = defaults.object(forKey: PlaybackPositionStore.preferenceKey) as? Bool ?? true
        showSidebar = defaults.bool(forKey: "view.sidebar")
        showFilmstrip = defaults.object(forKey: "view.filmstrip") as? Bool ?? true
        showTimelineMarkers = defaults.object(forKey: "view.timelineMarkers") as? Bool ?? true
        showPlaylistSection = defaults.object(forKey: "view.playlistSection") as? Bool ?? true
        showMarkerSection = defaults.object(forKey: "view.markerSection") as? Bool ?? true
        if savesHistory {
            recentVideos = recentStore.urls
        } else {
            clearHistory()
        }
        session.compatibilityRuntimeProvider = { [weak self] in
            guard let self else { return nil }
            let selection = StandaloneCompatibility(defaults: self.defaults)
            if let runtime = try? selection.configured() {
                self.compatibilityEngineStatus = .ready
                return runtime
            }
            guard self.compatibilityAsset != nil, !self.compatibilityPreparing else { return nil }
            self.compatibilityPreparing = true
            defer { self.compatibilityPreparing = false; self.refreshCompatibilityEngineStatus() }
            return await selection.prepare(language: self.language)
        }
        // Compute once per file or queue edit, not twice on every playhead tick.
        $playlist.combineLatest(session.$url).sink { [weak self] files, url in
            self?.currentPlaylistIndex = url.flatMap { files.firstIndex(of: $0) }
        }.store(in: &sessionObservers)
        playerState = session.$state.sink { [weak self] state in
            let media = self?.session.mediaID
            Task { @MainActor [weak self] in
                guard let self, self.session.mediaID == media, self.session.state == state else { return }
                if state == .ready {
                    self.refreshMarkers()
                    self.recordRecentOpen()
                } else {
                    self.clearMarkers()
                    if self.catalogURL != nil {
                        self.catalogStatus = state == .loading ? "Waiting for video…" : "Open a playable video to see its markers."
                    }
                }
            }
        }
        session.$lastCommit.compactMap { $0 }.sink { [weak self] commit in
            Task { @MainActor [weak self] in
                guard let self, self.session.mediaID == commit.mediaID else { return }
                self.savePlaybackPosition()
            }
        }.store(in: &sessionObservers)
        session.$isPlaying.removeDuplicates().sink { [weak self] playing in
            guard !playing, let self else { return }
            let media = self.session.mediaID
            Task { @MainActor [weak self] in
                guard let self, self.session.mediaID == media else { return }
                self.savePlaybackPosition()
            }
        }.store(in: &sessionObservers)
        session.$confirmedTime.sink { [weak self] time in
            guard let self, self.recordsCurrentMedia, self.canRememberPlaybackPosition,
                  time > 0, self.session.duration > 0,
                  !PlaybackPositionStore.isResumable(time, duration: self.session.duration) else { return }
            let media = self.session.mediaID
            Task { @MainActor [weak self] in
                guard let self, self.session.mediaID == media else { return }
                self.savePlaybackPosition()
            }
        }.store(in: &sessionObservers)
        session.$completion.compactMap { $0 }.sink { [weak self] completion in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.playbackCompleted(completion)
            }
        }.store(in: &sessionObservers)
    }

    private func updateVisibleMarkers() {
        visibleMarkers = hiddenLabels.isEmpty ? markers : markers.filter { !hiddenLabels.contains($0.label) }
    }

    var timelineMarkers: [PlaybackMarker] { showTimelineMarkers ? visibleMarkers : [] }
    var isPlaylistVisible: Bool { showSidebar && showPlaylistSection }
    var isMarkerPaneVisible: Bool { showSidebar && showMarkerSection }

    func toggleSidebar() {
        showSidebar.toggle()
        if showSidebar, !showPlaylistSection, !showMarkerSection {
            showPlaylistSection = true
            showMarkerSection = true
        }
    }

    func togglePlaylist() {
        if isPlaylistVisible {
            showPlaylistSection = false
            if !showMarkerSection { showSidebar = false }
        } else {
            showPlaylistSection = true
            showSidebar = true
        }
    }

    func toggleMarkerPane() {
        if isMarkerPaneVisible {
            showMarkerSection = false
            if !showPlaylistSection { showSidebar = false }
        } else {
            showMarkerSection = true
            showSidebar = true
        }
    }

    func chooseVideo() {
        if let files = selectFiles(title: "Open Video…") { open(files) }
    }

    var compatibilityEngineLocation: URL? { StandaloneCompatibility(defaults: defaults).engineLocation }
    var compatibilitySourceLocation: URL? {
        guard let asset = compatibilityAsset?.sourceAsset else { return nil }
        return StandaloneCompatibility(defaults: defaults).sourceLocation(for: asset)
    }

    func refreshCompatibilityEngineStatus() {
        let selection = StandaloneCompatibility(defaults: defaults)
        if !compatibilityPreparing { compatibilityEngineStatus = selection.engineStatus() }
        if !compatibilitySourcePreparing { compatibilitySourceStatus = selection.sourceStatus(for: compatibilityAsset?.sourceAsset) }
    }

    func chooseCompatibilityEngine(localOnly: Bool = false) {
        guard !compatibilityPreparing else { return }
        compatibilityPreparing = true
        compatibilityEngineStatus = .checking
        engineInstallation.finish()
        Task { @MainActor in
            defer { compatibilityPreparing = false; refreshCompatibilityEngineStatus() }
            let selection = StandaloneCompatibility(defaults: defaults)
            do {
                if localOnly || compatibilityAsset == nil {
                    guard let chosen = selection.chooseEngineLocation(language: language) else { return }
                    engineInstallation.installing()
                    await Task.yield()
                    if chosen.pathExtension.lowercased() == "zip", let asset = compatibilityAsset {
                        _ = try await selection.installEngineOneClick(asset, language: language, progress: engineInstallation, root: componentInstallRoot?.appendingPathComponent("engine"), localArchive: chosen)
                    } else {
                        _ = try selection.select(at: chosen)
                    }
                } else if let asset = compatibilityAsset {
                    _ = try await selection.installEngineOneClick(asset, language: language, progress: engineInstallation, root: componentInstallRoot?.appendingPathComponent("engine"), searchLocalCandidates: componentInstallRoot == nil)
                }
                engineInstallation.finish()
            } catch { engineInstallation.finish(error: error) }
        }
    }

    func chooseCompatibilitySource(localOnly: Bool = false) {
        guard !compatibilitySourcePreparing else { return }
        if !localOnly, let location = compatibilitySourceLocation {
            NSWorkspace.shared.open(location)
            return
        }
        guard let asset = compatibilityAsset?.sourceAsset else { return }
        compatibilitySourcePreparing = true
        compatibilitySourceStatus = .checking
        sourceInstallation.finish()
        Task { @MainActor in
            defer { compatibilitySourcePreparing = false; refreshCompatibilityEngineStatus() }
            let selection = StandaloneCompatibility(defaults: defaults)
            do {
                let chosen = localOnly ? StandaloneCompatibility.chooseSourceZIP(language: language) : nil
                if localOnly && chosen == nil { return }
                _ = try await selection.installSourceOneClick(asset, language: language, progress: sourceInstallation, root: componentInstallRoot?.appendingPathComponent("source"), localArchive: chosen, searchLocalCandidates: componentInstallRoot == nil)
                sourceInstallation.finish()
            } catch { sourceInstallation.finish(error: error) }
        }
    }

    func chooseVideosForPlaylist() {
        if let files = selectFiles(title: "Add Videos…") { appendVideos(files) }
    }

    private func selectFiles(title: String) -> [URL]? {
        let panel = NSOpenPanel()
        panel.title = PlayerText.string(title)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.movie, .video] + ["mkv", "webm", "flv", "avi", "ogv", "ts", "m2ts", "mpg", "wmv"].compactMap { UTType(filenameExtension: $0) }
        if let url = session.url { panel.directoryURL = url.deletingLastPathComponent() }
        return panel.runModal() == .OK ? panel.urls : nil
    }

    func open(_ urls: [URL]) {
        let files = uniqueFiles(urls)
        guard let first = files.first else { return }
        cancelDirectoryLoad()
        playlistEditedManually = false
        playlist = files
        openFile(first)
        if files.count > 1 { showPlaylistSection = true; showSidebar = true }
        else { loadDirectory(around: first) }
    }

    func appendVideos(_ urls: [URL]) {
        let files = uniqueFiles(playlist + urls)
        guard let first = files.first else { return }
        cancelDirectoryLoad()
        playlistEditedManually = false
        playlist = files
        if session.url == nil { openFile(first) }
        showPlaylistSection = true
        showSidebar = true
    }

    private func uniqueFiles(_ files: [URL]) -> [URL] {
        var seen = Set<URL>()
        return files.filter(\.isFileURL).map(\.standardizedFileURL).filter { seen.insert($0).inserted }
    }

    func selectVideo(_ file: URL) {
        guard playlist.contains(file), file != session.url else { return }
        openFile(file)
    }

    private func openFile(_ url: URL, resume: Bool = true, autoplay: Bool? = nil) {
        savePlaybackPosition()
        clearMarkers()
        fileStatus = nil
        openedIdentity = VideoFileIdentity.read(url)
        recordsCurrentMedia = savesHistory
        historyIdentity = recordsCurrentMedia ? PlaybackPositionIdentity(url) : nil
        historyResumeRecord = resume && canRememberPlaybackPosition
            ? historyIdentity.flatMap { playbackPositions.record(for: $0) } : nil
        forgottenPosition = nil
        if catalogURL != nil { catalogStatus = "Waiting for video…" }
        session.open(url, at: historyResumeRecord?.position ?? 0,
                     expectedResumeDuration: historyResumeRecord?.duration, autoplay: autoplay ?? autoplayOnOpen)
        if recordsCurrentMedia { startHistoryTimer() }
    }

    // MARK: - End-of-item behavior

    private func playbackCompleted(_ completion: PlaybackCompletion) {
        // A natural end only wins while it is still the newest transport request for
        // this exact media, item and playback run. A user seek, step, scrub, pause or
        // file switch issued in the same run loop retires the event, so queued
        // advances and replays never override the latest intent.
        guard session.isValidCompletion(completion) else { return }
        switch playbackMode {
        case .stopAtEnd:
            break
        case .repeatOne:
            replayCurrent()
        case .playThrough:
            advanceAfterCompletion(completion, wraps: false)
        case .repeatAll:
            advanceAfterCompletion(completion, wraps: true)
        }
    }

    /// Reuses the loaded item so speed, audio/subtitle tracks and rotation survive.
    private func replayCurrent() {
        session.seek(to: 0, resumePlayback: true)
    }

    private func advanceAfterCompletion(_ completion: PlaybackCompletion, wraps: Bool) {
        let finished = completion.url.standardizedFileURL
        // A removed current item has no queue relationship: stop auto-advance.
        guard let index = playlist.firstIndex(of: finished) else { return }
        let target: Int
        if playlist.indices.contains(index + 1) {
            target = index + 1
        } else if wraps, !playlist.isEmpty {
            target = 0
        } else {
            return
        }
        let next = playlist[target]
        if next == finished {
            replayCurrent()
            return
        }
        openFile(next, resume: false, autoplay: true)
    }

    // MARK: - Recently opened

    private func recordRecentOpen() {
        guard savesHistory, recordsCurrentMedia, let url = session.url, url.isFileURL else { return }
        recentStore.add(url)
        if recentVideos != recentStore.urls { recentVideos = recentStore.urls }
    }

    func recentUnavailableReason(for url: URL) -> String? {
        RecentVideosStore.unavailableReason(for: url)
    }

    /// Reopens a recent entry through the normal resume path. Returns a localized
    /// failure reason and leaves the current playback and queue untouched when the
    /// file is missing or unreadable.
    @discardableResult
    func openRecent(_ url: URL) -> String? {
        guard savesHistory else { return "History is disabled" }
        let file = url.standardizedFileURL
        if let reason = RecentVideosStore.unavailableReason(for: file) {
            fileStatus = reason
            return reason
        }
        open([file])
        return nil
    }

    func removeRecent(_ url: URL) {
        recentStore.remove(url)
        if recentVideos != recentStore.urls { recentVideos = recentStore.urls }
    }

    func clearRecent() {
        recentStore.removeAll()
        if !recentVideos.isEmpty { recentVideos = [] }
    }

    /// Clears both app-owned history stores and retires the current open operation.
    /// Re-enabling history records only subsequent opens, including automatic
    /// playlist advances. Queued ready/seek callbacks cannot resurrect old entries.
    func clearHistory() {
        // A still-loading item may hold a resume time captured by session.open.
        // Retire that load before it can apply the removed checkpoint.
        let pendingResumeURL = session.state == .loading && historyResumeRecord != nil ? session.url : nil
        recordsCurrentMedia = false
        historyTimer?.cancel()
        historyTimer = nil
        historyIdentity = nil
        historyResumeRecord = nil
        forgottenPosition = nil
        clearRecent()
        playbackPositions.removeAll()
        if let pendingResumeURL { session.open(pendingResumeURL) }
    }

    // MARK: - Playlist management (queue only, files stay read-only)

    func removeFromPlaylist(_ url: URL) {
        guard let index = playlist.firstIndex(of: url) else { return }
        cancelDirectoryLoad()
        playlistEditedManually = true
        playlist.remove(at: index)
        // Playback continues; a removed current item simply has no queue relation.
        if session.url == url { fileStatus = "This video is no longer in the playlist." }
    }

    func canMovePlaylistItem(_ url: URL, by delta: Int) -> Bool {
        guard let index = playlist.firstIndex(of: url) else { return false }
        return playlist.indices.contains(index + delta)
    }

    func movePlaylistItem(_ url: URL, by delta: Int) {
        guard let index = playlist.firstIndex(of: url), playlist.indices.contains(index + delta) else { return }
        cancelDirectoryLoad()
        playlistEditedManually = true
        playlist.swapAt(index, index + delta)
    }

    /// Moves a dragged row before another row. Only internal rows are accepted.
    func movePlaylistItem(_ url: URL, before target: URL) {
        guard url != target, let from = playlist.firstIndex(of: url), let to = playlist.firstIndex(of: target),
              playlist.indices.contains(from), playlist.indices.contains(to) else { return }
        cancelDirectoryLoad()
        playlistEditedManually = true
        let item = playlist.remove(at: from)
        let insertion = playlist.firstIndex(of: target) ?? min(to, playlist.count)
        playlist.insert(item, at: insertion)
    }

    func sortPlaylistByName() {
        guard playlist.count > 1 else { return }
        cancelDirectoryLoad()
        playlistEditedManually = true
        playlist.sort { lhs, rhs in
            let order = lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent)
            if order == .orderedSame { return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending }
            return order == .orderedAscending
        }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Time entry and range loop commands

    func requestTimeJump() { timeEntryRequest += 1 }

    /// Resets only the preferences editable in Settings. Recent videos, playback
    /// positions, the history privacy choice and window geometry keep their own explicit management.
    func restoreDefaultPreferences() {
        playbackMode = .stopAtEnd
        autoplayOnOpen = false
        timeDisplay = .elapsed
        windowAlwaysOnTop = false
        if savesHistory { remembersPlaybackPosition = true }
    }

    private func startHistoryTimer() {
        historyTimer?.cancel()
        historyTimer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                self.savePlaybackPosition()
            }
        }
    }

    private func savePlaybackPosition() {
        guard canRememberPlaybackPosition, recordsCurrentMedia, session.isReady, !session.isSeeking, session.activeScrub == nil,
              let file = session.url, let identity = historyIdentity, identity == PlaybackPositionIdentity(file) else { return }
        let position = session.confirmedTime
        if let resume = historyResumeRecord {
            if abs(resume.duration - session.duration) > 0.1 || resume.position >= session.duration {
                playbackPositions.remove(identity)
                historyResumeRecord = nil
            } else {
                // Until the initial seek actually commits, a zero/preview clock
                // value must not overwrite a valid saved position.
                guard session.lastCommit?.mediaID == session.mediaID || (session.isPlaying && position > 0.001) else { return }
                historyResumeRecord = nil
            }
        }
        if let forgottenPosition {
            guard abs(position - forgottenPosition) > 0.001 else { return }
            self.forgottenPosition = nil
        }
        playbackPositions.save(identity: identity, duration: session.duration, position: position)
    }

    func forgetPlaybackPositions() {
        playbackPositions.removeAll()
        forgottenPosition = historyResumeRecord?.position ?? session.confirmedTime
        historyResumeRecord = nil
    }

    func restartFromBeginning() {
        guard session.isReady else { return }
        if let historyIdentity { playbackPositions.remove(historyIdentity) }
        historyResumeRecord = nil
        forgottenPosition = nil
        session.seek(to: 0, resumePlayback: session.hasPlaybackIntent)
    }

    func navigate(_ direction: Int) {
        guard let index = currentPlaylistIndex, playlist.indices.contains(index + direction) else {
            fileStatus = direction > 0 ? "No next video." : "No previous video."
            return
        }
        openFile(playlist[index + direction])
    }

    func canNavigate(_ direction: Int) -> Bool {
        guard let index = currentPlaylistIndex else { return false }
        return playlist.indices.contains(index + direction)
    }

    private func cancelDirectoryLoad() {
        directoryTask?.cancel()
        directoryTask = nil
        directoryRequest = UUID()
        isLoadingPlaylist = false
    }

    private func loadDirectory(around current: URL) {
        let request = directoryRequest
        playlistEditedManually = false
        isLoadingPlaylist = true
        directoryTask = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { Self.adjacentFiles(current) }
            let files = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, self.directoryRequest == request,
                  !self.playlistEditedManually else { return }
            self.playlist = files.contains(current) ? files : self.uniqueFiles([current] + files)
            self.isLoadingPlaylist = false
            self.directoryTask = nil
        }
    }

    private nonisolated static func adjacentFiles(_ current: URL) -> [URL] {
        let allowed = Set(["mp4", "mov", "m4v", "mkv", "avi", "webm", "mpg", "mpeg", "ts", "mts", "m2ts", "3gp", "3g2", "flv", "ogv", "wmv"])
        let files = (try? FileManager.default.contentsOfDirectory(at: current.deletingLastPathComponent(),
            includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        return files.filter { file in
            guard !Task.isCancelled else { return false }
            return allowed.contains(file.pathExtension.lowercased()) && (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.map(\.standardizedFileURL).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func chooseCatalog() {
        let panel = NSOpenPanel()
        panel.title = PlayerText.string("Choose VideoLocator Database…")
        panel.message = PlayerText.string("Choose the main VideoLocator.catalog.sqlite3 file in the video library.")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite3") ?? .data]
        if let catalogURL { panel.directoryURL = catalogURL.deletingLastPathComponent() }
        else if let url = session.url { panel.directoryURL = url.deletingLastPathComponent() }
        if panel.runModal() == .OK, let url = panel.url { connectCatalog(url) }
    }

    func connectCatalog(_ url: URL) {
        clearMarkers()
        catalogURL = url
        hiddenLabels = []
        showMarkerSection = true
        showSidebar = true
        refreshMarkers()
    }

    func disconnectCatalog() {
        clearMarkers()
        catalogURL = nil
        hiddenLabels = []
        catalogStatus = ""
    }

    func setLabel(_ label: String, visible: Bool) {
        if visible { hiddenLabels.remove(label) } else { hiddenLabels.insert(label) }
    }

    func showAllLabels() { hiddenLabels = [] }

    private func clearMarkers() {
        catalogTask?.cancel()
        catalogTask = nil
        catalogRequest = UUID()
        if !markers.isEmpty { markers = [] }
    }

    func refreshMarkers() {
        clearMarkers()
        guard let database = catalogURL else { return }
        catalogStatus = "Reading marks…"
        let url = session.isReady ? session.url : nil
        let duration = session.duration
        let openedIdentity = openedIdentity
        let media = session.mediaID
        let request = catalogRequest
        catalogTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { () throws -> CatalogMatch? in
                if let url {
                    guard let openedIdentity else { return .fileChanged }
                    return try VideoLocatorCatalog.markers(database: database, video: url, duration: duration, openedIdentity: openedIdentity)
                }
                try VideoLocatorCatalog.validate(database: database)
                return nil
            }
            let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, self.catalogRequest == request,
                  self.session.mediaID == media, self.catalogURL == database,
                  url == nil || (self.session.isReady && self.session.url == url) else { return }
            self.catalogTask = nil
            switch result {
            case .success(.matched(let markers)):
                self.markers = markers
                self.catalogStatus = markers.isEmpty ? "No markers for this video." : "Markers loaded"
            case .success(.notIndexed): self.catalogStatus = "This video is not indexed in the selected library."
            case .success(.fileChanged): self.catalogStatus = "Video changed. Refresh its VideoLocator index."
            case .success(nil): self.catalogStatus = "Database connected. Open a video to see its markers."
            case .failure(let error): self.catalogStatus = (error as? CatalogReadError)?.errorDescription ?? "The VideoLocator database cannot be read."
            }
        }
    }

    func close() {
        savePlaybackPosition()
        recordsCurrentMedia = false
        historyTimer?.cancel()
        historyTimer = nil
        historyIdentity = nil
        historyResumeRecord = nil
        forgottenPosition = nil
        cancelDirectoryLoad()
        clearMarkers()
        session.close()
    }
}
