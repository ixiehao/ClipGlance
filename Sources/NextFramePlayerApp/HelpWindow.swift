import AppKit
import SwiftUI
import NextFramePlayerKit

@MainActor
final class HelpWindow: NSWindow {
    init(model: PlayerModel) {
        super.init(contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        contentMinSize = NSSize(width: 380, height: 300)
        refreshTitle()
        contentView = NSHostingView(rootView: PlaybackHelpView(model: model))
        setContentSize(NSSize(width: 460, height: 420))
        center()
    }

    func refreshTitle() {
        title = PlayerText.string("NextFramePlayer Help")
    }
}

@MainActor
private struct PlaybackHelpView: View {
    @ObservedObject var model: PlayerModel
    private let shortcuts: [(String, String)] = [
        ("Open Video…", "⌘O"), ("Play / Pause", "Space"),
        ("Previous frame", "←"), ("Next frame", "→"),
        ("Previous 5 Frames", "⇧←"), ("Next 5 Frames", "⇧→"),
        ("Back 5 seconds", "J"), ("Forward 5 seconds", "L"),
        ("Go to Start", "⌥←"), ("Go to End", "⌥→"),
        ("Jump to Time…", "⌘J"),
        ("Previous video", "⌘["), ("Next video", "⌘]"),
        ("Increase Volume", "↑"), ("Decrease Volume", "↓"), ("Mute", "M"),
        ("Show Sidebar", "⌥⌘S"), ("Show Filmstrip", "⌥⌘F"), ("Show Playlist", "⌥⌘L"),
        ("Full Screen", "⌃⌘F"), ("Save Current Frame…", "⇧⌘S"),
        ("Show Video Info…", "⌘I"), ("Settings…", "⌘,")
    ]

    var body: some View {
        let _ = model.language
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(PlayerText.string("Find a frame")).font(.headline)
                    Text(PlayerText.string("Scroll horizontally or vertically over the video, filmstrip or timeline. Hold Option for finer movement. Click at the white line in the filmstrip to jump to that time."))
                    Text(PlayerText.string("Double-click the video to toggle full screen. Move the pointer to show controls while playing."))
                }
                VStack(alignment: .leading, spacing: 9) {
                    Text(PlayerText.string("Common Keyboard Shortcuts")).font(.headline)
                    ForEach(shortcuts, id: \.0) { title, shortcut in
                        HStack {
                            Text(PlayerText.string(title))
                            Spacer(minLength: 12)
                            Text(shortcut).monospaced().foregroundStyle(.secondary)
                        }
                        if title != shortcuts.last?.0 { Divider() }
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(PlayerText.string("Privacy")).font(.headline)
                    Text(PlayerText.string("History is off by default. Turn it on in Settings if you want to save recently opened videos and playback positions on this Mac."))
                }
            }
            .font(.callout)
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
