import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NextFramePlayerKit

@MainActor
struct RootView: View {
    static let sidebarWidth: CGFloat = 251
    static let titleBarHeight: CGFloat = 32
    static let fullscreenExitWidth: CGFloat = 152
    static let fullscreenExitHeight: CGFloat = 28
    static let fullscreenExitTrailing: CGFloat = 8

    /// The visible exit control must receive its click instead of the native video pointer.
    static func fullscreenExitButtonFrame(in contentBounds: NSRect) -> NSRect {
        NSRect(x: contentBounds.maxX - fullscreenExitTrailing - fullscreenExitWidth,
               y: contentBounds.maxY - (titleBarHeight + fullscreenExitHeight) / 2,
               width: fullscreenExitWidth, height: fullscreenExitHeight)
    }
    @ObservedObject var model: PlayerModel
    @ObservedObject var session: PlaybackSession
    let pictureInPicture: PlaybackPictureInPicture
    let onFullscreen: () -> Void
    let onChromeVisibilityChange: (Bool) -> Void
    @State private var dropTargeted = false
    @State private var dropTargetURL: URL?
    @State private var chromeVisible = true
    @State private var sidebarHovered = false
    @State private var fullscreenExitHovered = false
    @State private var deckHeight: CGFloat = 165

    var body: some View {
        PlayerView(session: session, markers: model.timelineMarkers,
                   onOpen: model.chooseVideo,
                   onPrevious: { model.navigate(-1) }, onNext: { model.navigate(1) },
                   onFullscreen: onFullscreen, filmstripVisibility: $model.showFilmstrip, filmstripRange: $model.filmstripRange,
                   previousEnabled: model.canNavigate(-1), nextEnabled: model.canNavigate(1),
                   onTogglePlaylist: model.toggleSidebar, playlistVisible: model.showSidebar,
                   fullscreen: model.fullscreen, immersivePlayback: true, holdChromeVisible: sidebarHovered || fullscreenExitHovered, allowsWindowDrag: true,
                   windowDragExclusion: { point, window in
                       guard chromeVisible, let content = window.contentView else { return false }
                       let bounds = content.convert(content.bounds, to: nil)
                       if model.fullscreen, Self.fullscreenExitButtonFrame(in: bounds).contains(point) { return true }
                       guard model.showSidebar else { return false }
                       let width = min(Self.sidebarWidth, bounds.width * 0.75)
                       return point.x >= bounds.maxX - width && point.y >= bounds.minY + deckHeight
                           && point.y <= bounds.maxY - Self.titleBarHeight
                   },
                   onChromeVisibilityChange: { chromeVisible = $0 },
                   onWindowPointerExit: { sidebarHovered = false; fullscreenExitHovered = false },
                   onWindowedControlHeightChange: { deckHeight = $0 }, pictureInPicture: pictureInPicture,
                   timeDisplay: $model.timeDisplay, timeEntryRequest: model.timeEntryRequest,
                   language: model.language)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            if chromeVisible, let status = model.fileStatus {
                Text(PlayerText.string(status))
                    .font(.caption).foregroundStyle(PlayerPalette.secondary)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(PlayerPalette.raised, in: RoundedRectangle(cornerRadius: 5))
                    .padding(.top, 38).padding(.leading, 12).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if chromeVisible {
                ZStack {
                    PlayerPalette.titleOverlay
                    Text(session.url?.lastPathComponent ?? PlayerAppBrand.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(PlayerPalette.primary)
                        .lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, model.fullscreen ? Self.fullscreenExitWidth + 16 : 80)
                }
                .frame(height: Self.titleBarHeight)
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            if chromeVisible, model.fullscreen {
                fullscreenExitButton
                    .padding(.top, (Self.titleBarHeight - Self.fullscreenExitHeight) / 2)
                    .padding(.trailing, Self.fullscreenExitTrailing)
            }
        }
        .overlay {
            if chromeVisible, model.showSidebar {
                GeometryReader { geometry in
                    sidebar
                        .frame(width: min(Self.sidebarWidth, geometry.size.width * 0.75),
                               height: max(1, geometry.size.height - Self.titleBarHeight - deckHeight))
                        .onHover { sidebarHovered = $0 }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, Self.titleBarHeight)
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: chromeVisible) { visible in
            if !visible {
                sidebarHovered = false
                fullscreenExitHovered = false
            }
            onChromeVisibilityChange(visible)
        }
        .onChange(of: model.showSidebar) { visible in if !visible { sidebarHovered = false } }
        .onChange(of: model.fullscreen) { fullscreen in if !fullscreen { fullscreenExitHovered = false } }
        .onAppear { onChromeVisibilityChange(chromeVisible) }
        .background(PlayerPalette.canvas)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, model.language.locale)
        .environment(\.playerLanguage, model.language)
        .overlay {
            if dropTargeted { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.contains(where: \.isFileURL) else { return false }
            model.open(urls)
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    private var fullscreenExitButton: some View {
        let title = PlayerText.string("Exit Full Screen")
        return Button(action: onFullscreen) {
            HStack(spacing: 6) {
                PlayerIcon("minimize", size: 16)
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(PlayerPalette.primary)
            .frame(width: Self.fullscreenExitWidth, height: Self.fullscreenExitHeight)
            .background(Color.white.opacity(fullscreenExitHovered ? 0.20 : 0.10),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { fullscreenExitHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("player-exit-fullscreen-header")
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if model.showPlaylistSection { playlistPanel }
                        if model.showMarkerSection { markerPanel.id("marker-section") }
                    }
                    .padding(.vertical, 10)
                }
                .onChange(of: session.url) { _ in if model.showPlaylistSection { scrollToCurrent(proxy) } }
                .onChange(of: model.showMarkerSection) { visible in if visible { proxy.scrollTo("marker-section", anchor: .top) } }
            }
        }
        .background(PlayerPalette.controlsOverlay)
        .foregroundStyle(PlayerPalette.primary)
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player-sidebar")
    }

    private var closeSidebarButton: some View {
        Button { model.toggleSidebar() } label: {
            PlayerIcon("x", size: 15).frame(width: 24, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(PlayerText.string("Hide Sidebar"))
        .accessibilityLabel(PlayerText.string("Hide Sidebar"))
    }

    private var playlistPanel: some View {
        VStack(spacing: 0) {
            HStack {
                Text(PlayerText.string("Playlist"))
                    .font(.system(size: 13, weight: .semibold))
                Text("\(model.playlist.count)")
                    .font(.caption).foregroundStyle(PlayerPalette.secondary)
                Spacer()
                if model.isLoadingPlaylist { ProgressView().controlSize(.small) }
                Button(action: model.chooseVideosForPlaylist) {
                    PlayerIcon("plus", size: 17).frame(width: 29, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(PlayerText.string("Add Videos…"))
                .accessibilityLabel(PlayerText.string("Add Videos…"))
                closeSidebarButton
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            if model.playlist.isEmpty {
                Text(PlayerText.string("No videos"))
                    .font(.caption).foregroundStyle(PlayerPalette.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 4)
            } else {
                LazyVStack(spacing: 2) {
                    ForEach(model.playlist, id: \.self) { url in
                        playlistRow(url).id(url)
                    }
                }
                .padding(.horizontal, 7).padding(.vertical, 4)
            }
        }
        .accessibilityIdentifier("player-playlist-panel")
    }

    private func scrollToCurrent(_ proxy: ScrollViewProxy) {
        if let url = session.url, model.playlist.contains(url) { proxy.scrollTo(url, anchor: .center) }
    }

    private func playlistRow(_ url: URL) -> some View {
        let current = session.url == url
        let targeted = dropTargetURL == url
        return Button { model.selectVideo(url) } label: {
            HStack(spacing: 9) {
                PlayerIcon(current ? (session.isPlaying ? "player-pause" : "player-play") : "movie", size: 19)
                    .foregroundStyle(current ? Color.accentColor : PlayerPalette.secondary)
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(url.deletingPathExtension().lastPathComponent)
                        .font(.system(size: 12, weight: current ? .semibold : .regular))
                        .foregroundStyle(PlayerPalette.primary)
                        .lineLimit(1).truncationMode(.middle)
                    Text(url.pathExtension.uppercased())
                        .font(.system(size: 10)).foregroundStyle(PlayerPalette.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7).padding(.vertical, 6)
            .frame(minHeight: 42)
            .background(current ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(url.lastPathComponent)
        .accessibilityAddTraits(current ? .isSelected : [])
        .help(url.path)
        .contextMenu { playlistMenu(url) }
        .onDrag { NSItemProvider(object: url.path as NSString) }
        .onDrop(of: [.text], isTargeted: Binding(get: { dropTargetURL == url }, set: { isTargeted in
            if isTargeted { dropTargetURL = url }
            else if dropTargetURL == url { dropTargetURL = nil }
        })) { providers in
            guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return false }
            let target = url
            provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let path = object as? String, !path.isEmpty else { return }
                Task { @MainActor in
                    model.movePlaylistItem(URL(fileURLWithPath: path).standardizedFileURL, before: target)
                }
            }
            return true
        }
    }

    @ViewBuilder private func playlistMenu(_ url: URL) -> some View {
        Button(PlayerText.string("Reveal in Finder")) { model.revealInFinder(url) }
        Button(PlayerText.string("Remove from Playlist")) { model.removeFromPlaylist(url) }
        Divider()
        Button(PlayerText.string("Move Up")) { model.movePlaylistItem(url, by: -1) }
            .disabled(!model.canMovePlaylistItem(url, by: -1))
        Button(PlayerText.string("Move Down")) { model.movePlaylistItem(url, by: 1) }
            .disabled(!model.canMovePlaylistItem(url, by: 1))
        Divider()
        Button(PlayerText.string("Sort by Name")) { model.sortPlaylistByName() }
            .disabled(model.playlist.count < 2)
    }

    private var markerPanel: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(PlayerText.string("Markers")).font(.system(size: 13, weight: .semibold))
                if model.catalogURL != nil {
                    Text(model.hiddenLabels.isEmpty ? "\(model.markers.count)" : "\(model.visibleMarkers.count)/\(model.markers.count)")
                        .font(.caption).foregroundStyle(PlayerPalette.secondary)
                }
                Spacer(minLength: 0)
                if !model.showPlaylistSection { closeSidebarButton }
            }
            .padding(.horizontal, 12)
            if model.catalogURL == nil {
                Button(action: model.chooseCatalog) {
                    HStack(spacing: 6) {
                        PlayerIcon("tag", size: 15)
                        Text(PlayerText.string("Connect Marker Database…")).font(.caption)
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(PlayerPalette.secondary)
                .padding(.horizontal, 12).padding(.vertical, 7)
            } else {
                markerHeader
                if model.visibleMarkers.isEmpty {
                    Text(PlayerText.string(model.markers.isEmpty ? model.catalogStatus : "Markers are hidden."))
                        .font(.caption).foregroundStyle(PlayerPalette.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                } else {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(model.visibleMarkers) { marker in
                            markerRow(marker)
                        }
                    }
                    .padding(.horizontal, 7).padding(.vertical, 5)
                }
            }
        }
        .accessibilityIdentifier("player-markers-panel")
    }

    private var markerHeader: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(model.catalogURL?.deletingLastPathComponent().lastPathComponent ?? "")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(PlayerPalette.primary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Menu {
                    Button(PlayerText.string("Show all labels"), action: model.showAllLabels)
                    Divider()
                    ForEach(model.labels, id: \.self) { label in
                        Toggle(label, isOn: Binding(get: { !model.hiddenLabels.contains(label) },
                                                    set: { model.setLabel(label, visible: $0) }))
                    }
                } label: {
                    PlayerIcon("tag", size: 16).frame(width: 24, height: 26)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(model.labels.isEmpty)
                .help(PlayerText.string("Filter Tags"))
                .accessibilityLabel(PlayerText.string("Filter Tags"))
                Menu {
                    Button(PlayerText.string("Refresh markers"), action: model.refreshMarkers)
                    Button(PlayerText.string("Connect Marker Database…"), action: model.chooseCatalog)
                    Toggle(PlayerText.string("Show Timeline Markers"), isOn: $model.showTimelineMarkers)
                    Divider()
                    Button(PlayerText.string("Disconnect database"), action: model.disconnectCatalog)
                } label: { PlayerIcon("dots", size: 18).frame(width: 24, height: 26) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(PlayerText.string("Marker Data"))
                .accessibilityLabel(PlayerText.string("Marker Data"))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private func markerRow(_ marker: PlaybackMarker) -> some View {
        let current = abs(session.position - marker.time) < 0.035
        return Button { session.seek(to: marker.time) } label: {
            HStack(spacing: 8) {
                Circle().fill(PlayerPalette.marker).frame(width: 6, height: 6)
                VStack(alignment: .leading, spacing: 3) {
                    Text(marker.label).font(.system(size: 12, weight: current ? .semibold : .regular))
                        .foregroundStyle(PlayerPalette.primary).lineLimit(2)
                    Text(PlayerTime.code(marker.time)).font(.system(.caption, design: .monospaced))
                        .foregroundStyle(PlayerPalette.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(current ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(PlayerText.string("Go to marker"))
        .accessibilityLabel("\(marker.label), \(PlayerTime.code(marker.time))")
    }

}
