import AppKit
import AVFoundation
import SwiftUI

public enum PlayerPalette {
    public static let canvas = Color.black
    public static let chrome = Color(red: 27 / 255, green: 28 / 255, blue: 30 / 255)
    public static let titleOverlay = Color.black.opacity(0.56)
    public static let controlsOverlay = Color.black.opacity(0.64)
    public static let panel = Color(red: 35 / 255, green: 36 / 255, blue: 39 / 255)
    public static let raised = Color(red: 45 / 255, green: 47 / 255, blue: 51 / 255)
    public static let separator = Color.white.opacity(0.10)
    public static let primary = Color(red: 243 / 255, green: 244 / 255, blue: 246 / 255)
    public static let secondary = Color(red: 166 / 255, green: 169 / 255, blue: 176 / 255)
    public static let marker = Color(red: 230 / 255, green: 166 / 255, blue: 78 / 255)
}

public enum PlayerLanguage: String, CaseIterable {
    case system, english, simplifiedChinese, traditionalChinese, japanese

    public var locale: Locale {
        switch self {
        case .system: return .autoupdatingCurrent
        case .english: return Locale(identifier: "en")
        case .simplifiedChinese: return Locale(identifier: "zh-Hans")
        case .traditionalChinese: return Locale(identifier: "zh-Hant")
        case .japanese: return Locale(identifier: "ja")
        }
    }

    fileprivate var localization: String? {
        switch self {
        case .system: return nil
        case .english: return "en"
        case .simplifiedChinese: return "zh-Hans"
        case .traditionalChinese: return "zh-Hant"
        case .japanese: return "ja"
        }
    }
}

/// Carries each player's interface language down its view tree so hosted
/// player instances can use different languages without changing preferences.
struct PlayerLanguageKey: EnvironmentKey {
    static var defaultValue: PlayerLanguage { .system }
}

public extension EnvironmentValues {
    var playerLanguage: PlayerLanguage {
        get { self[PlayerLanguageKey.self] }
        set { self[PlayerLanguageKey.self] = newValue }
    }
}

/// Which time the trailing label of the control deck shows.
public enum TimeDisplayMode: String, CaseIterable, Sendable {
    case elapsed, remaining

    public var titleKey: String {
        switch self {
        case .elapsed: return "Total Duration"
        case .remaining: return "Remaining Time"
        }
    }
}

@MainActor
public enum PlayerText {
    public private(set) static var language = PlayerLanguage(rawValue: UserDefaults.standard.string(forKey: "player.language") ?? "") ?? .system

    public static func setLanguage(_ next: PlayerLanguage) {
        language = next
        UserDefaults.standard.set(next.rawValue, forKey: "player.language")
    }

    public static func string(_ key: String) -> String {
        string(key, language: language)
    }

    /// Resolve an explicit host language without mutating shared preferences.
    public static func string(_ key: String, language: PlayerLanguage) -> String {
        let resolved = language == .system ? systemLanguage(preferences: Locale.preferredLanguages) : language
        let bundle = localizedBundles[resolved] ?? resourceBundle
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }

    public static func systemLanguage(preferences: [String]) -> PlayerLanguage {
        let available = ["en", "zh-Hans", "zh-Hant", "ja"]
        switch Bundle.preferredLocalizations(from: available, forPreferences: preferences).first {
        case "zh-Hans": return .simplifiedChinese
        case "zh-Hant": return .traditionalChinese
        case "ja": return .japanese
        default: return .english
        }
    }

    // Resolve the fixed set of resource directories once, not on each playback
    // tick. System selection and missing translations retain Bundle's fallback.
    private static let localizedBundles: [PlayerLanguage: Bundle] = {
        var bundles: [PlayerLanguage: Bundle] = [:]
        for language in PlayerLanguage.allCases {
            guard let name = language.localization,
                  let url = resourceBundle.url(forResource: name, withExtension: "lproj") else { continue }
            bundles[language] = Bundle(url: url)
        }
        return bundles
    }()

    private static let resourceBundle: Bundle = {
        if let url = Bundle.main.url(forResource: "NextFramePlayer_NextFramePlayerKit", withExtension: "bundle"),
           let bundle = Bundle(url: url) { return bundle }
        return Bundle.module
    }()

    static func iconURL(_ name: String) -> URL? {
        resourceBundle.url(forResource: "tabler-\(name)", withExtension: "svg", subdirectory: "Tabler")
    }
}

