import AppKit
import Combine
import SwiftUI
import ClipGlanceKit

/// One localized label/value line of the media information inspector.
struct MediaInfoRow: Identifiable, Equatable {
    let key: String
    let title: String
    let value: String
    let isAvailable: Bool

    var id: String { key }
}

/// Formats `MediaInfo` for display and for the clipboard. Kept separate from the
/// view so the unavailable states and units can be unit tested directly.
@MainActor
enum MediaInfoFormatter {
    /// `displaySize` is the size the window currently shows, after the source's
    /// preferred transform and any quarter-turn rotation. It only overrides the
    /// display resolution and aspect ratio; the encoded resolution keeps reporting
    /// the stored pixel grid. Passing nil falls back to the metadata transform.
    static func rows(for info: MediaInfo, displaySize: CGSize? = nil) -> [MediaInfoRow] {
        func row(_ key: String, _ value: String?, available: Bool = true) -> MediaInfoRow {
            let resolved = value ?? PlayerText.string("Unavailable")
            return MediaInfoRow(key: key, title: PlayerText.string(key), value: resolved,
                                isAvailable: available && value != nil)
        }
        let display = displaySize ?? info.displayResolution
        let noAudio = info.audioTrackCount == 0
        let audioCodec: String?
        if noAudio {
            audioCodec = PlayerText.string("None")
        } else {
            audioCodec = info.audio?.codec
        }
        return [
            row("File", info.url.lastPathComponent),
            row("Location", info.url.deletingLastPathComponent().path),
            row("Container (extension)", info.fileExtension.isEmpty ? nil : info.fileExtension.uppercased()),
            row("Duration", info.duration.map { PlayerTime.code($0) }),
            row("File Size", info.fileSizeBytes.map { byteText($0) }),
            row("Encoded Resolution", info.encodedResolution.flatMap(resolutionText)),
            row("Display Resolution", display.flatMap(resolutionText)),
            row("Aspect Ratio", display.flatMap {
                MediaInfo.aspectRatioText(width: Double($0.width), height: Double($0.height))
            }),
            row("Video Codec", info.videoCodec),
            row("Nominal Frame Rate", info.nominalFrameRate.map { frameRateText($0) }),
            row("Audio Codec", audioCodec),
            row("Channels", noAudio ? PlayerText.string("None") : info.audio?.channels.map { channelText($0) }),
            row("Sample Rate", noAudio ? PlayerText.string("None") : info.audio?.sampleRate.map { sampleRateText($0) }),
            row("Video Tracks", info.videoTrackCount.map(String.init)),
            row("Audio Tracks", info.audioTrackCount.map(String.init)),
            row("Subtitle Tracks", info.subtitleTrackCount.map(String.init))
        ]
    }

    static func plainText(for rows: [MediaInfoRow]) -> String {
        rows.map { "\($0.title): \($0.value)" }.joined(separator: "\n")
    }

    static func resolutionText(_ size: CGSize) -> String? {
        guard let width = Int(exactly: size.width.rounded()), width > 0,
              let height = Int(exactly: size.height.rounded()), height > 0 else { return nil }
        return "\(width) × \(height)"
    }

    static func frameRateText(_ fps: Double) -> String {
        "\(trimmed(fps, maxFraction: 3)) fps"
    }

    static func sampleRateText(_ hertz: Double) -> String {
        if hertz >= 1_000 { return "\(trimmed(hertz / 1_000, maxFraction: 2)) kHz" }
        return "\(trimmed(hertz, maxFraction: 0)) Hz"
    }

    static func channelText(_ channels: Int) -> String {
        "\(channels) \(PlayerText.string("ch"))"
    }

    static func byteText(_ bytes: Int64) -> String {
        guard bytes >= 1_000 else { return "\(bytes) \(PlayerText.string("bytes"))" }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(bytes) / 1_000
        var index = 0
        while value >= 1_000, index < units.count - 1 {
            value /= 1_000
            index += 1
        }
        return "\(trimmed(value, maxFraction: 1)) \(units[index])"
    }

    private static func trimmed(_ value: Double, maxFraction: Int) -> String {
        guard value.isFinite else { return "" }
        var text = String(format: "%.\(maxFraction)f", locale: Locale(identifier: "en_US_POSIX"), value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }
}

@MainActor
final class VideoInfoState: ObservableObject {
    @Published var url: URL?
    @Published var info: MediaInfo?
    @Published var isLoading = false
    /// Size currently on screen, including rotation. Drives the display
    /// resolution and aspect ratio rows so a quarter-turn shows 360 × 640 / 9:16
    /// while the encoded resolution stays 640 × 360.
    @Published var displaySize: CGSize?
    /// Bumped when the interface language changes so the open panel re-renders
    /// all localized row titles and units, not only the window title.
    @Published var revision = 0
}

/// Non-modal inspector panel. It reads metadata asynchronously, cancels a stale
/// query when the video changes and never blocks playback or scrubbing.
@MainActor
final class VideoInfoPanelController: NSObject, NSWindowDelegate {
    private let state = VideoInfoState()
    private var panel: NSPanel?
    private var loadTask: Task<Void, Never>?
    private var loadID = UUID()

    var isVisible: Bool { panel?.isVisible == true }
    var currentURL: URL? { state.url }
    var displayedInfo: MediaInfo? { state.info }
    var isLoading: Bool { state.isLoading }
    /// Rows formatted in the currently active language; used by tests.
    var displayedRows: [MediaInfoRow] {
        state.info.map { MediaInfoFormatter.rows(for: $0, displaySize: state.displaySize) } ?? []
    }
    var displayRevision: Int { state.revision }
    var currentDisplaySize: CGSize? { state.displaySize }

