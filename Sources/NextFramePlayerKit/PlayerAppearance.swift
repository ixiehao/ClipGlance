import AppKit
import AVFoundation
import SwiftUI

public enum PlayerPalette {
    public static let canvas = Color.black
    public static let chrome = Color(red: 27 / 255, green: 28 / 255, blue: 30 / 255)
    public static let panel = Color(red: 35 / 255, green: 36 / 255, blue: 39 / 255)
    public static let raised = Color(red: 45 / 255, green: 47 / 255, blue: 51 / 255)
    public static let separator = Color.white.opacity(0.10)
    public static let primary = Color(red: 243 / 255, green: 244 / 255, blue: 246 / 255)
    public static let secondary = Color(red: 166 / 255, green: 169 / 255, blue: 176 / 255)
    public static let marker = Color(red: 230 / 255, green: 166 / 255, blue: 78 / 255)
}

public enum PlayerLanguage: String, CaseIterable {
    case system, english, simplifiedChinese

    public var locale: Locale {
        switch self {
        case .system: return .autoupdatingCurrent
        case .english: return Locale(identifier: "en")
        case .simplifiedChinese: return Locale(identifier: "zh-Hans")
        }
    }

    fileprivate var localization: String? {
        switch self {
        case .system: return nil
        case .english: return "en"
        case .simplifiedChinese: return "zh-Hans"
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
        if let localization = language.localization,
           let path = resourceBundle.path(forResource: localization, ofType: "lproj"),
           let bundle = Bundle(path: path) { return bundle.localizedString(forKey: key, value: key, table: nil) }
        return resourceBundle.localizedString(forKey: key, value: key, table: nil)
    }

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
            if let image = Self.icon(name) {
                Image(nsImage: image).resizable().renderingMode(.template).scaledToFit()
            } else {
                Image(systemName: "questionmark.circle").resizable().scaledToFit()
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
        .accessibilityLabel(PlayerText.string(title))
        .help(PlayerText.string(title))
    }
}

struct NativePlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.wantsLayer = true
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: Surface, context: Context) { view.playerLayer.player = player }

    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.playerLayer.player = nil }

    final class Surface: NSView {
        private let backing = AVPlayerLayer()
        var playerLayer: AVPlayerLayer { backing }

        override func makeBackingLayer() -> CALayer {
            backing.videoGravity = .resizeAspect
            backing.backgroundColor = NSColor.black.cgColor
            return backing
        }
    }
}

// Key presses are scoped to the hosting window and preserve text entry.
struct PlaybackKeyboard: NSViewRepresentable {
    let session: PlaybackSession
    var enabled = true
    var onActivity: () -> Void = {}

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.session = session
        view.enabled = enabled
        view.onActivity = onActivity
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }

    final class KeyView: NSView {
        weak var session: PlaybackSession?
        var enabled = true
        var onActivity: () -> Void = {}
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel]) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      let session = self.session, session.isReady else { return event }
                self.onActivity()
                guard event.type == .keyDown, self.enabled, window.isKeyWindow,
                      !(window.firstResponder is NSTextView),
                      !(window.firstResponder is NSControl),
                      event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
                switch event.keyCode {
                case 49:
                    if !event.isARepeat { session.togglePlayback() }
                case 123, 124:
                    let count = event.modifierFlags.contains(.shift) ? 5 : 1
                    session.step(by: event.keyCode == 123 ? -count : count)
                default: return event
                }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
