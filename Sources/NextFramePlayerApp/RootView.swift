import AppKit
import SwiftUI
import NextFramePlayerKit

@MainActor
struct RootView: View {
    static let sidebarWidth: CGFloat = 251
    @ObservedObject var model: PlayerModel
    @ObservedObject var session: PlaybackSession
    let onFullscreen: () -> Void
    let onControlHeightChange: (CGFloat) -> Void
    let onPresentationChange: (Bool, Bool) -> Void
    @State private var dropTargeted = false
    @State private var chromeVisible = true
    @State private var sidebarHovered = false
    @State private var deckHeight: CGFloat = 165

    private var overlaysChrome: Bool { model.fullscreen || session.hasPlaybackIntent }

    var body: some View {
        HStack(spacing: 0) {
            PlayerView(session: session, markers: model.timelineMarkers,
                       onOpen: model.chooseVideo,
                       onPrevious: { model.navigate(-1) }, onNext: { model.navigate(1) },
                       onFullscreen: onFullscreen, filmstripVisibility: $model.showFilmstrip, filmstripRange: $model.filmstripRange,
                       previousEnabled: model.canNavigate(-1), nextEnabled: model.canNavigate(1),
                       onTogglePlaylist: model.togglePlaylist, playlistVisible: model.isPlaylistVisible,
                       fullscreen: model.fullscreen, immersivePlayback: true, holdChromeVisible: sidebarHovered,
                       onChromeVisibilityChange: { chromeVisible = $0 },
                       onWindowedControlHeightChange: { height in
                           deckHeight = height
                           onControlHeightChange(height)
                       })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topLeading) {
                    if let status = model.fileStatus {
                        Text(PlayerText.string(status))
                            .font(.caption).foregroundStyle(PlayerPalette.secondary)
                            .padding(.horizontal, 9).padding(.vertical, 6)
                            .background(PlayerPalette.raised, in: RoundedRectangle(cornerRadius: 5))
                            .padding(12).allowsHitTesting(false)
                    }
                }
            if model.showSidebar, !overlaysChrome {
                Rectangle().fill(PlayerPalette.separator).frame(width: 1)
                sidebar.frame(width: Self.sidebarWidth - 1)
            }
        }
        .overlay(alignment: .top) {
            if overlaysChrome, chromeVisible, session.isReady {
                ZStack {
                    Color.black.opacity(0.68)
                    if model.fullscreen {
                        Text(session.url?.lastPathComponent ?? "NextFramePlayer")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(PlayerPalette.primary)
                            .lineLimit(1).truncationMode(.middle)
                            .padding(.horizontal, 80)
                    }
                }
                .frame(height: 32)
                .allowsHitTesting(false)
            }
        }
        .overlay {
            if overlaysChrome, chromeVisible, model.showSidebar {
                GeometryReader { geometry in
                    sidebar
                        .frame(width: min(Self.sidebarWidth, geometry.size.width * 0.75),
                               height: max(1, geometry.size.height - 32 - deckHeight))
                        .onHover { sidebarHovered = $0 }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 32)
                }
            }
        }
        .ignoresSafeArea(.container, edges: overlaysChrome ? .top : [])
        .onChange(of: overlaysChrome) { _ in
            sidebarHovered = false
            onPresentationChange(session.hasPlaybackIntent, chromeVisible)
        }
        .onChange(of: session.hasPlaybackIntent) { _ in onPresentationChange(session.hasPlaybackIntent, chromeVisible) }
        .onChange(of: chromeVisible) { visible in
            if !visible { sidebarHovered = false }
            onPresentationChange(session.hasPlaybackIntent, visible)
        }
        .onChange(of: model.showSidebar) { visible in if !visible { sidebarHovered = false } }
        .onAppear { onPresentationChange(session.hasPlaybackIntent, chromeVisible) }
        .background(PlayerPalette.canvas)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, model.language.locale)
        .overlay {
            if dropTargeted { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.contains(where: \.isFileURL) else { return false }
            model.open(urls)
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker(PlayerText.string("Sidebar"), selection: $model.sidebarPage) {
                    Text(PlayerText.string("Playlist")).tag(SidebarPage.playlist)
                    Text(PlayerText.string("Markers")).tag(SidebarPage.markers)
                }
                .pickerStyle(.segmented).labelsHidden()
                Button { model.toggleSidebar() } label: {
                    PlayerIcon("x", size: 15).frame(width: 24, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(PlayerText.string("Hide Sidebar"))
                .accessibilityLabel(PlayerText.string("Hide Sidebar"))
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            Rectangle().fill(PlayerPalette.separator).frame(height: 1)
            switch model.sidebarPage {
            case .playlist: playlistPanel
            case .markers: markerPanel
            }
        }
        .background(PlayerPalette.panel)
        .foregroundStyle(PlayerPalette.primary)
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player-sidebar")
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
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            if model.playlist.isEmpty {
                emptyPane(icon: "movie", title: "No videos", actionTitle: "Add Videos…", action: model.chooseVideosForPlaylist)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(model.playlist, id: \.self) { url in
                                playlistRow(url).id(url)
                            }
                        }
                        .padding(.horizontal, 7).padding(.vertical, 4)
                    }
                    .onAppear { scrollToCurrent(proxy) }
                    .onChange(of: session.url) { _ in scrollToCurrent(proxy) }
                    .onChange(of: model.playlist) { _ in scrollToCurrent(proxy) }
                }
            }
        }
        .accessibilityIdentifier("player-playlist-panel")
    }

    private func scrollToCurrent(_ proxy: ScrollViewProxy) {
        if let url = session.url, model.playlist.contains(url) { proxy.scrollTo(url, anchor: .center) }
    }

    private func playlistRow(_ url: URL) -> some View {
        let current = session.url == url
        return Button { model.selectVideo(url) } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5).fill(current ? Color.accentColor.opacity(0.25) : PlayerPalette.raised)
                    PlayerIcon(current ? (session.isPlaying ? "player-pause" : "player-play") : "movie", size: 19)
                        .foregroundStyle(current ? Color.accentColor : PlayerPalette.secondary)
                }
                .frame(width: 38, height: 28)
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
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(url.lastPathComponent)
        .accessibilityAddTraits(current ? .isSelected : [])
        .help(url.path)
    }

    private var markerPanel: some View {
        VStack(spacing: 0) {
            if model.catalogURL == nil {
                emptyPane(icon: "tag", title: "Browse saved video moments", detail: "Connect a marker database to view saved labels and time points.",
                          actionTitle: "Connect Marker Database…", action: model.chooseCatalog)
            } else {
                markerHeader
                if model.visibleMarkers.isEmpty {
                    Spacer(minLength: 12)
                    Text(PlayerText.string(model.markers.isEmpty ? model.catalogStatus : "Markers are hidden."))
                        .font(.callout).foregroundStyle(PlayerPalette.secondary).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity).padding(14)
                    Spacer(minLength: 12)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(model.visibleMarkers) { marker in
                                markerRow(marker)
                            }
                        }
                        .padding(.horizontal, 7).padding(.vertical, 5)
                    }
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
            if !model.markers.isEmpty {
                Text("\(model.visibleMarkers.count) / \(model.markers.count) \(PlayerText.string("Markers"))")
                    .font(.caption).foregroundStyle(PlayerPalette.secondary)
            } else {
                Text(PlayerText.string(model.catalogStatus)).font(.caption).foregroundStyle(PlayerPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(PlayerPalette.separator).frame(height: 1) }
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

    private func emptyPane(icon: String, title: String, detail: String? = nil, actionTitle: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 11) {
            Spacer(minLength: 0)
            PlayerIcon(icon, size: 29).foregroundStyle(PlayerPalette.secondary)
            Text(PlayerText.string(title)).font(.system(size: 13, weight: .medium))
                .foregroundStyle(PlayerPalette.primary).multilineTextAlignment(.center)
            if let detail {
                Text(PlayerText.string(detail)).font(.caption).foregroundStyle(PlayerPalette.secondary).multilineTextAlignment(.center)
            }
            Button(PlayerText.string(actionTitle), action: action).controlSize(.small)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(17)
    }
}
