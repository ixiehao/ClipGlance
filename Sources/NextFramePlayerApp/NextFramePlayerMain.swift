import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import NextFramePlayerKit

enum PlayerAppBrand {
    static let name = "ClipGlance"

    @MainActor static var helpTitle: String {
        PlayerText.string("NextFramePlayer Help").replacingOccurrences(of: "NextFramePlayer", with: name)
    }
}

@main
struct NextFramePlayerMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = PlayerAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

@MainActor
final class PlayerAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    private let model: PlayerModel
    private let pictureInPicture: PlaybackPictureInPicture
    private var frameCaptureTask: Task<Void, Never>?
    private var window: NSWindow?
    private var pictureInPictureErrorObserver: AnyCancellable?
    private var titleObserver: AnyCancellable?
    private var presentationObserver: AnyCancellable?
    private var layoutTask: Task<Void, Never>?
    private var preferredLongEdge: CGFloat = 1080
    private var applyingWindowFit = false
    private var transitioningFullscreen = false
    private var chromeVisible = true
    private weak var subtitleMenu: NSMenu?
    private weak var audioMenu: NSMenu?
    private weak var recentMenu: NSMenu?
    private weak var openSettingsItem: NSMenuItem?
    private var windowLevelObserver: AnyCancellable?
    private var pictureInPictureObserver: AnyCancellable?
    private var infoPanel: VideoInfoPanelController?
    private var infoURL: AnyCancellable?
    private var infoDisplaySize: AnyCancellable?
    private var settingsWindow: NSWindow?
    private var aboutWindow: AboutWindow?
    private var helpWindow: HelpWindow?
    private let updateChecker = UpdateChecker()
    private var recentObserver: AnyCancellable?
    private var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? PlayerAppBrand.name }

    init(model: PlayerModel) {
        self.model = model
        self.pictureInPicture = PlaybackPictureInPicture(session: model.session)
        super.init()
        recentObserver = model.$recentVideos.combineLatest(model.$savesHistory).sink { [weak self] urls, enabled in
            guard urls.isEmpty || !enabled, let self, let menu = self.recentMenu else { return }
            self.updateRecentMenu(menu, urls: urls, enabled: enabled)
        }
    }

    convenience override init() { self.init(model: PlayerModel()) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        let window = makeWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        updateChecker.check(manual: false, window: window)
        let files = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }.map { URL(fileURLWithPath: $0) }
        if !files.isEmpty, model.session.url == nil { model.open(files) }
    }

    func makeWindow() -> NSWindow {
        let view = RootView(model: model, session: model.session, pictureInPicture: pictureInPicture, onFullscreen: { [weak self] in self?.fullscreen() },
                            onChromeVisibilityChange: { [weak self] visible in self?.presentationChanged(visible: visible) })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = model.session.url?.lastPathComponent ?? name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = NSHostingView(rootView: view)
        window.backgroundColor = .black
        window.acceptsMouseMovedEvents = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.delegate = self
        window.center()
        self.window = window
        pictureInPicture.onRestoreInterface = { [weak window] in
            guard let window else { return false }
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return true
        }
        updateMinimum()
        applyWindowChrome()
        pictureInPictureErrorObserver = pictureInPicture.$lastError.compactMap { $0 }.sink { [weak window] error in
            guard let window else { return }
            let alert = NSAlert()
            alert.messageText = PlayerText.string("Unable to Start Picture in Picture")
            alert.informativeText = error
            alert.beginSheetModal(for: window)
        }
        titleObserver = model.session.$url.sink { [weak self, weak window] url in
            window?.title = url?.lastPathComponent ?? self?.name ?? PlayerAppBrand.name
            // A represented URL creates a document proxy icon in the titlebar.
            // The file name is rendered by RootView instead.
            window?.representedURL = nil
            window?.standardWindowButton(.documentIconButton)?.isHidden = true
        }
        presentationObserver = model.session.$state.combineLatest(model.session.$presentationSize, model.session.$rotationQuarterTurns).sink { [weak self] _ in
            self?.scheduleWindowFit()
        }
        // @Published publishes from willSet, so the observer must consume the
        // incoming value instead of re-reading the stored property: reading it
        // synchronously here returns the previous preference and inverts the level.
        windowLevelObserver = model.$windowAlwaysOnTop.sink { [weak self] alwaysOnTop in
            self?.applyWindowLevel(alwaysOnTop: alwaysOnTop)
        }
        infoURL = model.session.$url.sink { [weak self] url in self?.infoPanel?.update(url: url) }
        infoDisplaySize = model.session.$presentationSize
            .combineLatest(model.session.$rotationQuarterTurns)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.syncInfoDisplaySize() }
            }
        pictureInPictureObserver = pictureInPicture.$isActive.sink { [weak self] active in
            guard let self else { return }
            self.model.session.setRangeLoopSuppressed(active)
            self.applyWindowLevel(pictureInPicture: active)
        }
        applyWindowLevel()
        return window
    }

    /// Applies the user's pin preference only to the ordinary window. Fullscreen
    /// and Picture in Picture are owned by the system while they are active.
    /// `alwaysOnTop` and `pictureInPicture` accept the freshly published value so
    /// callers running inside a `willSet` notification stay correct.
    func applyWindowLevel(alwaysOnTop: Bool? = nil, pictureInPicture pipActive: Bool? = nil) {
        guard let window else { return }
        let fullscreen = model.fullscreen || window.styleMask.contains(.fullScreen)
        let level = WindowLevelPolicy.level(alwaysOnTop: alwaysOnTop ?? model.windowAlwaysOnTop,
                                            fullscreen: fullscreen,
                                            pictureInPicture: pipActive ?? pictureInPicture.isActive,
                                            transitioning: transitioningFullscreen)
        if window.level != level { window.level = level }
    }

    private func updateMinimum() {
        guard let window else { return }
        let layout = videoLayout(for: window)
        let emptyMinimum = NSSize(width: 560, height: 360)
        let loadingMinimum = NSSize(width: 260, height: 240)
        let minimum = layout?.minimumContentSize ?? (model.session.state == .empty ? emptyMinimum : loadingMinimum)
        window.contentMinSize = minimum
        if layout == nil, !window.styleMask.contains(.fullScreen), let content = window.contentView?.bounds.size,
           content.width < minimum.width || content.height < minimum.height {
            window.setContentSize(NSSize(width: max(content.width, minimum.width), height: max(content.height, minimum.height)))
        }
    }

    private func videoLayout(for window: NSWindow) -> VideoWindowLayout? {
        guard model.session.isReady, let size = model.session.displaySize,
              let screen = window.screen ?? NSScreen.main else { return nil }
        return VideoWindowLayout(videoSize: size, sidebarWidth: 0, controlsHeight: 0,
                                 available: window.contentRect(forFrameRect: screen.visibleFrame).size, minimumVideoHeight: 220)
    }

    private func presentationChanged(visible: Bool) {
        chromeVisible = visible
        applyWindowChrome()
    }

    private func applyWindowChrome() {
        guard let window, !transitioningFullscreen, !window.styleMask.contains(.fullScreen) else { return }
        window.titleVisibility = .hidden
        window.standardWindowButton(.documentIconButton)?.isHidden = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = !chromeVisible
        }
    }

    private func scheduleWindowFit() {
        layoutTask?.cancel()
        layoutTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            self.layoutTask = nil
            self.fitWindowToVideo()
        }
    }

    private func fitWindowToVideo() {
        guard let window, !transitioningFullscreen, !window.styleMask.contains(.fullScreen), !window.inLiveResize else { return }
        updateMinimum()
        guard let layout = videoLayout(for: window), let screen = window.screen ?? NSScreen.main else { return }
        let size = layout.fittedContentSize(longEdge: preferredLongEdge)
        let frameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
        let visible = screen.visibleFrame
        let frame = window.frame
        let origin = NSPoint(x: max(visible.minX, min(frame.minX, visible.maxX - frameSize.width)),
                             y: max(visible.minY, min(frame.maxY - frameSize.height, visible.maxY - frameSize.height)))
        guard abs(frame.width - frameSize.width) > 0.5 || abs(frame.height - frameSize.height) > 0.5 else { return }
        applyingWindowFit = true
        window.setFrame(NSRect(origin: origin, size: frameSize), display: true)
        applyingWindowFit = false
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard !applyingWindowFit, !transitioningFullscreen, !sender.styleMask.contains(.fullScreen) else { return frameSize }
        let proposed = sender.contentRect(forFrameRect: NSRect(origin: .zero, size: frameSize)).size
        guard let layout = videoLayout(for: sender) else {
            // Keep the user's chosen scale when they resize the initial window.
            if sender.inLiveResize { preferredLongEdge = max(proposed.width, proposed.height) }
            return frameSize
        }
        let current = sender.contentRect(forFrameRect: sender.frame).size
        preferredLongEdge = layout.longEdge(forResizeFrom: current, to: proposed)
        let fitted = layout.fittedContentSize(longEdge: preferredLongEdge)
        return sender.frameRect(forContentRect: NSRect(origin: .zero, size: fitted)).size
    }

    func windowDidEndLiveResize(_ notification: Notification) { scheduleWindowFit() }
    func windowDidChangeScreen(_ notification: Notification) { scheduleWindowFit() }

    func application(_ application: NSApplication, open urls: [URL]) {
        model.open(urls)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func windowWillClose(_ notification: Notification) {
        frameCaptureTask?.cancel()
        pictureInPictureErrorObserver?.cancel()
        pictureInPicture.stop()
        infoURL?.cancel()
        infoDisplaySize?.cancel()
        infoPanel?.close()
        settingsWindow?.close()
        aboutWindow?.close()
        helpWindow?.close()
        model.close()
    }
    func applicationWillTerminate(_ notification: Notification) {
        frameCaptureTask?.cancel()
        pictureInPictureErrorObserver?.cancel()
        pictureInPicture.stop()
        infoPanel?.cancelLoading()
        model.close()
    }
    func windowWillEnterFullScreen(_ notification: Notification) {
        transitioningFullscreen = true
        applyWindowLevel()
    }
    func windowDidEnterFullScreen(_ notification: Notification) { transitioningFullscreen = false; model.fullscreen = true; applyWindowLevel() }
    func windowWillExitFullScreen(_ notification: Notification) {
        transitioningFullscreen = true
        applyWindowLevel()
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        transitioningFullscreen = false
        model.fullscreen = false
        applyWindowChrome()
        applyWindowLevel()
        scheduleWindowFit()
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { transitioningFullscreen = false; applyWindowLevel(); scheduleWindowFit() }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { transitioningFullscreen = false; applyWindowLevel() }

    private func buildMenu() {
        let menu = NSMenu()
        let app = NSMenu(title: name)
        app.addItem(item(String(format: PlayerText.string("About %@"), name), action: #selector(about)))
        app.addItem(.separator())
        let settingsItem = item(PlayerText.string("Settings…"), action: #selector(openSettings), key: ",")
        app.addItem(settingsItem)
        openSettingsItem = settingsItem
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: String(format: PlayerText.string("Hide %@"), name), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: String(format: PlayerText.string("Quit %@"), name), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        addMenu(app, to: menu)

        let file = NSMenu(title: PlayerText.string("File"))
        file.addItem(item(PlayerText.string("Open Video…"), action: #selector(openVideo), key: "o"))
        let recent = NSMenu(title: PlayerText.string("Open Recent"))
        recent.delegate = self
        recentMenu = recent
        menuNeedsUpdate(recent)
        addMenu(recent, to: file)
        file.addItem(item(PlayerText.string("Add Videos…"), action: #selector(addVideos), key: "o", modifiers: [.command, .shift]))
        file.addItem(.separator())
        file.addItem(item(PlayerText.string("Previous video"), action: #selector(previous), key: "["))
        file.addItem(item(PlayerText.string("Next video"), action: #selector(next), key: "]"))
        file.addItem(.separator())
        let markers = NSMenu(title: PlayerText.string("Marker Data"))
        markers.addItem(item(PlayerText.string("Connect Marker Database…"), action: #selector(openDatabase)))
        markers.addItem(item(PlayerText.string("Refresh markers"), action: #selector(refreshDatabase)))
        markers.addItem(item(PlayerText.string("Disconnect database"), action: #selector(disconnectDatabase)))
        addMenu(markers, to: file)
        file.addItem(.separator())
        file.addItem(NSMenuItem(title: PlayerText.string("Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        addMenu(file, to: menu)

        let edit = NSMenu(title: PlayerText.string("Edit"))
        for (title, action, key) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                                     ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(NSMenuItem(title: PlayerText.string(title), action: action, keyEquivalent: key))
        }
        addMenu(edit, to: menu)

        let playback = NSMenu(title: PlayerText.string("Playback"))
        playback.addItem(item(titleWithKey("Play", "Space"), action: #selector(togglePlayback)))
        playback.addItem(item(titleWithKey("Back 5 seconds", "J"), action: #selector(backFive)))
        playback.addItem(item(titleWithKey("Forward 5 seconds", "L"), action: #selector(forwardFive)))
        playback.addItem(item(titleWithKey("Go to Start", "⌥←"), action: #selector(goToStart)))
        playback.addItem(item(titleWithKey("Go to End", "⌥→"), action: #selector(goToEnd)))
        playback.addItem(.separator())
        playback.addItem(item(titleWithKey("Previous frame", "←"), action: #selector(previousFrame)))
        playback.addItem(item(titleWithKey("Next frame", "→"), action: #selector(nextFrame)))
        playback.addItem(item(titleWithKey("Previous 5 Frames", "⇧←"), action: #selector(previousFiveFrames)))
        playback.addItem(item(titleWithKey("Next 5 Frames", "⇧→"), action: #selector(nextFiveFrames)))
        playback.addItem(.separator())
        playback.addItem(item(PlayerText.string("Jump to Time…"), action: #selector(requestTimeJump), key: "j"))
        playback.addItem(item(PlayerText.string("Copy confirmed time"), action: #selector(copyTime)))
        playback.addItem(.separator())
        let speed = NSMenu(title: PlayerText.string("Playback speed"))
        for rate: Float in [0.5, 0.75, 1, 1.25, 1.5, 2] {
            let entry = item("\(rate.formatted(.number.precision(.fractionLength(0...2)).locale(model.language.locale)))×", action: #selector(setSpeed(_:)))
            entry.representedObject = NSNumber(value: rate)
            speed.addItem(entry)
        }
        addMenu(speed, to: playback)
        let mode = NSMenu(title: PlayerText.string("Playback Mode"))
        for choice in PlaybackMode.allCases {
            let entry = item(PlayerText.string(choice.titleKey), action: #selector(setPlaybackMode(_:)))
            entry.representedObject = choice.rawValue
            mode.addItem(entry)
        }
        addMenu(mode, to: playback)
        let range = NSMenu(title: PlayerText.string("Range Loop"))
        range.addItem(item(PlayerText.string("Set Point A"), action: #selector(setRangeStart)))
        range.addItem(item(PlayerText.string("Set Point B"), action: #selector(setRangeEnd)))
        range.addItem(.separator())
        range.addItem(item(PlayerText.string("Enable Range Loop"), action: #selector(toggleRangeLoop)))
        range.addItem(item(PlayerText.string("Clear Range"), action: #selector(clearRangeLoop)))
        addMenu(range, to: playback)
        playback.addItem(.separator())
        playback.addItem(item(PlayerText.string("Remember Playback Position"), action: #selector(toggleRememberPosition)))
        playback.addItem(item(PlayerText.string("Restart from Beginning"), action: #selector(restartFromBeginning)))
        addMenu(playback, to: menu)

        let video = NSMenu(title: PlayerText.string("Video"))
        video.addItem(item(PlayerText.string("Save Current Frame…"), action: #selector(saveCurrentFrame), key: "s", modifiers: [.command, .shift]))
        video.addItem(item(PlayerText.string("Copy Current Frame"), action: #selector(copyCurrentFrame), key: "c", modifiers: [.command, .option]))
        video.addItem(.separator())
        video.addItem(item(PlayerText.string("Picture in Picture"), action: #selector(togglePictureInPicture)))
        video.addItem(.separator())
        video.addItem(item(PlayerText.string("Rotate Left"), action: #selector(rotateLeft), key: "r", modifiers: [.command, .option, .shift]))
        video.addItem(item(PlayerText.string("Rotate Right"), action: #selector(rotateRight), key: "r", modifiers: [.command, .option]))
        video.addItem(item(PlayerText.string("Restore Orientation"), action: #selector(resetRotation)))
        addMenu(video, to: menu)

        let audio = NSMenu(title: PlayerText.string("Audio"))
        audio.delegate = self
        audioMenu = audio
        menuNeedsUpdate(audio)
        addMenu(audio, to: menu)

        let subtitles = NSMenu(title: PlayerText.string("Subtitles"))
        subtitles.delegate = self
        subtitleMenu = subtitles
        menuNeedsUpdate(subtitles)
        addMenu(subtitles, to: menu)

        let view = NSMenu(title: PlayerText.string("View"))
        view.addItem(item(PlayerText.string("Show Sidebar"), action: #selector(toggleSidebar), key: "s", modifiers: [.command, .option]))
        view.addItem(item(PlayerText.string("Show Filmstrip"), action: #selector(toggleFilmstrip), key: "f", modifiers: [.command, .option]))
        let rangeMenu = NSMenu(title: PlayerText.string("Filmstrip Range"))
        for range in FilmstripRange.allCases {
            let entry = item(PlayerText.string(range.titleKey), action: #selector(setFilmstripRange(_:)))
            entry.representedObject = range.rawValue
            rangeMenu.addItem(entry)
        }
        addMenu(rangeMenu, to: view)
        view.addItem(item(PlayerText.string("Show Playlist"), action: #selector(togglePlaylist), key: "l", modifiers: [.command, .option]))
        view.addItem(item(PlayerText.string("Show Marker Pane"), action: #selector(showMarkerPane)))
        view.addItem(.separator())
        view.addItem(item(PlayerText.string("Show Timeline Markers"), action: #selector(toggleTimelineMarkers)))
        let timeMenu = NSMenu(title: PlayerText.string("Time Display"))
        for choice in TimeDisplayMode.allCases {
            let entry = item(PlayerText.string(choice.titleKey), action: #selector(setTimeDisplay(_:)))
            entry.representedObject = choice.rawValue
            timeMenu.addItem(entry)
        }
        addMenu(timeMenu, to: view)
        view.addItem(.separator())
        view.addItem(item(PlayerText.string("Always on Top"), action: #selector(toggleAlwaysOnTop)))
        view.addItem(.separator())
        for sizeAction in VideoWindowSizeAction.allCases {
            let entry = item(PlayerText.string(sizeAction.titleKey), action: #selector(applyWindowSize(_:)), key: sizeAction.keyEquivalent)
            entry.representedObject = sizeAction.rawValue
            view.addItem(entry)
        }
        view.addItem(.separator())
        view.addItem(item(PlayerText.string("Fit Window to Video"), action: #selector(fitVideoWindow)))
        view.addItem(item(PlayerText.string("Full Screen"), action: #selector(fullscreen), key: "f", modifiers: [.command, .control]))
        addMenu(view, to: menu)

        let language = NSMenu(title: PlayerText.string("Language"))
        for (choice, title) in [(PlayerLanguage.system, PlayerText.string("Follow System")), (.english, "English"), (.simplifiedChinese, "简体中文"), (.traditionalChinese, "繁體中文"), (.japanese, "日本語")] {
            let entry = item(title, action: #selector(changeLanguage(_:)))
            entry.representedObject = choice.rawValue
            language.addItem(entry)
        }
        addMenu(language, to: menu)

        let window = NSMenu(title: PlayerText.string("Window"))
        window.addItem(NSMenuItem(title: PlayerText.string("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        window.addItem(.separator())
        window.addItem(item(PlayerText.string("Show Video Info…"), action: #selector(toggleVideoInfo), key: "i"))
        addMenu(window, to: menu)
        let help = NSMenu(title: PlayerText.string("Help"))
        help.addItem(item(PlayerAppBrand.helpTitle, action: #selector(openHelp)))
        help.addItem(item(PlayerText.string("Check for Updates…"), action: #selector(checkForUpdates)))
        help.addItem(.separator())
        let compatibilityCopy = StandaloneCompatibility.copy(model.language)
        help.addItem(item(compatibilityCopy.check, action: #selector(openComponentSettings)))
        help.addItem(item(compatibilityCopy.download + "…", action: #selector(chooseCompatibilityEngine)))
        addMenu(help, to: menu)
        NSApp.mainMenu = menu
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
    }

    private func titleWithKey(_ key: String, _ shortcut: String) -> String {
        "\(PlayerText.string(key)) (\(shortcut))"
    }

    private func addMenu(_ submenu: NSMenu, to parent: NSMenu) {
        let entry = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        entry.submenu = submenu
        parent.addItem(entry)
    }

    private func item(_ title: String, action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private func updateRecentMenu(_ menu: NSMenu, urls: [URL], enabled: Bool) {
        let urls = enabled ? urls : []
        menu.removeAllItems()
        if urls.isEmpty {
            let empty = NSMenuItem(title: PlayerText.string(enabled ? "No Recent Videos" : "History is disabled"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for url in urls {
            let entry = item(url.lastPathComponent, action: #selector(openRecentItem(_:)))
            entry.representedObject = url.path
            if let reason = model.recentUnavailableReason(for: url) {
                entry.toolTip = PlayerText.string(reason)
            } else {
                entry.toolTip = url.path
            }
            menu.addItem(entry)
        }
        if !urls.isEmpty {
            menu.addItem(.separator())
            if urls.contains(where: { model.recentUnavailableReason(for: $0) != nil }) {
                menu.addItem(item(PlayerText.string("Remove Unavailable Items"), action: #selector(removeUnavailableRecent)))
            }
            menu.addItem(item(PlayerText.string("Clear Recent Videos"), action: #selector(clearRecentItems)))
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === recentMenu {
            updateRecentMenu(menu, urls: model.recentVideos, enabled: model.savesHistory)
            return
        }
        if menu === audioMenu {
            menu.removeAllItems()
            if model.session.audioTracks.isEmpty {
                let unavailable = NSMenuItem(title: PlayerText.string("No Selectable Audio Tracks"), action: nil, keyEquivalent: "")
                unavailable.isEnabled = false
                menu.addItem(unavailable)
            }
            for track in model.session.audioTracks {
                let entry = item(track.title, action: #selector(selectAudioTrack(_:)))
                entry.representedObject = NSNumber(value: track.id)
                menu.addItem(entry)
            }
            menu.addItem(.separator())
            menu.addItem(item(PlayerText.string("Mute"), action: #selector(toggleMute)))
            menu.addItem(item(titleWithKey("Increase Volume", "↑"), action: #selector(increaseVolume)))
            menu.addItem(item(titleWithKey("Decrease Volume", "↓"), action: #selector(decreaseVolume)))
            return
        }
        guard menu === subtitleMenu else { return }
        menu.removeAllItems()
        menu.addItem(item(PlayerText.string("Disable Subtitles"), action: #selector(disableSubtitles)))
        for track in model.session.subtitleTracks {
            let entry = item(track.title, action: #selector(selectSubtitle(_:)))
            entry.representedObject = NSNumber(value: track.id)
            menu.addItem(entry)
        }
        if let file = model.session.externalSubtitleURL {
            menu.addItem(item(file.lastPathComponent, action: #selector(selectExternalSubtitle)))
        }
        menu.addItem(.separator())
        menu.addItem(item(PlayerText.string("Add Subtitle File…"), action: #selector(chooseSubtitle)))
        menu.addItem(.separator())
        menu.addItem(item(PlayerText.string("Advance Subtitles by 0.1s"), action: #selector(advanceSubtitles)))
        menu.addItem(item(PlayerText.string("Delay Subtitles by 0.1s"), action: #selector(delaySubtitles)))
        menu.addItem(item(PlayerText.string("Reset Subtitle Sync"), action: #selector(resetSubtitleSync)))
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleSidebar):
            menuItem.title = PlayerText.string(model.showSidebar ? "Hide Sidebar" : "Show Sidebar")
        case #selector(toggleFilmstrip):
            menuItem.title = PlayerText.string(model.showFilmstrip ? "Hide Filmstrip" : "Show Filmstrip")
        case #selector(setFilmstripRange(_:)):
            menuItem.state = (menuItem.representedObject as? String) == model.filmstripRange.rawValue ? .on : .off
            return model.session.isReady
        case #selector(togglePlaylist):
            menuItem.title = PlayerText.string(model.isPlaylistVisible ? "Hide Playlist" : "Show Playlist")
        case #selector(toggleTimelineMarkers):
            menuItem.state = model.showTimelineMarkers ? .on : .off
            return model.catalogURL != nil
        case #selector(fullscreen):
            menuItem.title = PlayerText.string(model.fullscreen ? "Exit Full Screen" : "Enter Full Screen")
        case #selector(fitVideoWindow):
            return model.session.isReady && model.session.presentationSize != nil && !model.fullscreen
        case #selector(applyWindowSize(_:)):
            return model.session.isReady && model.session.displaySize != nil && !model.fullscreen && !transitioningFullscreen
        case #selector(toggleAlwaysOnTop):
            menuItem.state = model.windowAlwaysOnTop ? .on : .off
        case #selector(setPlaybackMode(_:)):
            menuItem.state = (menuItem.representedObject as? String) == model.playbackMode.rawValue ? .on : .off
        case #selector(setTimeDisplay(_:)):
            menuItem.state = (menuItem.representedObject as? String) == model.timeDisplay.rawValue ? .on : .off
        case #selector(requestTimeJump):
            return model.session.isReady
        case #selector(previousFiveFrames), #selector(nextFiveFrames):
            return model.session.canStep
        case #selector(goToStart), #selector(goToEnd):
            return model.session.isReady && !model.session.isSeeking && model.session.activeScrub == nil
        case #selector(increaseVolume), #selector(decreaseVolume):
            return model.session.isReady
        case #selector(setRangeStart):
            return model.session.isReady && !model.session.isSeeking && model.session.activeScrub == nil
        case #selector(setRangeEnd):
            return model.session.isReady && !model.session.isSeeking && model.session.activeScrub == nil
                && model.session.rangeStart != nil
        case #selector(toggleRangeLoop):
            menuItem.state = model.session.isRangeLoopActive ? .on : .off
            return model.session.isReady && model.session.playbackRange != nil
                && !model.session.isRangeLoopSuppressed
        case #selector(clearRangeLoop):
            return model.session.rangeStart != nil || model.session.rangeEnd != nil
        case #selector(toggleVideoInfo):
            menuItem.title = PlayerText.string(infoPanel?.isVisible == true ? "Hide Video Info" : "Show Video Info…")
            return infoPanel?.isVisible == true || model.session.isReady
        case #selector(openSettings):
            menuItem.title = PlayerText.string("Settings…")
        case #selector(openRecentItem(_:)):
            return model.savesHistory
        case #selector(clearRecentItems), #selector(removeUnavailableRecent):
            return !model.recentVideos.isEmpty
        case #selector(saveCurrentFrame), #selector(copyCurrentFrame):
            return model.session.canCaptureCurrentFrame && frameCaptureTask == nil
        case #selector(togglePictureInPicture):
            let title = pictureInPicture.isActive ? "Exit Picture in Picture" :
                (pictureInPicture.subtitleNotice == nil ? "Picture in Picture" : "Picture in Picture (without external subtitles)")
            menuItem.title = PlayerText.string(title)
            menuItem.state = pictureInPicture.isActive ? .on : .off
            menuItem.toolTip = pictureInPicture.isActive ? nil :
                (pictureInPicture.unavailabilityReason ?? pictureInPicture.subtitleNotice).map { PlayerText.string($0) }
            return pictureInPicture.canToggle
        case #selector(toggleRememberPosition):
            menuItem.state = model.canRememberPlaybackPosition ? .on : .off
            return model.savesHistory
        case #selector(restartFromBeginning):
            return model.session.isReady && !model.session.isSeeking && model.session.activeScrub == nil
        case #selector(selectAudioTrack(_:)):
            guard let index = (menuItem.representedObject as? NSNumber)?.intValue else { return false }
            menuItem.state = model.session.selectedAudioTrackID == index ? .on : .off
            return model.session.isReady && model.session.audioTracks.contains { $0.id == index }
        case #selector(rotateLeft), #selector(rotateRight), #selector(chooseSubtitle):
            return model.session.isReady
        case #selector(resetRotation):
            return model.session.isReady && model.session.rotationQuarterTurns != 0
        case #selector(disableSubtitles):
            menuItem.state = model.session.subtitleSelection == .off ? .on : .off
            return model.session.isReady
        case #selector(selectSubtitle(_:)):
            let index = (menuItem.representedObject as? NSNumber)?.intValue
            menuItem.state = index.map { model.session.subtitleSelection == .embedded($0) } == true ? .on : .off
            return model.session.isReady
        case #selector(selectExternalSubtitle):
            menuItem.state = model.session.subtitleSelection == .external ? .on : .off
            return model.session.isReady && model.session.externalSubtitleURL != nil
        case #selector(advanceSubtitles), #selector(delaySubtitles), #selector(resetSubtitleSync):
            return model.session.isReady && model.session.subtitleSelection == .external
        case #selector(showMarkerPane):
            menuItem.title = PlayerText.string(model.isMarkerPaneVisible ? "Hide Marker Pane" : "Show Marker Pane")
            menuItem.state = model.isMarkerPaneVisible ? .on : .off
        case #selector(refreshDatabase), #selector(disconnectDatabase): return model.catalogURL != nil
        case #selector(previous): return model.canNavigate(-1)
        case #selector(next): return model.canNavigate(1)
        case #selector(togglePlayback):
            menuItem.title = "\(PlayerText.string(model.session.isPlaying ? "Pause" : "Play")) (Space)"
            return model.session.isReady && !model.session.isSeeking && model.session.activeScrub == nil
        case #selector(previousFrame), #selector(nextFrame): return model.session.canStep
        case #selector(backFive), #selector(forwardFive): return model.session.isReady
        case #selector(copyTime): return model.session.isReady && !model.session.isSeeking && model.session.activeScrub == nil
        case #selector(toggleMute):
            menuItem.title = "\(PlayerText.string(model.session.isMuted ? "Unmute" : "Mute")) (M)"
            return model.session.isReady
        case #selector(setSpeed(_:)):
            menuItem.state = (menuItem.representedObject as? NSNumber)?.floatValue == model.session.rate ? .on : .off
        case #selector(changeLanguage(_:)):
            menuItem.state = (menuItem.representedObject as? String) == model.language.rawValue ? .on : .off
        default: break
        }
        return true
    }

    @objc private func openVideo() { model.chooseVideo() }
    @objc private func openComponentSettings() { model.settingsSection = .components; openSettings() }
    @objc private func chooseCompatibilityEngine() {
        openComponentSettings()
        if model.compatibilityEngineStatus != .ready { model.chooseCompatibilityEngine() }
    }
    @objc private func addVideos() { model.chooseVideosForPlaylist() }
    @objc private func previous() { model.navigate(-1) }
    @objc private func next() { model.navigate(1) }
    @objc private func openDatabase() { model.chooseCatalog() }
    @objc private func refreshDatabase() { model.refreshMarkers() }
    @objc private func disconnectDatabase() { model.disconnectCatalog() }
    @objc private func fullscreen() {
        guard !transitioningFullscreen else { return }
        window?.toggleFullScreen(nil)
    }
    @objc private func fitVideoWindow() { fitWindowToVideo() }
    @objc private func toggleRememberPosition() {
        guard model.savesHistory else { return }
        model.remembersPlaybackPosition.toggle()
    }
    @objc private func restartFromBeginning() { model.restartFromBeginning() }
    @objc private func selectAudioTrack(_ sender: NSMenuItem) {
        if let index = (sender.representedObject as? NSNumber)?.intValue { model.session.selectAudioTrack(index) }
    }
    @objc private func togglePictureInPicture() { pictureInPicture.toggle() }
    @objc private func saveCurrentFrame() { captureFrame(copy: false) }
    @objc private func copyCurrentFrame() { captureFrame(copy: true) }

    private func captureFrame(copy: Bool) {
        guard frameCaptureTask == nil, model.session.canCaptureCurrentFrame else { return }
        frameCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.frameCaptureTask = nil }
            do {
                let capture = try await self.model.session.captureCurrentFrame()
                try Task.checkCancellation()
                let data = try await Task.detached(priority: .userInitiated) { try capture.pngData() }.value
                try Task.checkCancellation()
                if copy {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setData(data, forType: .png)
                } else {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.png]
                    panel.canCreateDirectories = true
                    panel.isExtensionHidden = false
                    let timestamp = PlayerTime.code(capture.actualTime).replacingOccurrences(of: ":", with: "-")
                    panel.nameFieldStringValue = "\(capture.url.deletingPathExtension().lastPathComponent)-\(timestamp).png"
                    guard panel.runModal() == .OK, let url = panel.url, !Task.isCancelled else { return }
                    // The original media must never be overwritten by a screenshot.
                    guard url.resolvingSymlinksInPath() != capture.url.resolvingSymlinksInPath() else {
                        self.showFrameCaptureError()
                        return
                    }
                    try data.write(to: url, options: .atomic)
                }
            } catch is CancellationError {
                return
            } catch {
                self.showFrameCaptureError()
            }
        }
    }

    private func showFrameCaptureError() {
        let alert = NSAlert()
        alert.messageText = PlayerText.string("Unable to Capture Current Frame")
        alert.informativeText = PlayerText.string("Try another frame or choose a different save location.")
        alert.runModal()
    }

    @objc private func rotateLeft() { model.session.rotateVideo(by: -1) }
    @objc private func rotateRight() { model.session.rotateVideo(by: 1) }
    @objc private func resetRotation() { model.session.resetVideoRotation() }
    @objc private func chooseSubtitle() { model.session.chooseSubtitleFile() }
    @objc private func disableSubtitles() { model.session.disableSubtitles() }
    @objc private func selectSubtitle(_ sender: NSMenuItem) {
        if let index = (sender.representedObject as? NSNumber)?.intValue { model.session.selectEmbeddedSubtitle(index) }
    }
    @objc private func selectExternalSubtitle() { model.session.selectExternalSubtitle() }
    @objc private func advanceSubtitles() { model.session.adjustSubtitleDelay(by: -0.1) }
    @objc private func delaySubtitles() { model.session.adjustSubtitleDelay(by: 0.1) }
    @objc private func resetSubtitleSync() { model.session.resetSubtitleDelay() }
    @objc private func toggleSidebar() { model.toggleSidebar() }
    @objc private func toggleFilmstrip() { model.showFilmstrip.toggle() }
    @objc private func setFilmstripRange(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let range = FilmstripRange(rawValue: raw) else { return }
        model.filmstripRange = range
        model.showFilmstrip = true
    }
    @objc private func togglePlaylist() { model.togglePlaylist() }
    @objc private func showMarkerPane() { model.toggleMarkerPane() }
    @objc private func toggleTimelineMarkers() { model.showTimelineMarkers.toggle() }
    @objc private func togglePlayback() { model.session.togglePlayback() }
    @objc private func backFive() { model.session.skip(by: -5) }
    @objc private func forwardFive() { model.session.skip(by: 5) }
    @objc private func previousFrame() { model.session.step(by: -1) }
    @objc private func nextFrame() { model.session.step(by: 1) }
    @objc private func toggleMute() { model.session.setMuted(!model.session.isMuted) }
    @objc private func setSpeed(_ sender: NSMenuItem) {
        if let rate = sender.representedObject as? NSNumber { model.session.setRate(rate.floatValue) }
    }
    @objc private func changeLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let choice = PlayerLanguage(rawValue: raw) else { return }
        model.language = choice
        settingsWindow?.title = PlayerText.string("Settings")
        aboutWindow?.refreshTitle()
        helpWindow?.refreshTitle()
        infoPanel?.refreshTitle()
        buildMenu()
    }

    // MARK: - Build 14 commands

    @objc private func openSettings() {
        model.refreshCompatibilityEngineStatus()
        if let settingsWindow {
            settingsWindow.title = PlayerText.string("Settings")
            settingsWindow.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingView(rootView: SettingsView(model: model))
        host.layoutSubtreeIfNeeded()
        let fitted = host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: max(760, fitted.width), height: max(560, fitted.height)),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = PlayerText.string("Settings")
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(PlayerPalette.chrome)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentView = host
        window.center()
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func openRecentItem(_ sender: NSMenuItem) {
        guard model.savesHistory, let path = sender.representedObject as? String else { return }
        let url = URL(fileURLWithPath: path)
        if let reason = model.openRecent(url) {
            presentRecentFailure(url: url, reason: reason)
        }
    }

    private func presentRecentFailure(url: URL, reason: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = url.lastPathComponent
        alert.informativeText = PlayerText.string(reason)
        // OK is the first (default) button so Return never deletes the record by accident.
        alert.addButton(withTitle: PlayerText.string("OK"))
        alert.addButton(withTitle: PlayerText.string("Remove from Recent Videos"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            Task { @MainActor [weak self] in self?.model.removeRecent(url) }
        }
    }

    @objc private func removeUnavailableRecent() {
        for url in model.recentVideos where model.recentUnavailableReason(for: url) != nil {
            model.removeRecent(url)
        }
    }

    @objc private func clearRecentItems() { model.clearRecent() }

    @objc private func goToStart() { model.session.seek(to: 0, resumePlayback: false) }
    @objc private func goToEnd() { model.session.seek(to: model.session.duration, resumePlayback: false) }
    @objc private func previousFiveFrames() { model.session.step(by: -5) }
    @objc private func nextFiveFrames() { model.session.step(by: 5) }
    @objc private func requestTimeJump() { model.requestTimeJump() }

    @objc private func setPlaybackMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = PlaybackMode(rawValue: raw) else { return }
        model.playbackMode = mode
    }

    @objc private func setTimeDisplay(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = TimeDisplayMode(rawValue: raw) else { return }
        model.timeDisplay = mode
    }

    @objc private func increaseVolume() { model.session.adjustVolume(by: 0.05) }
    @objc private func decreaseVolume() { model.session.adjustVolume(by: -0.05) }

    @objc private func setRangeStart() { model.session.setRangeStart() }
    @objc private func setRangeEnd() { model.session.setRangeEnd() }
    @objc private func toggleRangeLoop() { model.session.setRangeLoopActive(!model.session.isRangeLoopActive) }
    @objc private func clearRangeLoop() { model.session.clearPlaybackRange() }

    @objc private func toggleAlwaysOnTop() { model.windowAlwaysOnTop.toggle() }

    @objc private func applyWindowSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = VideoWindowSizeAction(rawValue: raw),
              let window, !model.fullscreen, !transitioningFullscreen, !window.styleMask.contains(.fullScreen),
              let layout = videoLayout(for: window), let display = model.session.displaySize else { return }
        let displayLongEdge = max(display.width, display.height)
        let longEdge = layout.longEdge(for: action, displayLongEdge: displayLongEdge, backingScale: window.backingScaleFactor)
        guard longEdge.isFinite, longEdge > 0 else { return }
        preferredLongEdge = longEdge
        fitWindowToVideo()
    }

    @objc private func toggleVideoInfo() {
        if infoPanel?.isVisible == true {
            infoPanel?.close()
            return
        }
        guard model.session.isReady, let url = model.session.url else { return }
        let panel = infoPanel ?? VideoInfoPanelController()
        infoPanel = panel
        panel.show(for: url)
        // The panel may be opened after a rotation already happened, so seed it
        // with the size that is on screen right now instead of the encoded one.
        syncInfoDisplaySize()
    }

    /// Keeps the information panel's display resolution and aspect ratio tied to
    /// what the window shows, including quarter-turn rotations and file switches.
    private func syncInfoDisplaySize() {
        infoPanel?.updateDisplaySize(model.session.displaySize)
    }
    @objc private func copyTime() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(PlayerTime.code(model.session.confirmedTime), forType: .string)
    }

    @objc private func checkForUpdates() { updateChecker.check(manual: true, window: NSApp.keyWindow ?? window) }

    @objc private func openHelp() {
        let panel = helpWindow ?? HelpWindow(model: model)
        helpWindow = panel
        panel.refreshTitle()
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func about() {
        let panel = aboutWindow ?? AboutWindow(model: model)
        aboutWindow = panel
        panel.refreshTitle()
        panel.makeKeyAndOrderFront(nil)
    }
}
