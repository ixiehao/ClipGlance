import AppKit
import SwiftUI

/// Estimate the normal controls before laying them out, so entering compact
/// mode cannot feed the smaller deck's measured height back into the decision.
enum PlayerControlPresentation {
    static let compactDeckHeight: CGFloat = 24

    static func usesCompact(size: CGSize, showsFilmstrip: Bool,
                            hasMarkers: Bool, overlays: Bool, wasCompact: Bool) -> Bool {
        let width = max(1, size.width - 28)
        let rowHeight: CGFloat = 40 + 70 * min(1, max(0, (600 - width) / 240))
        // Use a stable height allowance rather than changing the compact
        // threshold whenever resizing adds a filmstrip cell or wraps a row.
        let filmstripHeight = showsFilmstrip ? FilmstripGeometry.maximumHeight + 5 : 0
        let markerHeight: CGFloat = hasMarkers ? 23 : 0
        let chromeHeight = 17 + 16 + 5 + rowHeight + filmstripHeight + markerHeight + (overlays ? 32 : 0)
        // Preserve the majority of the window for video. A small hysteresis
        // band prevents repeated switching while the user drags the window.
        let minimum = max(280, chromeHeight / 0.45)
        return size.height < minimum + (wasCompact ? 24 : 0)
    }
}

