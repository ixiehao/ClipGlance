import AppKit
import AVFoundation
import XCTest
@testable import NextFramePlayerApp
@testable import NextFramePlayerKit

final class VideoWindowLayoutTests: XCTestCase {
    @MainActor
    func testNativeWindowMatchesPresentationWithPanelsAndVideoSwitches() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let primary = environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_VIDEO to a locally generated landscape clip.")
        }
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("A macOS display is required for the native window test.") }
        let domain = "NextFramePlayer.WindowTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        let delegate = PlayerAppDelegate(model: model)
        let window = delegate.makeWindow()
        defer { window.orderOut(nil); model.close(); window.delegate = nil }
        window.orderBack(nil)

        func checkFit(_ label: String, expectedAspect: CGFloat) async throws -> CGSize {
            for _ in 0..<150 {
                window.contentView?.layoutSubtreeIfNeeded()
                if model.session.isReady,
                   let size = model.session.displaySize, abs(size.width / size.height - expectedAspect) < 0.01,
                   let layer = nativeLayer(in: window.contentView),
                   layer.videoRect.width > 0, layer.videoRect.height > 0,
                   let content = window.contentView?.bounds.size,
                   abs(content.width / content.height - expectedAspect) < 0.01,
                   abs(content.width - layer.frame.width) <= 2,
                   abs(content.height - layer.frame.height) <= 2,
                   abs(layer.videoRect.width - layer.bounds.width) <= 2,
                   abs(layer.videoRect.height - layer.bounds.height) <= 2 {
                    print("Window fit \(label): \(layer.bounds.size) video \(layer.videoRect.size)")
                    return layer.frame.size
                }
                try await Task.sleep(for: .milliseconds(30))
            }
            let layer = nativeLayer(in: window.contentView)
            XCTFail("\(label): \(model.session.state), presentation \(String(describing: model.session.presentationSize)), window \(window.frame.size), surface \(String(describing: layer?.bounds)), video \(String(describing: layer?.videoRect))")
            throw NSError(domain: "NextFramePlayer.WindowLayout", code: 1)
        }

        model.open([URL(fileURLWithPath: primary)])
        let landscape = try await checkFit("landscape", expectedAspect: 16.0 / 9)
        let initialFrame = window.frame
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertNil(window.representedURL)
        XCTAssertTrue(window.standardWindowButton(.documentIconButton)?.isHidden ?? true)
        model.showFilmstrip = false
        _ = try await checkFit("filmstrip hidden", expectedAspect: 16.0 / 9)
        model.showSidebar = true
        _ = try await checkFit("sidebar visible", expectedAspect: 16.0 / 9)
        XCTAssertEqual(window.frame, initialFrame)
        let sideContent = try XCTUnwrap(window.contentView)
        let sidePointer = try XCTUnwrap(videoPointer(in: sideContent))
        let sidePoint = NSPoint(x: landscape.width - 80, y: landscape.height / 2)
        let sideHit = sideContent.hitTest(sideContent.superview?.convert(sidePoint, from: nil) ?? sidePoint)
        XCTAssertNotNil(sideHit)
        XCTAssertFalse(sideHit === sidePointer, "The sidebar must retain its own input")
        model.showSidebar = false
        model.showFilmstrip = true
        let restored = try await checkFit("panels restored", expectedAspect: 16.0 / 9)
        XCTAssertEqual(landscape.width, restored.width, accuracy: 2)
        model.filmstripRange = .tenSeconds
        let localRange = try await checkFit("local filmstrip range", expectedAspect: 16.0 / 9)
        XCTAssertEqual(localRange.width, restored.width, accuracy: 2)
        model.filmstripRange = .whole
        let smaller = delegate.windowWillResize(window, to: CGSize(width: window.frame.width - 160, height: window.frame.height))
        window.setFrame(NSRect(origin: window.frame.origin, size: smaller), display: true)
        delegate.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
        let resized = try await checkFit("window resized", expectedAspect: 16.0 / 9)
        XCTAssertEqual(resized.width, restored.width - 160, accuracy: 2)

        let largeFrame = window.frame
        model.showSidebar = true
        model.filmstripRange = .tenSeconds
        let compact = delegate.windowWillResize(window, to: CGSize(width: 392, height: window.frame.height))
        window.setFrame(NSRect(origin: window.frame.origin, size: compact), display: true)
        delegate.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
        let compactVideo = try await checkFit("compact video", expectedAspect: 16.0 / 9)
        for _ in 0..<60 where window.standardWindowButton(.closeButton)?.isHidden != true { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(window.standardWindowButton(.closeButton)?.isHidden == true)
        let compactContent = try XCTUnwrap(window.contentView)
        let compactPointer = try XCTUnwrap(videoPointer(in: compactContent))
        for point in [NSPoint(x: compactVideo.width / 2, y: 55),
                      NSPoint(x: compactVideo.width / 2, y: compactVideo.height - 45),
                      NSPoint(x: compactVideo.width - 40, y: compactVideo.height / 2)] {
            let hit = compactContent.hitTest(compactContent.superview?.convert(point, from: nil) ?? point)
            XCTAssertTrue(hit === compactPointer, "Compact mode should expose the video wherever full chrome would have covered it")
        }
        let progressPoint = NSPoint(x: compactVideo.width / 2, y: 12)
        let progressHit = compactContent.hitTest(compactContent.superview?.convert(progressPoint, from: nil) ?? progressPoint)
        XCTAssertFalse(progressHit === compactPointer, "The compact progress bar retains its own input")
        XCTAssertTrue(model.showSidebar)
        XCTAssertTrue(model.showFilmstrip)
        XCTAssertEqual(model.filmstripRange, .tenSeconds)
        let expanded = delegate.windowWillResize(window, to: largeFrame.size)
        window.setFrame(NSRect(origin: largeFrame.origin, size: expanded), display: true)
        delegate.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
        _ = try await checkFit("restored from compact", expectedAspect: 16.0 / 9)
        for _ in 0..<60 where window.standardWindowButton(.closeButton)?.isHidden == true { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(window.standardWindowButton(.closeButton)?.isHidden == false)
        let restoredContent = try XCTUnwrap(window.contentView)
        let restoredPointer = try XCTUnwrap(videoPointer(in: restoredContent))
        let restoredSidebarPoint = NSPoint(x: resized.width - 80, y: resized.height / 2)
        XCTAssertFalse(restoredContent.hitTest(restoredContent.superview?.convert(restoredSidebarPoint, from: nil) ?? restoredSidebarPoint) === restoredPointer,
                       "Expanding restores the user's visible sidebar")
        model.showSidebar = false
        model.filmstripRange = .whole
        _ = try await checkFit("restored controls", expectedAspect: 16.0 / 9)

        let pointer = try XCTUnwrap(videoPointer(in: window.contentView))
        let start = NSPoint(x: resized.width / 2, y: resized.height / 2)
        let content = try XCTUnwrap(window.contentView)
        let hit = content.hitTest(content.superview?.convert(start, from: nil) ?? start)
        XCTAssertTrue(hit === pointer, "A drag in the video should reach the native pointer surface")
        let controlPoint = NSPoint(x: start.x, y: 26)
        let controlsHit = content.hitTest(content.superview?.convert(controlPoint, from: nil) ?? controlPoint)
        XCTAssertFalse(controlsHit === pointer, "The control deck must receive its own clicks and drags")
        let formerRangeRow = NSPoint(x: start.x, y: 158)
        XCTAssertTrue(content.hitTest(content.superview?.convert(formerRangeRow, from: nil) ?? formerRangeRow) === pointer,
                      "Removing the range row should return that area to the video")
        let dragOrigin = window.frame.origin
        func mouse(_ type: NSEvent.EventType, at point: NSPoint, clicks: Int = 1) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
        }
        pointer.mouseDown(with: try mouse(.leftMouseDown, at: start))
        pointer.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x + 30, y: start.y + 20)))
        pointer.mouseUp(with: try mouse(.leftMouseUp, at: start))
        XCTAssertEqual(window.frame.origin.x, dragOrigin.x + 30, accuracy: 1)
        XCTAssertEqual(window.frame.origin.y, dragOrigin.y + 20, accuracy: 1)
        XCTAssertFalse(model.session.isPlaying)

        let playbackFrame = window.frame
        pointer.mouseDown(with: try mouse(.leftMouseDown, at: start))
        pointer.mouseUp(with: try mouse(.leftMouseUp, at: start))
        for _ in 0..<100 where !model.session.isPlaying { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(model.session.isPlaying, "A click without drag still starts playback")
        let begin = ContinuousClock.now
        let playing = try await checkFit("playing with overlay", expectedAspect: 16.0 / 9)
        XCTAssertEqual(playing.width, resized.width, accuracy: 2)
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        for _ in 0..<35 where window.standardWindowButton(.closeButton)?.isHidden != true { try await Task.sleep(for: .milliseconds(30)) }
        let initialHideTime = begin.duration(to: .now)
        print("Initial playback chrome hidden after \(initialHideTime)")
        XCTAssertLessThan(initialHideTime, .seconds(1), "Initial playback chrome should hide in under one second")
        _ = try await checkFit("playing after idle", expectedAspect: 16.0 / 9)
        XCTAssertEqual(window.frame, playbackFrame)
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertTrue(window.standardWindowButton(.closeButton)?.isHidden == true)
        XCTAssertTrue(window.standardWindowButton(.documentIconButton)?.isHidden ?? true)

        let move = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved,
            location: NSPoint(x: playing.width / 2, y: playing.height / 2), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
        NSApp.sendEvent(move)
        for _ in 0..<30 where window.standardWindowButton(.closeButton)?.isHidden == true { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertTrue(window.standardWindowButton(.closeButton)?.isHidden == false, "Pointer activity should reveal the playback chrome")
        XCTAssertEqual(window.frame, playbackFrame)
        XCTAssertTrue(model.session.isPlaying)

        let tracker = try XCTUnwrap(pointerTracker(in: window.contentView))
        let exit = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseExited, location: NSPoint(x: -10, y: -10),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 2, trackingNumber: 0, userData: nil))
        let exitStart = ContinuousClock.now
        tracker.mouseExited(with: exit)
        for _ in 0..<32 where window.standardWindowButton(.closeButton)?.isHidden != true { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertTrue(window.standardWindowButton(.closeButton)?.isHidden == true, "Controls should hide after the pointer exits")
        print("Playback chrome hidden after pointer exit: \(exitStart.duration(to: .now))")
        XCTAssertLessThan(exitStart.duration(to: .now), .seconds(1))
        XCTAssertEqual(window.frame, playbackFrame)

        NSApp.sendEvent(move)
        for _ in 0..<30 where window.standardWindowButton(.closeButton)?.isHidden == true { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertTrue(window.standardWindowButton(.closeButton)?.isHidden == false)
        let idleStart = ContinuousClock.now
        for _ in 0..<32 where window.standardWindowButton(.closeButton)?.isHidden != true { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertTrue(window.standardWindowButton(.closeButton)?.isHidden == true)
        print("Playback chrome hidden after renewed activity: \(idleStart.duration(to: .now))")
        XCTAssertLessThan(idleStart.duration(to: .now), .seconds(1))

        model.session.togglePlayback()
        _ = try await checkFit("paused", expectedAspect: 16.0 / 9)
        for _ in 0..<30 where window.standardWindowButton(.closeButton)?.isHidden == true { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertEqual(window.frame, playbackFrame)
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertTrue(window.standardWindowButton(.closeButton)?.isHidden == false)

        let beforeRotation = model.session.player.currentTime().seconds
        let priorCommit = model.session.lastCommit
        model.session.rotateVideo(by: 1)
        let rotated = try await checkFit("manual rotation right", expectedAspect: 9.0 / 16)
        XCTAssertEqual(rotated.width, playing.height, accuracy: 2)
        XCTAssertEqual(model.session.player.currentTime().seconds, beforeRotation, accuracy: 0.01)
        XCTAssertEqual(model.session.lastCommit, priorCommit)
        let rotatedLayer = try XCTUnwrap(nativeLayer(in: window.contentView))
        XCTAssertEqual(rotatedLayer.affineTransform().b, -1, accuracy: 0.001)
        model.session.rotateVideo(by: -1)
        _ = try await checkFit("manual rotation restored", expectedAspect: 16.0 / 9)
        XCTAssertEqual(model.session.rotationQuarterTurns, 0)

        let fixtureDirectory = URL(fileURLWithPath: primary).deletingLastPathComponent()
        for (key, name) in [("NEXTFRAMEPLAYER_TEST_PORTRAIT", "h264-portrait-360x640-8s.mp4"),
                            ("NEXTFRAMEPLAYER_TEST_ROTATED", "h264-rotation90-640x360-8s.mp4")] {
            let url = environment[key].map { URL(fileURLWithPath: $0) } ?? fixtureDirectory.appendingPathComponent(name)
            if environment[key] != nil || FileManager.default.fileExists(atPath: url.path) {
                model.open([url])
                _ = try await checkFit(name, expectedAspect: 9.0 / 16)
            }
        }
        model.open([URL(fileURLWithPath: primary)])
        _ = try await checkFit("back to landscape", expectedAspect: 16.0 / 9)
    }

    @MainActor
    private func videoPointer(in view: NSView?) -> VideoWindowPointer.PointerView? {
        guard let view else { return nil }
        if let pointer = view as? VideoWindowPointer.PointerView { return pointer }
        for subview in view.subviews {
            if let pointer = videoPointer(in: subview) { return pointer }
        }
        return nil
    }

    @MainActor
    private func pointerTracker(in view: NSView?) -> PlaybackKeyboard.KeyView? {
        guard let view else { return nil }
        if let tracker = view as? PlaybackKeyboard.KeyView { return tracker }
        for subview in view.subviews {
            if let tracker = pointerTracker(in: subview) { return tracker }
        }
        return nil
    }

    @MainActor
    private func nativeLayer(in view: NSView?) -> AVPlayerLayer? {
        guard let view else { return nil }
        if let layer = view.layer as? AVPlayerLayer { return layer }
        if let layer = view.layer?.sublayers?.compactMap({ $0 as? AVPlayerLayer }).first { return layer }
        for subview in view.subviews {
            if let layer = nativeLayer(in: subview) { return layer }
        }
        return nil
    }

    func testWindowFollowsLandscapePortraitAndSquareVideo() {
        for video in [CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1920), CGSize(width: 1080, height: 1080)] {
            let layout = VideoWindowLayout(videoSize: video, sidebarWidth: 0, controlsHeight: 145,
                                           available: CGSize(width: 1440, height: 850))
            let content = layout.fittedContentSize(longEdge: 1080)
            let surface = layout.videoSize(in: content)
            XCTAssertEqual(surface.width / surface.height, video.width / video.height, accuracy: 0.001)
            XCTAssertLessThanOrEqual(content.width, 1440)
            XCTAssertLessThanOrEqual(content.height, 850)
        }
    }

    func testSidebarAndFilmstripKeepVideoSizeWhenSpacePermits() {
        let video = CGSize(width: 1920, height: 1080)
        let available = CGSize(width: 1600, height: 1100)
        let compact = VideoWindowLayout(videoSize: video, sidebarWidth: 0, controlsHeight: 75, available: available)
        let expanded = VideoWindowLayout(videoSize: video, sidebarWidth: 251, controlsHeight: 142, available: available)
        let compactSize = compact.fittedContentSize(longEdge: 960)
        let expandedSize = expanded.fittedContentSize(longEdge: 960)
        XCTAssertEqual(compact.videoSize(in: compactSize), expanded.videoSize(in: expandedSize))
        XCTAssertEqual(expandedSize.width - compactSize.width, 251)
        XCTAssertEqual(expandedSize.height - compactSize.height, 67)
    }

    func testResizeUsesChangedAxisAndPreservesVideoAspect() {
        let layout = VideoWindowLayout(videoSize: CGSize(width: 1920, height: 1080), sidebarWidth: 251, controlsHeight: 142,
                                       available: CGSize(width: 1600, height: 1100))
        let current = layout.fittedContentSize(longEdge: 800)
        let wider = CGSize(width: current.width + 160, height: current.height)
        let taller = CGSize(width: current.width, height: current.height + 90)
        for proposed in [wider, taller] {
            let edge = layout.longEdge(forResizeFrom: current, to: proposed)
            XCTAssertEqual(edge, 960, accuracy: 0.001)
            let surface = layout.videoSize(in: layout.fittedContentSize(longEdge: edge))
            XCTAssertEqual(surface.width / surface.height, 16.0 / 9, accuracy: 0.001)
        }
    }

    func testExtremeAspectPreservesUsableControlsAndScreenBounds() {
        let available = CGSize(width: 700, height: 500)
        let layout = VideoWindowLayout(videoSize: CGSize(width: 100, height: 1000), sidebarWidth: 251, controlsHeight: 160, available: available)
        let content = layout.fittedContentSize(longEdge: 1000)
        XCTAssertGreaterThanOrEqual(content.width, layout.minimumContentSize.width)
        XCTAssertGreaterThanOrEqual(content.height, layout.minimumContentSize.height)
        XCTAssertLessThanOrEqual(content.width, available.width)
        XCTAssertLessThanOrEqual(content.height, available.height)
    }

    @MainActor
    func testFullscreenExitButtonExcludesOnlyItsVisibleHitRegion() async throws {
        guard let primary = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_VIDEO to the landscape fixture.")
        }
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("A macOS display is required.") }
        let domain = "NextFramePlayer.FullscreenExitTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = PlayerModel(defaults: defaults)
        let delegate = PlayerAppDelegate(model: model)
        let window = delegate.makeWindow()
        defer { window.orderOut(nil); model.close(); window.delegate = nil }
        window.orderBack(nil)
        model.open([URL(fileURLWithPath: primary)])
        for _ in 0..<150 where !model.session.isReady { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertTrue(model.session.isReady)
        let content = try XCTUnwrap(window.contentView)
        func pointerAccepts(_ point: NSPoint) throws -> Bool {
            content.layoutSubtreeIfNeeded()
            let pointer = try XCTUnwrap(videoPointer(in: content))
            return pointer.acceptsPosition(point, window)
        }
        func exitFrame() -> NSRect {
            content.layoutSubtreeIfNeeded()
            let bounds = content.convert(content.bounds, to: nil)
            let rect = RootView.fullscreenExitButtonFrame(in: bounds)
            XCTAssertEqual(rect.height, 28)
            XCTAssertTrue(bounds.contains(rect))
            return rect
        }
        func buttonCenter() -> NSPoint {
            let rect = exitFrame()
            return NSPoint(x: rect.midX, y: rect.midY)
        }
        XCTAssertTrue(try pointerAccepts(buttonCenter()))
        // Exercise the full-screen presentation without changing the user's Spaces.
        // AppKit may itself handle the ordinary native title area. The pointer's
        // exclusion callback isolates our own overlay hit-testing decision.
        model.fullscreen = true
        try await Task.sleep(for: .milliseconds(150))
        let bounds = content.convert(content.bounds, to: nil)
        let buttonPoint = buttonCenter()
        let titleCenter = NSPoint(x: bounds.midX, y: buttonPoint.y)
        XCTAssertFalse(try pointerAccepts(buttonPoint), "Fullscreen exit must receive its own click")
        XCTAssertTrue(try pointerAccepts(titleCenter), "Passive title text should not exclude video input")
        let pointer = try XCTUnwrap(videoPointer(in: content))
        XCTAssertFalse(content.hitTest(content.superview?.convert(buttonPoint, from: nil) ?? buttonPoint) === pointer)

        model.session.togglePlayback()
        XCTAssertTrue(model.session.isPlaying)
        var restoredVideoHit = false
        for _ in 0..<50 {
            if try pointerAccepts(buttonCenter()) { restoredVideoHit = true; break }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertTrue(restoredVideoHit, "Hidden exit control must return its area to the video")
        model.session.togglePlayback()
        XCTAssertFalse(model.session.isPlaying)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(try pointerAccepts(buttonCenter()), "Pausing must reveal the fullscreen exit control again")

        model.fullscreen = false
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(try pointerAccepts(buttonCenter()), "Ordinary windows must not retain a hidden fullscreen exit target")
    }

    func testWindowLevelPolicyYieldsToFullscreenAndPictureInPicture() {
        XCTAssertEqual(WindowLevelPolicy.level(alwaysOnTop: true, fullscreen: false, pictureInPicture: false, transitioning: false), .floating)
        XCTAssertEqual(WindowLevelPolicy.level(alwaysOnTop: false, fullscreen: false, pictureInPicture: false, transitioning: false), .normal)
        XCTAssertEqual(WindowLevelPolicy.level(alwaysOnTop: true, fullscreen: true, pictureInPicture: false, transitioning: false), .normal)
        XCTAssertEqual(WindowLevelPolicy.level(alwaysOnTop: true, fullscreen: false, pictureInPicture: true, transitioning: false), .normal)
        XCTAssertEqual(WindowLevelPolicy.level(alwaysOnTop: true, fullscreen: false, pictureInPicture: false, transitioning: true), .normal)
    }

    func testWindowSizeActionsUseDisplayPixelsAndScreenConstraints() {
        XCTAssertEqual(VideoWindowSizeAction.allCases.map(\.titleKey), ["Half Size", "Actual Size", "Fit to Screen"])
        XCTAssertEqual(VideoWindowSizeAction.allCases.map(\.keyEquivalent), ["2", "1", "3"])
        let landscape = VideoWindowLayout(videoSize: CGSize(width: 1920, height: 1080), sidebarWidth: 0, controlsHeight: 0,
                                          available: CGSize(width: 1440, height: 850), minimumVideoHeight: 220)
        XCTAssertEqual(landscape.longEdge(for: .actual, displayLongEdge: 1920, backingScale: 2), 960, accuracy: 0.001)
        XCTAssertEqual(landscape.longEdge(for: .actual, displayLongEdge: 1920, backingScale: 1), 1920, accuracy: 0.001)
        XCTAssertEqual(landscape.longEdge(for: .half, displayLongEdge: 1920, backingScale: 2), 480, accuracy: 0.001)
        XCTAssertEqual(landscape.longEdge(for: .fit, displayLongEdge: 1920, backingScale: 2), landscape.fittingLongEdge(), accuracy: 0.001)
        XCTAssertEqual(landscape.fittingLongEdge(), 1440, accuracy: 0.001)
        XCTAssertEqual(landscape.longEdge(for: .actual, displayLongEdge: 1920, backingScale: 0), 1920, accuracy: 0.001)

        let portrait = VideoWindowLayout(videoSize: CGSize(width: 1080, height: 1920), sidebarWidth: 251, controlsHeight: 142,
                                         available: CGSize(width: 1440, height: 850), minimumVideoHeight: 220)
        let fitted = portrait.fittedContentSize(longEdge: portrait.fittingLongEdge())
        XCTAssertLessThanOrEqual(fitted.width, 1440)
        XCTAssertLessThanOrEqual(fitted.height, 850)
        let portraitSurface = portrait.videoSize(in: fitted)
        XCTAssertEqual(portraitSurface.width / portraitSurface.height, 1080.0 / 1920.0, accuracy: 0.001)
        XCTAssertEqual(portrait.longEdge(for: .half, displayLongEdge: 1920, backingScale: 2), 480, accuracy: 0.001)

        // A 4K actual-size request on a small screen is clamped to the visible area.
        let clamped = landscape.fittedContentSize(longEdge: landscape.longEdge(for: .actual, displayLongEdge: 3840, backingScale: 1))
        XCTAssertLessThanOrEqual(clamped.width, 1440)
        XCTAssertLessThanOrEqual(clamped.height, 850)
        XCTAssertEqual(landscape.videoSize(in: clamped).width / landscape.videoSize(in: clamped).height, 16.0 / 9, accuracy: 0.001)
    }
}
