import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import NextFramePlayerKit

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
    private var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "NextFramePlayer" }

    init(model: PlayerModel) {
        self.model = model
        self.pictureInPicture = PlaybackPictureInPicture(session: model.session)
        super.init()
    }

    convenience override init() { self.init(model: PlayerModel()) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        let window = makeWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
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
            window?.title = url?.lastPathComponent ?? self?.name ?? "NextFramePlayer"
            // A represented URL creates a document proxy icon in the titlebar.
            // The file name is rendered by RootView instead.
            window?.representedURL = nil
            window?.standardWindowButton(.documentIconButton)?.isHidden = true
        }
        presentationObserver = model.session.$state.combineLatest(model.session.$presentationSize, model.session.$rotationQuarterTurns).sink { [weak self] _ in
            self?.scheduleWindowFit()
        }
        return window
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
    func windowWillClose(_ notification: Notification) { frameCaptureTask?.cancel(); pictureInPictureErrorObserver?.cancel(); pictureInPicture.stop(); model.close() }
    func applicationWillTerminate(_ notification: Notification) { frameCaptureTask?.cancel(); pictureInPictureErrorObserver?.cancel(); pictureInPicture.stop(); model.close() }
    func windowWillEnterFullScreen(_ notification: Notification) { transitioningFullscreen = true }
    func windowDidEnterFullScreen(_ notification: Notification) { transitioningFullscreen = false; model.fullscreen = true }
    func windowWillExitFullScreen(_ notification: Notification) { transitioningFullscreen = true }
    func windowDidExitFullScreen(_ notification: Notification) { transitioningFullscreen = false; model.fullscreen = false; applyWindowChrome(); scheduleWindowFit() }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { transitioningFullscreen = false; scheduleWindowFit() }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { transitioningFullscreen = false }

    private func buildMenu() {
        let menu = NSMenu()
        let app = NSMenu(title: name)
        app.addItem(item("\(PlayerText.string("About")) \(name)", action: #selector(about)))
        app.addItem(item(PlayerText.string("Copy Version"), action: #selector(copyVersion)))
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: PlayerText.string("Hide"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        app.addItem(NSMenuItem(title: PlayerText.string("Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        addMenu(app, to: menu)

        let file = NSMenu(title: PlayerText.string("File"))
        file.addItem(item(PlayerText.string("Open Video…"), action: #selector(openVideo), key: "o"))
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
        playback.addItem(item(PlayerText.string("Play"), action: #selector(togglePlayback)))
        playback.addItem(item(PlayerText.string("Back 5 seconds"), action: #selector(backFive)))
        playback.addItem(item(PlayerText.string("Forward 5 seconds"), action: #selector(forwardFive)))
        playback.addItem(.separator())
        playback.addItem(item(PlayerText.string("Previous frame"), action: #selector(previousFrame)))
        playback.addItem(item(PlayerText.string("Next frame"), action: #selector(nextFrame)))
        playback.addItem(item(PlayerText.string("Copy confirmed time"), action: #selector(copyTime)))
        playback.addItem(.separator())
        let speed = NSMenu(title: PlayerText.string("Playback speed"))
        for rate: Float in [0.5, 0.75, 1, 1.25, 1.5, 2] {
            let entry = item("\(rate.formatted(.number.precision(.fractionLength(0...2)).locale(model.language.locale)))×", action: #selector(setSpeed(_:)))
            entry.representedObject = NSNumber(value: rate)
            speed.addItem(entry)
        }
        addMenu(speed, to: playback)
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
        view.addItem(.separator())
        view.addItem(item(PlayerText.string("Fit Window to Video"), action: #selector(fitVideoWindow)))
        view.addItem(item(PlayerText.string("Full Screen"), action: #selector(fullscreen), key: "f", modifiers: [.command, .control]))
        addMenu(view, to: menu)

        let language = NSMenu(title: PlayerText.string("Language"))
        for (choice, title) in [(PlayerLanguage.system, PlayerText.string("Follow System")), (.english, "English"), (.simplifiedChinese, "简体中文")] {
            let entry = item(title, action: #selector(changeLanguage(_:)))
            entry.representedObject = choice.rawValue
            language.addItem(entry)
        }
        addMenu(language, to: menu)

        let window = NSMenu(title: PlayerText.string("Window"))
        window.addItem(NSMenuItem(title: PlayerText.string("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        addMenu(window, to: menu)
        NSApp.windowsMenu = window
        NSApp.mainMenu = menu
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

    func menuNeedsUpdate(_ menu: NSMenu) {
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
            menuItem.state = model.remembersPlaybackPosition ? .on : .off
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
            menuItem.title = PlayerText.string(model.session.isPlaying ? "Pause" : "Play")
            return model.session.isReady && !model.session.isSeeking && model.session.activeScrub == nil
        case #selector(previousFrame), #selector(nextFrame): return model.session.canStep
        case #selector(backFive), #selector(forwardFive): return model.session.isReady
        case #selector(copyTime): return model.session.isReady && !model.session.isSeeking && model.session.activeScrub == nil
        case #selector(toggleMute): menuItem.title = PlayerText.string(model.session.isMuted ? "Unmute" : "Mute")
        case #selector(setSpeed(_:)):
            menuItem.state = (menuItem.representedObject as? NSNumber)?.floatValue == model.session.rate ? .on : .off
        case #selector(changeLanguage(_:)):
            menuItem.state = (menuItem.representedObject as? String) == model.language.rawValue ? .on : .off
        default: break
        }
        return true
    }

    @objc private func openVideo() { model.chooseVideo() }
    @objc private func addVideos() { model.chooseVideosForPlaylist() }
    @objc private func previous() { model.navigate(-1) }
    @objc private func next() { model.navigate(1) }
    @objc private func openDatabase() { model.chooseCatalog() }
    @objc private func refreshDatabase() { model.refreshMarkers() }
    @objc private func disconnectDatabase() { model.disconnectCatalog() }
    @objc private func fullscreen() { window?.toggleFullScreen(nil) }
    @objc private func fitVideoWindow() { fitWindowToVideo() }
    @objc private func toggleRememberPosition() { model.remembersPlaybackPosition.toggle() }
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
        buildMenu()
    }
    @objc private func copyTime() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(PlayerTime.code(model.session.confirmedTime), forType: .string)
    }

    @objc private func about() {
        let credits = NSAttributedString(string: "\(PlayerText.string("Fast video browsing for Mac"))\n\nMediaPlayback · Tabler Icons · MIT\nixiehao")
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: name, .credits: credits])
    }

    @objc private func copyVersion() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(name) \(version) (\(build))", forType: .string)
    }
}