/// Reusable native player. Optional presentation bindings let a host own its
/// window menu and panels without creating a second playback session.
@MainActor
public struct PlayerView: View {
    @ObservedObject private var session: PlaybackSession
    private let markers: [PlaybackMarker]
    private let pictureInPicture: PlaybackPictureInPicture?
    private let onOpen: (() -> Void)?
    private let onPrevious: (() -> Void)?
    private let onNext: (() -> Void)?
    private let onFullscreen: (() -> Void)?
    private let onTogglePlaylist: (() -> Void)?
    private let onActivate: () -> Void
    private let externalFilmstrip: Binding<Bool>?
    private let externalFilmstripRange: Binding<FilmstripRange>?
    private let externalTimeDisplay: Binding<TimeDisplayMode>?
    private let timeEntryRequest: Int
    private let previousEnabled: Bool
    private let nextEnabled: Bool
    private let playlistVisible: Bool
    private let keyboardEnabled: Bool
    private let fullscreen: Bool
    private let immersivePlayback: Bool
    private let holdChromeVisible: Bool
    private let allowsWindowDrag: Bool
    private let windowDragExclusion: (NSPoint, NSWindow) -> Bool
    private let onChromeVisibilityChange: ((Bool) -> Void)?
    private let onWindowPointerExit: () -> Void
    private let onWindowedControlHeightChange: ((CGFloat) -> Void)?
    /// Host-provided interface language. When it changes, this view rebuilds every
    /// label, tooltip and accessibility name through `PlayerText`. Embedded hosts
    /// that omit it keep the previous behaviour.
    private let language: PlayerLanguage?
    @StateObject private var filmstripSampler = FilmstripSampler()
    @State private var localFilmstrip = true
    @State private var localFilmstripRange: FilmstripRange = .whole
    @State private var localTimeDisplay: TimeDisplayMode = .elapsed
    @State private var timelineAnchor = 0.0
    private struct TimePrompt: Identifiable {
        let id = UUID()
        let mediaID: UUID
    }
    @State private var timePrompt: TimePrompt?
    private var showTimeEntry: Bool { timePrompt != nil }
    @State private var showVolume = false
    @State private var entry = ""
    @State private var controlsVisible = true
    @State private var compactControls = false
    @State private var controlHoverRegion = ControlHoverRegion()
    @State private var measuredDeckHeight: CGFloat = 140
    @State private var menuTracking = false
    @State private var hideTask: Task<Void, Never>?
    @State private var firstPlaybackHide = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.locale) private var locale

    public init(session: PlaybackSession, markers: [PlaybackMarker] = [],
                onOpen: (() -> Void)? = nil, onPrevious: (() -> Void)? = nil,
                onNext: (() -> Void)? = nil, onFullscreen: (() -> Void)? = nil,
                filmstripVisibility: Binding<Bool>? = nil, filmstripRange: Binding<FilmstripRange>? = nil,
                previousEnabled: Bool = true,
                nextEnabled: Bool = true, onTogglePlaylist: (() -> Void)? = nil,
                playlistVisible: Bool = false, keyboardEnabled: Bool = true,
                fullscreen: Bool = false, immersivePlayback: Bool = false, holdChromeVisible: Bool = false, allowsWindowDrag: Bool = false,
                windowDragExclusion: @escaping (NSPoint, NSWindow) -> Bool = { _, _ in false },
                onChromeVisibilityChange: ((Bool) -> Void)? = nil,
                onWindowPointerExit: @escaping () -> Void = {},
                onWindowedControlHeightChange: ((CGFloat) -> Void)? = nil,
                onActivate: @escaping () -> Void = {}, pictureInPicture: PlaybackPictureInPicture? = nil,
                timeDisplay: Binding<TimeDisplayMode>? = nil, timeEntryRequest: Int = 0,
                language: PlayerLanguage? = nil) {
        self.session = session
        self.markers = markers
        self.pictureInPicture = pictureInPicture
        self.onOpen = onOpen
        self.onPrevious = onPrevious
        self.onNext = onNext
        self.onFullscreen = onFullscreen
        self.externalFilmstrip = filmstripVisibility
        self.externalFilmstripRange = filmstripRange
        self.externalTimeDisplay = timeDisplay
        self.timeEntryRequest = timeEntryRequest
        self.previousEnabled = previousEnabled
        self.nextEnabled = nextEnabled
        self.onTogglePlaylist = onTogglePlaylist
        self.playlistVisible = playlistVisible
        self.keyboardEnabled = keyboardEnabled
        self.fullscreen = fullscreen
        self.immersivePlayback = immersivePlayback
        self.holdChromeVisible = holdChromeVisible
        self.allowsWindowDrag = allowsWindowDrag
        self.windowDragExclusion = windowDragExclusion
        self.onChromeVisibilityChange = onChromeVisibilityChange
        self.onWindowPointerExit = onWindowPointerExit
        self.onWindowedControlHeightChange = onWindowedControlHeightChange
        self.onActivate = onActivate
        self.language = language
    }

    private var resolvedLanguage: PlayerLanguage { language ?? PlayerText.language }
    private var interfaceLocale: Locale { language?.locale ?? locale }
    private func text(_ key: String) -> String { PlayerText.string(key, language: resolvedLanguage) }

    private var filmstripVisibility: Binding<Bool> { externalFilmstrip ?? $localFilmstrip }
    private var filmstripRange: Binding<FilmstripRange> { externalFilmstripRange ?? $localFilmstripRange }
    private var timeDisplayMode: Binding<TimeDisplayMode> { externalTimeDisplay ?? $localTimeDisplay }
    private func timelineAxis(compact: Bool) -> TimeAxis {
        TimeAxis(duration: session.duration, window: !compact && filmstripVisibility.wrappedValue ? filmstripRange.wrappedValue.duration : nil,
                 center: timelineAnchor)
    }
    private var overlaysControls: Bool { fullscreen || immersivePlayback }
    private var showControls: Bool {
        !overlaysControls || controlsVisible || !session.isPlaying || session.isSeeking || session.activeScrub != nil || holdChromeVisible || voiceOverEnabled
    }

    /// Idle means nothing is playing, seeking, scrubbing, editing a time or
    /// volume popover, and no menu is open. Every edge of those inputs changes
    /// the key, which restarts the countdown below.
    private var idleSnapshot: PlayerIdleSnapshot {
        PlayerIdleSnapshot(mediaID: session.mediaID, isPlaying: session.isPlaying, isSeeking: session.isSeeking,
                           isScrubbing: session.activeScrub != nil, showsTimeEntry: showTimeEntry,
                           showsVolume: showVolume, tracksMenu: menuTracking,
                           showsFilmstrip: filmstripVisibility.wrappedValue,
                           range: filmstripRange.wrappedValue, anchor: timelineAnchor)
    }

    private var idleKey: String { idleSnapshot.key }

    private func releaseIdleMemory() async {
        guard idleSnapshot.isIdle else { return }
        do { try await Task.sleep(for: .seconds(Self.idleReleaseDelay)) } catch { return }
        guard !Task.isCancelled else { return }
        let snapshot = idleSnapshot
        guard snapshot.isIdle else { return }
        // Keep the last presented layout warm, including when compact mode
        // temporarily hides the strip. Explicitly disabling it frees the cache.
        let released = snapshot.showsFilmstrip
            ? filmstripSampler.releaseIdleSamples()
            : filmstripSampler.releaseSamples(outside: nil)
        guard released > 0 else { return }
        _ = await Task.detached(priority: .utility) { PlayerMemory.releaseFreePages() }.value
    }

    /// Seconds of no playback and no interaction before idle memory is released.
    static let idleReleaseDelay = 20

    public var body: some View {
        GeometryReader { geometry in
            let compact = session.isReady && !fullscreen && PlayerControlPresentation.usesCompact(
                size: geometry.size, showsFilmstrip: filmstripVisibility.wrappedValue,
                hasMarkers: !markers.isEmpty, overlays: overlaysControls, wasCompact: compactControls)
            let axis = timelineAxis(compact: compact)
            let fullChromeVisible = !compact && showControls
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    monitor(axis: axis, compact: compact)
                    if !overlaysControls, !compact, session.url != nil {
                        measuredControlDeck(axis: axis, compact: false)
                    }
                }
                if session.url != nil, compact || (overlaysControls && showControls) {
                    measuredControlDeck(axis: axis, compact: compact)
                        .transition(compact ? .identity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .onAppear {
                updateCompactControls(compact)
                onChromeVisibilityChange?(fullChromeVisible)
            }
            .onChange(of: compact) { updateCompactControls($0) }
            .onChange(of: fullChromeVisible) { onChromeVisibilityChange?($0) }
            .animation(compact || reduceMotion ? nil : .easeOut(duration: 0.18), value: showControls)
        }
        .frame(minHeight: onWindowedControlHeightChange == nil ? 180 : 100)
        .clipped()
        .background(PlayerPalette.canvas)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, interfaceLocale)
        .environment(\.playerLanguage, resolvedLanguage)
        .overlay {
            PlaybackKeyboard(session: session, enabled: keyboardEnabled && !showTimeEntry, onActivity: revealControls, onPointerExit: {
                onWindowPointerExit()
                if controlsVisible { revealControls() }
            })
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .onChange(of: fullscreen) { _ in revealControls() }
        .onChange(of: session.isPlaying) { playing in
            hideTask?.cancel()
            hideTask = nil
            firstPlaybackHide = playing
            revealControls()
        }
        .onChange(of: session.isSeeking) { _ in revealControls() }
        .onChange(of: session.activeScrub) { active in
            if active == nil { followTimelinePosition(session.position) }
            revealControls()
        }
        .onChange(of: overlaysControls) { _ in
            revealControls()
        }
        .onChange(of: voiceOverEnabled) { _ in revealControls() }
        .onChange(of: holdChromeVisible) { _ in revealControls() }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            menuTracking = true
            revealControls()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            menuTracking = false
            revealControls()
        }
        .onChange(of: session.mediaID) { media in
            filmstripSampler.reset(for: media)
            timelineAnchor = session.position
            revealControls()
            timePrompt = nil
        }
        .onAppear {
            timelineAnchor = session.position
            firstPlaybackHide = session.isPlaying
            filmstripSampler.resume()
            revealControls()
        }
        .onChange(of: filmstripRange.wrappedValue) { _ in timelineAnchor = session.position; revealControls() }
        .onChange(of: filmstripVisibility.wrappedValue) { _ in timelineAnchor = session.position }
        .onChange(of: session.position) { position in followTimelinePosition(position) }
        .onChange(of: showTimeEntry) { _ in revealControls() }
        .onChange(of: timeEntryRequest) { _ in presentTimeEntry() }
        .onChange(of: showVolume) { _ in revealControls() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
            // A hidden app shows nothing: cancel every decode in flight and
            // empty the cache. Unhiding bumps the strip's reload token so the
            // same request refills it automatically.
            filmstripSampler.suspend()
            Task.detached(priority: .utility) { PlayerMemory.releaseFreePages() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in
            filmstripSampler.resume()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            filmstripSampler.resume()
        }
        .task(id: idleKey) { await releaseIdleMemory() }
        .onDisappear {
            hideTask?.cancel()
            filmstripSampler.suspend()
            Task.detached(priority: .utility) { PlayerMemory.releaseFreePages() }
        }
    }

    private func updateCompactControls(_ compact: Bool) {
        guard compactControls != compact else { return }
        compactControls = compact
        timePrompt = nil
        showVolume = false
        if !compact { followTimelinePosition(session.position) }
        revealControls()
    }

    private func monitor(axis: TimeAxis, compact: Bool) -> some View {
        ZStack {
            PlayerPalette.canvas
            if let playback = session.compatibilityPlayback {
                IntegratedCompatibilitySurface(playback: playback, displaySize: session.presentationSize,
                                               rotationQuarterTurns: session.rotationQuarterTurns)
                    .accessibilityLabel(text("Video"))
                    .accessibilityIdentifier("player-integrated-video")
            } else {
                NativePlayerSurface(player: session.player, rotationQuarterTurns: session.rotationQuarterTurns, pictureInPicture: pictureInPicture)
                    .accessibilityLabel(text("Video"))
            }

            switch session.state {
            case .empty:
                VStack(spacing: 18) {
                    PlayerIcon("movie", size: 54).foregroundStyle(PlayerPalette.secondary)
                    if let onOpen {
                        Button(action: onOpen) {
                            Text(text("Open Video…"))
                                .font(.system(size: 14, weight: .medium))
                                .padding(.horizontal, 18).padding(.vertical, 10)
                                .foregroundStyle(.white)
                                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut("o", modifiers: .command)
                        .accessibilityIdentifier("open-video")
                    }
                    Text(text("Drop a video here to start browsing"))
                        .font(.callout).foregroundStyle(PlayerPalette.secondary)
                }
            case .loading:
                VStack(spacing: 10) {
                    ProgressView().controlSize(.regular).tint(.white)
                    Text(text("Opening video…")).font(.callout).foregroundStyle(PlayerPalette.secondary)
                }
            case .failed(let reason):
                VStack(spacing: 12) {
                    PlayerIcon("info-circle", size: 30).foregroundStyle(PlayerPalette.secondary)
                    Text(text(reason)).font(.headline).foregroundStyle(PlayerPalette.primary).multilineTextAlignment(.center)
                    if let onOpen { Button(text("Open Another Video…"), action: onOpen) }
                }
                .padding(22)
            case .ready:
                EmptyView()
            }
        }
        .frame(minHeight: onWindowedControlHeightChange == nil ? 180 : 100)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .overlay { externalSubtitleOverlay(compact: compact) }
        .overlay(alignment: fullscreen ? .topLeading : .bottomLeading) {
            if let notice = session.notice {
                Text(text(notice))
                    .font(.caption).foregroundStyle(PlayerPalette.primary)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 5))
                    .padding(10).allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .gesture(TapGesture(count: 2).exclusively(before: TapGesture(count: 1)).onEnded { result in
            guard session.isReady, !allowsWindowDrag else { return }
            onActivate()
            revealControls()
            switch result {
            case .first: onFullscreen?()
            case .second: session.togglePlayback()
            }
        })
        .overlay {
            if allowsWindowDrag, session.isReady {
                VideoWindowPointer(allowsDrag: !fullscreen, acceptsPosition: { point, window in
                    !controlHoverRegion.contains(point, in: window) && !windowDragExclusion(point, window)
                }, onActivity: revealControls,
                                   onClick: { onActivate(); session.togglePlayback() }, onDoubleClick: { onActivate(); onFullscreen?() })
                    .accessibilityHidden(true)
            }
        }
        .timelineWheelSeek(isEnabled: session.isReady, session: session, axis: axis,
                           acceptsNewGesture: { !holdChromeVisible && !controlHoverRegion.containsPointer },
                           onMove: { onActivate(); revealControls(); session.scrubByWheel($0, surface: .videoWheel) },
                           onEnd: { session.finishScrub(.videoWheel); revealControls() })
        .onContinuousHover { phase in
            if !allowsWindowDrag, case .active = phase { revealControls() }
        }
        .id(session.mediaID)
        .accessibilityHint(text("Scroll to browse, Option to fine-tune"))
    }

    private func measuredControlDeck(axis: TimeAxis, compact: Bool) -> some View {
        controlDeck(axis: axis, compact: compact).background {
            ControlDeckMeasurement(hoverRegion: controlHoverRegion,
                                   onChange: { height in
                                       measuredDeckHeight = height
                                       if !fullscreen || immersivePlayback { onWindowedControlHeightChange?(height) }
                                   })
                .allowsHitTesting(false)
        }
    }

    private func externalSubtitleOverlay(compact: Bool) -> some View {
        GeometryReader { geometry in
            if let text = session.externalSubtitleText, let size = session.displaySize, size.width > 0, size.height > 0 {
                let aspect = size.width / size.height
                let height = min(geometry.size.height, geometry.size.width / aspect)
                let width = height * aspect
                let letterbox = (geometry.size.height - height) / 2
                let fontSize = max(15, min(32, height * 0.045))
                let subtitleHeight = CGFloat(text.components(separatedBy: "\n").count) * fontSize * 1.35 + 12
                let preferredInset = letterbox >= subtitleHeight + 12 ? (letterbox - subtitleHeight) / 2 : letterbox + height * 0.045
                let controls = compact ? PlayerControlPresentation.compactDeckHeight + 8
                    : (overlaysControls && showControls ? measuredDeckHeight + 8 : 0)
                let inset = min(max(preferredInset, controls), max(0, geometry.size.height - 50))
                Text(text)
                    .font(.system(size: fontSize, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5))
                    .frame(maxWidth: width * 0.92)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, inset)
                    .accessibilityIdentifier("player-subtitle-text")
            }
        }
        .allowsHitTesting(false)
    }

    private func controlDeck(axis: TimeAxis, compact: Bool) -> some View {
        VStack(spacing: 5) {
            if !compact, !markers.isEmpty, session.isReady {
                MarkerLane(markers: markers, axis: axis) { onActivate(); revealControls(); session.seek(to: $0) }
            }
            if !compact, filmstripVisibility.wrappedValue, session.isReady {
                FilmstripView(session: session, sampler: filmstripSampler, axis: axis, onActivate: { onActivate(); revealControls() })
                    .id(session.mediaID)
                    .zIndex(1)
            }
            ProgressTimeline(session: session, axis: axis, onActivate: { onActivate(); revealControls() })
                .id(session.mediaID)
                .popover(item: compact ? $timePrompt : .constant(nil)) { timeEntryPopover($0) }
            if !compact { controlRow }
        }
        .padding(.horizontal, compact ? 9 : 14).padding(.top, compact ? 4 : 8).padding(.bottom, compact ? 4 : 9)
        .background(compact ? Color.black.opacity(0.32) : (overlaysControls ? PlayerPalette.controlsOverlay : PlayerPalette.chrome))
        .overlay(alignment: .top) {
            if !compact { Rectangle().fill(PlayerPalette.separator).frame(height: 1 / (NSScreen.main?.backingScaleFactor ?? 2)) }
        }
        .onHover { hovered in if hovered || controlsVisible { revealControls() } }
    }

    private func followTimelinePosition(_ position: Double) {
        let axis = timelineAxis(compact: compactControls)
        guard !compactControls, filmstripVisibility.wrappedValue, filmstripRange.wrappedValue != .whole, axis.span > 0 else { return }
        if let anchor = axis.followAnchor(for: position, duration: session.duration, dragging: session.activeScrub != nil) {
            timelineAnchor = anchor
        }
    }

    private var controlRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                timeDisplay.frame(maxWidth: .infinity, alignment: .leading)
                transport
                settings(full: true).frame(maxWidth: .infinity, alignment: .trailing)
            }
            HStack(spacing: 8) {
                timeDisplay.frame(maxWidth: .infinity, alignment: .leading)
                transport
                settings(full: false).frame(maxWidth: .infinity, alignment: .trailing)
            }
            VStack(spacing: 3) {
                transport
                HStack(spacing: 5) {
                    timeDisplay
                    Spacer(minLength: 4)
                    settings(full: false)
                }
            }
            VStack(spacing: 3) {
                transport
                timeDisplay
                settings(full: false)
            }
        }
        .frame(minHeight: 40)
    }

    private var transport: some View {
        PlayerControl(icon: session.isPlaying ? "player-pause" : "player-play", title: session.isPlaying ? "Pause" : "Play", prominent: true) {
            onActivate(); revealControls(); session.togglePlayback()
        }
        .accessibilityIdentifier("player-play")
        .disabled(!session.isReady || session.isSeeking || session.activeScrub != nil)
        .fixedSize()
    }

    private func settings(full: Bool) -> some View {
        HStack(spacing: full ? 5 : 1) {
            if full {
                PlayerControl(icon: volumeIcon, title: session.isMuted ? "Unmute" : "Mute") { session.setMuted(!session.isMuted) }
                volumeSlider.frame(width: 64)
            } else {
                PlayerControl(icon: volumeIcon, title: "Volume") { showVolume.toggle() }
                    .popover(isPresented: $showVolume) {
                        HStack(spacing: 8) {
                            PlayerControl(icon: volumeIcon, title: session.isMuted ? "Unmute" : "Mute") { session.setMuted(!session.isMuted) }
                            volumeSlider.frame(width: 100)
                        }
                        .padding(10)
                    }
            }
            speedMenu
            subtitleMenu
            PlayerControl(icon: "movie", title: filmstripVisibility.wrappedValue ? "Hide filmstrip" : "Show filmstrip", selected: filmstripVisibility.wrappedValue) {
                filmstripVisibility.wrappedValue.toggle()
            }
            if !immersivePlayback { moreMenu }
            if let onTogglePlaylist {
                PlayerControl(icon: immersivePlayback ? "layout-sidebar-right" : "list-details",
                              title: immersivePlayback ? (playlistVisible ? "Hide Sidebar" : "Show Sidebar") : (playlistVisible ? "Hide playlist" : "Show playlist"),
                              selected: playlistVisible, action: onTogglePlaylist)
                    .accessibilityIdentifier("player-playlist")
            }
            if let pictureInPicture, !session.usesCompatibilityDecoder {
                PictureInPictureButton(controller: pictureInPicture)
            }
            if let onFullscreen {
                PlayerControl(icon: fullscreen ? "minimize" : "maximize", title: fullscreen ? "Exit Full Screen" : "Full Screen", action: onFullscreen)
            }
        }
        .fixedSize()
    }

    private var volumeIcon: String { session.isMuted || session.volume == 0 ? "volume-off" : "volume" }
    private var volumeSlider: some View {
        Slider(value: Binding(get: { Double(session.volume) }, set: { session.setVolume(Float($0)) }), in: 0...1)
            .accessibilityLabel(text("Volume"))
    }

    private var moreMenu: some View {
        Menu {
            Menu(text("Filmstrip Range")) {
                ForEach(FilmstripRange.allCases, id: \.self) { range in
                    Button(text(range.titleKey)) {
                        filmstripRange.wrappedValue = range
                        filmstripVisibility.wrappedValue = true
                    }
                }
            }
            Divider()
            Button(text("Back 5 seconds")) { session.skip(by: -5) }.disabled(!session.isReady)
            Button(text("Forward 5 seconds")) { session.skip(by: 5) }.disabled(!session.isReady)
            Button(text("Previous frame")) { session.step(by: -1) }.disabled(!session.canStep)
            Button(text("Next frame")) { session.step(by: 1) }.disabled(!session.canStep)
            if let onPrevious { Button(text("Previous video"), action: onPrevious).disabled(!previousEnabled) }
            if let onNext { Button(text("Next video"), action: onNext).disabled(!nextEnabled) }
            Button(text("Copy confirmed time"), action: copyTime).disabled(!canCopyTime)
        } label: { PlayerIcon("dots", size: 19).frame(width: 30, height: 32) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(text("More playback controls"))
        .help(text("More playback controls"))
    }

    private var timeDisplay: some View {
        HStack(spacing: 5) {
            Button {
                presentTimeEntry()
            } label: {
                Text(PlayerTime.code(session.position))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(session.activeScrub == nil ? PlayerPalette.primary : Color.accentColor)
                    .lineLimit(1)
                    .frame(minHeight: 22)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player-time")
            .help(text("Go to time"))
            .disabled(!session.isReady)
            .popover(item: $timePrompt) { timeEntryPopover($0) }
            Button {
                toggleTimeDisplay()
            } label: {
                Text(trailingTimeText)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(PlayerPalette.secondary).lineLimit(1)
            }
            .buttonStyle(.plain)
            .disabled(!session.isReady)
            .accessibilityIdentifier("player-time-display-toggle")
            .accessibilityLabel(text("Time Display"))
            .accessibilityValue(text(timeDisplayMode.wrappedValue.titleKey))
            .help(text("Click to switch between total and remaining time"))
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var trailingTimeText: String {
        switch timeDisplayMode.wrappedValue {
        case .elapsed:
            return "/ \(PlayerTime.code(session.duration).dropLast(4))"
        case .remaining:
            let remaining = max(0, session.duration - session.position)
            return "/ -\(PlayerTime.code(remaining).dropLast(4))"
        }
    }

    private func toggleTimeDisplay() {
        timeDisplayMode.wrappedValue = timeDisplayMode.wrappedValue == .elapsed ? .remaining : .elapsed
        revealControls()
    }

    private func presentTimeEntry() {
        guard session.isReady, timePrompt == nil else { return }
        // Start from the confirmed time rather than a drag preview position.
        entry = PlayerTime.code(session.confirmedTime)
        timePrompt = TimePrompt(mediaID: session.mediaID)
        revealControls()
    }

    private func timeEntryPopover(_ prompt: TimePrompt) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TimeEntryField(value: $entry, label: text("Go to time"),
                           goTitle: text("Go"), duration: session.duration,
                           onSubmit: { goToEntry($0, prompt: prompt) },
                           onCancel: { if timePrompt?.id == prompt.id { timePrompt = nil } })
                .id(prompt.id)
            TimeEntryFeedback(issue: timeEntryHint, duration: session.duration, language: resolvedLanguage)
        }
        .padding(14)
        .fixedSize(horizontal: true, vertical: true)
    }

    private var timeEntryHint: TimeEntryFeedback.Issue? {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Avoid flashing an error between a separator and the next digit.
        // The incomplete value still cannot be submitted.
        if let last = trimmed.unicodeScalars.last, let separator = TimeEntrySyntax.token(last),
           separator == "." || separator == ":", Self.parseTime(String(trimmed.dropLast()) + String(separator) + "0") != nil {
            return nil
        }
        guard let parsed = Self.parseTime(trimmed) else { return .format }
        if session.duration > 0, parsed > session.duration + 0.0005 { return .beyondEnd }
        return nil
    }

    /// Bound the parsed time to the loaded media duration.
    static func validatedTime(_ input: String, duration: Double) -> Double? {
        guard let time = parseTime(input), duration.isFinite, duration > 0 else { return nil }
        return time <= duration + 0.0005 ? min(time, duration) : nil
    }

    private var canCopyTime: Bool { session.isReady && !session.isSeeking && session.activeScrub == nil }

    private var speedMenu: some View {
        Menu {
            ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { speed in
                Button { session.setRate(speed) } label: {
                    if session.rate == speed {
                        Label { Text(speedLabel(speed)) } icon: { PlayerIcon("check", size: 14) }
                    } else {
                        Text(speedLabel(speed))
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(speedLabel(session.rate)).font(.system(size: 12, weight: .medium))
                PlayerIcon("chevron-down", size: 12)
            }
            .fixedSize()
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(text("Playback speed"))
        .accessibilityLabel(text("Playback speed"))
        .accessibilityValue(speedLabel(session.rate))
    }

    private var subtitleMenu: some View {
        Menu {
            Button { session.disableSubtitles() } label: {
                subtitleChoice(text("Disable Subtitles"), selected: session.subtitleSelection == .off)
            }
            ForEach(session.subtitleTracks) { track in
                Button { session.selectEmbeddedSubtitle(track.id) } label: {
                    subtitleChoice(track.title, selected: session.subtitleSelection == .embedded(track.id))
                }
            }
            if let file = session.externalSubtitleURL {
                Button { session.selectExternalSubtitle() } label: {
                    subtitleChoice(file.lastPathComponent, selected: session.subtitleSelection == .external)
                }
            }
            Divider()
            Button(text("Add Subtitle File…")) { session.chooseSubtitleFile(language: resolvedLanguage) }
            if session.subtitleSelection == .external {
                Divider()
                Button(text("Advance Subtitles by 0.1s")) { session.adjustSubtitleDelay(by: -0.1) }
                Button(text("Delay Subtitles by 0.1s")) { session.adjustSubtitleDelay(by: 0.1) }
                Button(text("Reset Subtitle Sync"), action: session.resetSubtitleDelay)
            }
        } label: {
            PlayerIcon("badge-cc", size: 19)
                .foregroundStyle(session.subtitleSelection == .off ? PlayerPalette.primary : Color.accentColor)
                .frame(width: 31, height: 32)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(!session.isReady)
        .accessibilityIdentifier("player-subtitles")
        .accessibilityLabel(text("Subtitles"))
        .help(text("Subtitles"))
    }

    @ViewBuilder private func subtitleChoice(_ name: String, selected: Bool) -> some View {
        if selected { Label { Text(name) } icon: { PlayerIcon("check", size: 14) } }
        else { Text(name) }
    }

    private func speedLabel(_ speed: Float) -> String { "\(speed.formatted(.number.precision(.fractionLength(0...2)).locale(interfaceLocale)))×" }

    private func goToEntry(_ input: String, prompt: TimePrompt) {
        guard prompt.id == timePrompt?.id, prompt.mediaID == session.mediaID, session.isReady,
              let time = Self.validatedTime(input, duration: session.duration) else { return }
        timePrompt = nil
        session.seek(to: time)
    }

    static func parseTime(_ input: String) -> Double? {
        guard let normalized = TimeEntrySyntax.normalized(input) else { return nil }
        let pieces = normalized.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(pieces.count), let seconds = pieces.last,
              !seconds.hasPrefix("."), !seconds.hasSuffix("."),
              pieces.dropLast().allSatisfy({ !$0.contains(".") }) else { return nil }
        let values = pieces.compactMap { Double($0) }
        guard values.count == pieces.count, values.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        if values.count > 1, (values.last ?? 0) >= 60 { return nil }
        if values.count == 3, values[1] >= 60 { return nil }
        let result = values.reduce(0) { $0 * 60 + $1 }
        return result.isFinite ? result : nil
    }

    private func copyTime() {
        guard canCopyTime else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(PlayerTime.code(session.confirmedTime), forType: .string)
    }

    private func revealControls() {
        controlsVisible = true
        guard !compactControls, overlaysControls, session.isPlaying, session.activeScrub == nil, !session.isSeeking,
              !showTimeEntry, !showVolume, !menuTracking, !holdChromeVisible, !voiceOverEnabled else {
            hideTask?.cancel()
            hideTask = nil
            return
        }
        // The initial slide-out must finish in under a second, even when the
        // pointer stays over the play button. Real subsequent activity holds
        // an open control deck until the user leaves it.
        if firstPlaybackHide, hideTask != nil { return }
        hideTask?.cancel()
        let initial = firstPlaybackHide
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            hideTask = nil
            firstPlaybackHide = false
            let pointerOverChrome = controlHoverRegion.containsPointer || (allowsWindowDrag && controlHoverRegion.pointerOverTitleBar)
            guard overlaysControls, session.isPlaying, initial || !pointerOverChrome,
                  session.activeScrub == nil, !session.isSeeking, !showTimeEntry, !showVolume, !menuTracking, !holdChromeVisible, !voiceOverEnabled else { return }
            controlsVisible = false
        }
    }
}

@MainActor
private final class ControlHoverRegion {
    weak var view: NSView?

    func contains(_ point: NSPoint, in window: NSWindow) -> Bool {
        guard let view, let parent = view.superview, view.window === window, !view.isHiddenOrHasHiddenAncestor else { return false }
        // SwiftUI can keep a representable's bounds at the hosting size during
        // a transition. Its laid-out frame is the actual interactive region.
        return parent.convert(view.frame, to: nil).contains(point)
    }

    var containsPointer: Bool {
        guard let window = view?.window, window.isKeyWindow else { return false }
        let location = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        return contains(location, in: window)
    }

    var pointerOverTitleBar: Bool {
        guard let window = view?.window, window.isKeyWindow else { return false }
        let point = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let size = window.frame.size
        return NSRect(x: 0, y: size.height - 32, width: size.width, height: 32).contains(point)
    }
}

@MainActor
private struct ControlDeckMeasurement: NSViewRepresentable {
    let hoverRegion: ControlHoverRegion
    let onChange: ((CGFloat) -> Void)?

    func makeNSView(context: Context) -> MeasuringView {
        let view = MeasuringView()
        hoverRegion.view = view
        return view
    }

    func updateNSView(_ view: MeasuringView, context: Context) {
        hoverRegion.view = view
        view.onChange = onChange
        view.reportHeight()
    }

    final class MeasuringView: NSView {
        var onChange: ((CGFloat) -> Void)?
        private var lastHeight: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            reportHeight()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reportHeight()
        }

        func reportHeight() {
            let height = frame.height
            guard window != nil, height > 0, abs(height - lastHeight) > 0.5 else { return }
            lastHeight = height
            // Let SwiftUI complete the current layout before resizing the host window.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.lastHeight == height else { return }
                self.onChange?(height)
            }
        }
    }
}

@MainActor
private struct ProgressTimeline: View {
    @ObservedObject var session: PlaybackSession
    let axis: TimeAxis
    var onActivate: () -> Void
    @State private var lastX: CGFloat?
    @State private var hoverX: CGFloat?
    @GestureState private var tracking = false
    @Environment(\.playerLanguage) private var language

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let fraction = axis.fraction(for: session.position)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.17)).frame(height: 4)
                if let start = session.rangeStart, let end = session.rangeEnd, end > start, axis.span > 0 {
                    let lower = min(1, max(0, (start - axis.start) / axis.span))
                    let upper = min(1, max(0, (end - axis.start) / axis.span))
                    if upper > lower {
                        let active = session.isRangeLoopActive
                        Capsule().fill(PlayerPalette.marker.opacity(active ? 0.85 : 0.35))
                            .frame(width: width * CGFloat(upper - lower), height: 4)
                            .offset(x: width * CGFloat(lower))
                            .allowsHitTesting(false)
                        rangeCap(at: lower, width: width, active: active)
                        rangeCap(at: upper, width: width, active: active)
                    }
                }
                Capsule().fill(Color.accentColor).frame(width: width * CGFloat(fraction), height: 4)
                Circle().fill(PlayerPalette.primary).frame(width: 9, height: 9)
                    .offset(x: width * CGFloat(fraction) - 4.5)
                if let hoverX, session.isReady {
                    Circle().fill(PlayerPalette.secondary).frame(width: 5, height: 5)
                        .offset(x: min(width - 5, max(0, hoverX - 2.5))).allowsHitTesting(false)
                }
            }
            .frame(height: 16).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($tracking) { _, tracking, _ in tracking = true }.onChanged { value in
                guard session.isReady else { return }
                onActivate()
                let translation = value.translation.width
                let fine = NSEvent.modifierFlags.contains(.option)
                let next = lastX.map { previous in
                    axis.dragTime(from: session.position, delta: translation - previous, width: width, fine: fine)
                } ?? (fine ? axis.dragTime(from: session.position, delta: translation, width: width, fine: true)
                           : axis.time(at: value.location.x, width: width))
                lastX = translation
                session.scrub(to: next, surface: .timelineDrag)
            }.onEnded { _ in finishDrag() })
            .onChange(of: tracking) { active in
                if !active { Task { @MainActor in if !tracking { finishDrag() } } }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hoverX = point.x
                case .ended: hoverX = nil
                }
            }
            .timelineWheelSeek(isEnabled: session.isReady, session: session, axis: axis, priority: 1,
                onMove: { onActivate(); session.scrubByWheel($0, surface: .timelineWheel) },
                onEnd: { session.finishScrub(.timelineWheel) })
            .accessibilityRepresentation {
                Slider(value: Binding(get: { min(axis.end, max(axis.start, session.position)) }, set: { session.seek(to: $0) }),
                       in: axis.start...max(axis.start + 0.001, axis.end)) {
                    Text(PlayerText.string("Video timeline", language: language))
                }
                .accessibilityValue(PlayerTime.code(session.position))
                .accessibilityIdentifier("player-progress")
                .disabled(!session.isReady)
            }
            .help(PlayerText.string("Click, drag or scroll to seek. Hold Option for finer movement.", language: language))
        }
        .frame(height: 16)
        .onDisappear { finishDrag(); session.finishScrub(.timelineWheel) }
    }

    private func rangeCap(at fraction: Double, width: CGFloat, active: Bool) -> some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(PlayerPalette.marker.opacity(active ? 1 : 0.55))
            .frame(width: 2, height: 11)
            .offset(x: width * CGFloat(fraction) - 1)
            .allowsHitTesting(false)
    }

    private func finishDrag() {
        lastX = nil
        session.finishScrub(.timelineDrag)
    }
}


@MainActor
private struct PictureInPictureButton: View {
    @ObservedObject var controller: PlaybackPictureInPicture
    @Environment(\.playerLanguage) private var language

    var body: some View {
        PlayerControl(icon: "picture-in-picture", title: controller.isActive ? "Exit Picture in Picture" : "Picture in Picture",
                      selected: controller.isActive, action: { controller.toggle() })
            .disabled(!controller.canToggle)
            .help(PlayerText.string(controller.isActive ? "Exit Picture in Picture" : (controller.unavailabilityReason ?? controller.subtitleNotice ?? "Picture in Picture"), language: language))
            .accessibilityIdentifier("player-picture-in-picture")
    }
}