@MainActor
public struct PlayerIcon: View {
    let name: String
    let size: CGFloat
    private static var images: [String: NSImage] = [:]

    public init(_ name: String, size: CGFloat = 18) {
        self.name = name
        self.size = size
    }

    public var body: some View {
        Group {
            if let image = Self.icon(name) ?? Self.icon("info-circle") {
                Image(nsImage: image).resizable().renderingMode(.template).scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private static func icon(_ name: String) -> NSImage? {
        if let cached = images[name] { return cached }
        guard let url = PlayerText.iconURL(name), let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        images[name] = image
        return image
    }
}

@MainActor
struct PlayerControl: View {
    let icon: String
    let title: String
    var prominent = false
    var selected = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.playerLanguage) private var language

    var body: some View {
        Button(action: action) {
            PlayerIcon(icon, size: prominent ? 25 : 18)
                .foregroundStyle(selected ? Color.accentColor : PlayerPalette.primary)
                .frame(width: prominent ? 44 : 31, height: prominent ? 36 : 32)
                .background(prominent || hovering || selected ? Color.white.opacity(selected ? 0.16 : 0.10) : .clear,
                            in: RoundedRectangle(cornerRadius: prominent ? 9 : 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(PlayerText.string(title, language: language))
        .help(PlayerText.string(title, language: language))
    }
}

struct NativePlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    var rotationQuarterTurns = 0
    var pictureInPicture: PlaybackPictureInPicture? = nil

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.wantsLayer = true
        view.playerLayer.player = player
        view.rotationQuarterTurns = rotationQuarterTurns
        view.connectPictureInPicture(pictureInPicture)
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        view.rotationQuarterTurns = rotationQuarterTurns
        view.connectPictureInPicture(pictureInPicture)
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        view.connectPictureInPicture(nil)
        view.playerLayer.player = nil
    }

    final class Surface: NSView {
        private let backing = CALayer()
        let playerLayer = AVPlayerLayer()
        private weak var pictureInPicture: PlaybackPictureInPicture?
        var rotationQuarterTurns = 0 {
            didSet { if oldValue != rotationQuarterTurns { updateVideoLayout() } }
        }

        func connectPictureInPicture(_ controller: PlaybackPictureInPicture?) {
            guard pictureInPicture !== controller else { return }
            pictureInPicture?.detach(from: playerLayer)
            pictureInPicture = controller
            controller?.attach(to: playerLayer)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func makeBackingLayer() -> CALayer {
            backing.backgroundColor = NSColor.black.cgColor
            backing.masksToBounds = true
            playerLayer.videoGravity = .resizeAspect
            playerLayer.backgroundColor = NSColor.black.cgColor
            backing.addSublayer(playerLayer)
            return backing
        }

        override func layout() {
            super.layout()
            updateVideoLayout()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            updateVideoLayout()
        }

        private func updateVideoLayout() {
            let size = bounds.size
            let rotated = rotationQuarterTurns.isMultiple(of: 2) ? size : CGSize(width: size.height, height: size.width)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.bounds = CGRect(origin: .zero, size: rotated)
            playerLayer.position = CGPoint(x: size.width / 2, y: size.height / 2)
            playerLayer.setAffineTransform(CGAffineTransform(rotationAngle: -CGFloat(rotationQuarterTurns) * .pi / 2))
            CATransaction.commit()
        }
    }
}

/// Only the video surface participates in window dragging. The control deck,
/// marker/playlist panels and the system resize edges keep their own gestures.
struct VideoWindowPointer: NSViewRepresentable {
    let allowsDrag: Bool
    let acceptsPosition: (NSPoint, NSWindow) -> Bool
    let onActivity: () -> Void
    let onClick: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> PointerView { PointerView() }

    func updateNSView(_ view: PointerView, context: Context) {
        view.allowsDrag = allowsDrag
        view.acceptsPosition = acceptsPosition
        view.onActivity = onActivity
        view.onClick = onClick
        view.onDoubleClick = onDoubleClick
    }

    static func dismantleNSView(_ view: PointerView, coordinator: ()) { view.cancelClick() }

    final class PointerView: NSView {
        var allowsDrag = true
        var acceptsPosition: (NSPoint, NSWindow) -> Bool = { _, _ in true }
        var onActivity: () -> Void = {}
        var onClick: () -> Void = {}
        var onDoubleClick: () -> Void = {}
        private var startPoint: NSPoint?
        private var startOrigin = NSPoint.zero
        private var dragged = false
        private var pendingClick: Task<Void, Never>?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let target = super.hitTest(point), let window else { return nil }
            let location = convert(convert(point, from: superview), to: nil)
            return acceptsPosition(location, window) ? target : nil
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            onActivity()
            if event.clickCount > 1 { cancelClick() }
            startPoint = window.convertPoint(toScreen: event.locationInWindow)
            startOrigin = window.frame.origin
            dragged = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let startPoint else { return }
            let point = window.convertPoint(toScreen: event.locationInWindow)
            let delta = NSPoint(x: point.x - startPoint.x, y: point.y - startPoint.y)
            guard dragged || hypot(delta.x, delta.y) >= 4 else { return }
            dragged = true
            cancelClick()
            onActivity()
            guard allowsDrag, window.isMovable, !window.styleMask.contains(.fullScreen) else { return }
            window.setFrameOrigin(NSPoint(x: startOrigin.x + delta.x, y: startOrigin.y + delta.y))
        }

        override func mouseUp(with event: NSEvent) {
            guard startPoint != nil else { return }
            startPoint = nil
            guard !dragged else { return }
            onActivity()
            cancelClick()
            if event.clickCount > 1 {
                onDoubleClick()
            } else {
                pendingClick = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
                    guard !Task.isCancelled else { return }
                    self?.pendingClick = nil
                    self?.onClick()
                }
            }
        }

        func cancelClick() {
            pendingClick?.cancel()
            pendingClick = nil
        }
    }
}

// One immutable AppKit event-monitor token. Releasing the owner removes the
// monitor exactly once, even if the hosting view is destroyed before dismantle.
final class KeyboardEventMonitor {
    private let token: Any
    init(_ token: Any) { self.token = token }
    deinit { NSEvent.removeMonitor(token) }
}

// Key presses are scoped to the hosting window and preserve text entry.
struct PlaybackKeyboard: NSViewRepresentable {
    let session: PlaybackSession
    var enabled = true
    var onActivity: () -> Void = {}
    var onPointerExit: () -> Void = {}

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.session = session
        view.enabled = enabled
        view.onActivity = onActivity
        view.onPointerExit = onPointerExit
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }

    final class KeyView: NSView {
        weak var session: PlaybackSession?
        var enabled = true
        var onActivity: () -> Void = {}
        var onPointerExit: () -> Void = {}
        private var monitor: KeyboardEventMonitor?
        private var pointerTrackingArea: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let pointerTrackingArea { removeTrackingArea(pointerTrackingArea) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            pointerTrackingArea = area
        }

        override func mouseExited(with event: NSEvent) {
            guard let window, session?.isReady == true,
                  !NSRect(origin: .zero, size: window.frame.size).contains(event.locationInWindow) else { return }
            onPointerExit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            if let token = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel], handler: { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      let session = self.session, session.isReady else { return event }
                self.onActivity()
                guard event.type == .keyDown, self.enabled, window.isKeyWindow,
                      !(window.firstResponder is NSTextView),
                      !(window.firstResponder is NSControl),
                      event.modifierFlags.intersection([.command, .control]).isEmpty else { return event }
                let option = event.modifierFlags.contains(.option)
                let shift = event.modifierFlags.contains(.shift)
                switch event.keyCode {
                case 49: // Space
                    guard !option, !shift else { return event }
                    if !event.isARepeat { session.togglePlayback() }
                case 123, 124: // Left / Right
                    let forward = event.keyCode == 124
                    if option {
                        guard !shift else { return event }
                        // Both edges stop on the target frame, matching QuickTime.
                        session.seek(to: forward ? session.duration : 0, resumePlayback: false)
                    } else {
                        let count = shift ? 5 : 1
                        session.step(by: forward ? count : -count)
                    }
                case 126, 125: // Up / Down: volume in 5% steps
                    guard !option, !shift else { return event }
                    session.adjustVolume(by: event.keyCode == 126 ? 0.05 : -0.05)
                case 46: // M: mute
                    guard !option, !shift else { return event }
                    if !event.isARepeat { session.setMuted(!session.isMuted) }
                case 38: // J: back 5 seconds
                    guard !option, !shift else { return event }
                    session.skip(by: -5)
                case 37: // L: forward 5 seconds
                    guard !option, !shift else { return event }
                    session.skip(by: 5)
                default: return event
                }
                return nil
            }) {
                monitor = KeyboardEventMonitor(token)
            }
        }

        func stop() { monitor = nil }
    }
}