    /// Mirrors the window's on-screen size into the inspector. Ignores repeated
    /// identical updates so playback does not churn SwiftUI invalidation.
    func updateDisplaySize(_ size: CGSize?) {
        if let size, (!size.width.isFinite || !size.height.isFinite || size.width <= 0 || size.height <= 0) { return }
        guard state.displaySize != size else { return }
        state.displaySize = size
    }

    func show(for url: URL) {
        let panel = makePanelIfNeeded()
        load(url)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Follows the current video while the panel is visible.
    func update(url: URL?) {
        guard isVisible else { return }
        if let url {
            if state.url != url.standardizedFileURL { load(url) }
        } else {
            cancelLoading()
            state.url = nil
            state.info = nil
        }
    }

    func close() {
        cancelLoading()
        panel?.orderOut(nil)
    }

    /// Refreshes both the window title and the panel body after a language switch.
    func refreshTitle() {
        panel?.title = PlayerText.string("Video Info")
        state.revision &+= 1
    }

    func cancelLoading() {
        loadTask?.cancel()
        loadTask = nil
        loadID = UUID()
        if state.isLoading { state.isLoading = false }
    }

    func windowWillClose(_ notification: Notification) {
        cancelLoading()
    }

    private func load(_ url: URL) {
        let url = url.standardizedFileURL
        cancelLoading()
        let id = UUID()
        loadID = id
        state.url = url
        state.info = nil
        state.isLoading = true
        loadTask = Task { [weak self] in
            let info = await MediaInfo.read(from: url)
            guard !Task.isCancelled, let self, self.loadID == id else { return }
            self.state.info = info
            self.state.isLoading = false
            self.loadTask = nil
        }
    }

    private func copyInfo() {
        guard let info = state.info else { return }
        let rows = MediaInfoFormatter.rows(for: info, displaySize: state.displaySize)
        let text = MediaInfoFormatter.plainText(for: rows)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func makePanelIfNeeded() -> NSPanel {
        if let panel { return panel }
        let view = VideoInfoView(state: state,
                                 onCopy: { [weak self] in self?.copyInfo() },
                                 onReveal: { [weak self] in
            guard let url = self?.state.url else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        })
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 480),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = PlayerText.string("Video Info")
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = NSColor(PlayerPalette.panel)
        panel.minSize = NSSize(width: 330, height: 300)
        panel.contentView = NSHostingView(rootView: view)
        panel.delegate = self
        panel.center()
        panel.setFrameAutosaveName("NextFramePlayerVideoInfo")
        self.panel = panel
        return panel
    }
}

@MainActor
private struct VideoInfoView: View {
    @ObservedObject var state: VideoInfoState
    let onCopy: () -> Void
    let onReveal: () -> Void
    @State private var copied = false
    @State private var copyReset: Task<Void, Never>?

    var body: some View {
        // Touching the revision re-evaluates the body after a language switch.
        let _ = state.revision
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(PlayerPalette.separator)
            content
        }
        .frame(minWidth: 330, idealWidth: 380, minHeight: 300, idealHeight: 480)
        .background(PlayerPalette.panel)
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let url = state.url {
                Text(url.lastPathComponent)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PlayerPalette.primary)
                    .lineLimit(1).truncationMode(.middle)
                Text(url.deletingLastPathComponent().path)
                    .font(.caption)
                    .foregroundStyle(PlayerPalette.secondary)
                    .lineLimit(2).truncationMode(.middle)
                    .help(url.path)
            } else {
                Text(PlayerText.string("No video loaded."))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PlayerPalette.primary)
            }
            HStack(spacing: 8) {
                panelButton(title: PlayerText.string(copied ? "Copied" : "Copy Info"), icon: copied ? "check" : "copy",
                            action: copy, disabled: state.info == nil)
                panelButton(title: PlayerText.string("Reveal in Finder"), icon: "folder-open",
                            action: onReveal, disabled: state.url == nil)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    private func panelButton(title: String, icon: String, action: @escaping () -> Void, disabled: Bool) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                PlayerIcon(icon, size: 13)
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(disabled ? PlayerPalette.secondary : PlayerPalette.primary)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(PlayerPalette.raised, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    @ViewBuilder private var content: some View {
        if state.url == nil {
            placeholder(PlayerText.string("No video loaded."))
        } else if state.isLoading {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(PlayerText.string("Reading media information…"))
                    .font(.caption).foregroundStyle(PlayerPalette.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let info = state.info {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let error = info.error {
                        Text(PlayerText.string(error))
                            .font(.caption)
                            .foregroundStyle(PlayerPalette.primary)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(PlayerPalette.marker.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
                            .padding(.horizontal, 12).padding(.top, 10)
                    }
                    ForEach(MediaInfoFormatter.rows(for: info, displaySize: state.displaySize)) { row in
                        infoRow(row)
                        Divider().overlay(PlayerPalette.separator).padding(.leading, 14)
                    }
                    if info.nominalFrameRate != nil {
                        Text(PlayerText.string("Nominal frame rate does not prove a constant frame rate."))
                            .font(.caption2)
                            .foregroundStyle(PlayerPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                    }
                }
            }
        } else {
            placeholder(PlayerText.string("No video loaded."))
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.callout).foregroundStyle(PlayerPalette.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func infoRow(_ row: MediaInfoRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(row.title)
                .font(.system(size: 11))
                .foregroundStyle(PlayerPalette.secondary)
                .frame(width: 128, alignment: .leading)
            Text(row.value)
                .font(.system(size: 12))
                .foregroundStyle(row.isAvailable ? PlayerPalette.primary : PlayerPalette.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
    }

    private func copy() {
        guard state.info != nil else { return }
        onCopy()
        copied = true
        copyReset?.cancel()
        copyReset = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}
