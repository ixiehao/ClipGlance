import AppKit
import SwiftUI

@MainActor
struct FilmstripView: View {
    @ObservedObject var session: PlaybackSession
    @ObservedObject var sampler: FilmstripSampler
    let axis: TimeAxis
    var onActivate: () -> Void
    var timelineLabel: String? = nil
    var timelineHelp: String? = nil
    var isEnabled = true
    @StateObject private var hoverSampler = HoverFrameSampler()
    @State private var hover: CGFloat?
    @State private var lastDragTranslation: CGFloat?
    @State private var clickTarget: Double?
    @State private var dragging = false
    @GestureState private var tracking = false
    @Environment(\.playerLanguage) private var language

    private struct Request: Hashable {
        let media: UUID
        let axis: TimeAxis
        let count: Int
        let ready: Bool
        /// Changes only when the cache was suspended and shown again, never
        /// per decoded frame, so the load task restarts exactly once on restore.
        let reload: Int
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let height = geometry.size.height
            let count = min(16, max(6, Int(width / 82)))
            let cellWidth = max(1, (width - CGFloat(count - 1)) / CGFloat(count))
            let request = Request(media: session.mediaID, axis: axis, count: count,
                                  ready: session.isReady && isEnabled, reload: sampler.reloadToken)
            let displayed = sampler.displayedSamples(mediaID: session.mediaID, axis: axis, count: count)
            ZStack(alignment: .leading) {
                HStack(spacing: 1) {
                    ForEach(0..<count, id: \.self) { index in
                        ZStack {
                            Rectangle().fill(PlayerPalette.raised)
                            if displayed.indices.contains(index), let sample = displayed[index] {
                                thumbnail(sample.image, width: cellWidth, height: height)
                            } else if session.isReady {
                                Rectangle().fill(.secondary.opacity(0.1))
                            }
                        }
                        .frame(width: cellWidth, height: height)
                        .clipped()
                    }
                }
                if session.isReady {
                    let offset = width * CGFloat(axis.fraction(for: session.position))
                    Rectangle().fill(Color.accentColor).frame(width: 2)
                        .shadow(color: .black.opacity(0.5), radius: 1)
                        .offset(x: max(0, min(width - 2, offset - 1)))
                        .allowsHitTesting(false)
                    if let hover {
                        let browsing = dragging || session.activeScrub != nil
                        let guide = browsing ? offset : hover
                        Rectangle().fill(.white.opacity(0.7)).frame(width: 1)
                            .offset(x: max(0, min(width - 1, guide))).allowsHitTesting(false)
                        Text(PlayerTime.code(browsing ? session.position : axis.time(at: hover, width: width)))
                            .font(.system(.caption2, design: .monospaced).weight(.medium))
                            .padding(.horizontal, 5).padding(.vertical, 3)
                            .foregroundStyle(.white)
                            .background(.black.opacity(0.83), in: RoundedRectangle(cornerRadius: 4))
                            .position(x: min(width - 50, max(50, guide)), y: height - 11)
                            .allowsHitTesting(false)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($tracking) { _, tracking, _ in tracking = true }
                .onChanged { value in
                    guard session.isReady, isEnabled else { return }
                    let x = value.location.x
                    let translation = value.translation.width
                    if lastDragTranslation == nil {
                        clickTarget = FilmstripSampler.clickTime(at: x, width: width, axis: axis, displayed: displayed)
                    }
                    if dragging || abs(translation) >= 3 {
                        let fine = NSEvent.modifierFlags.contains(.option)
                        let target: Double
                        if dragging, let previous = lastDragTranslation {
                            target = axis.dragTime(from: session.position, delta: translation - previous, width: width, fine: fine)
                        } else if fine {
                            target = axis.dragTime(from: session.position, delta: translation, width: width, fine: true)
                        } else {
                            target = axis.time(at: x, width: width)
                        }
                        dragging = true
                        onActivate()
                        session.scrub(to: target, surface: .filmstripDrag)
                        requestPreview(at: x, width: width, dragging: true)
                    }
                    lastDragTranslation = translation
                }
                .onEnded { _ in
                    if !dragging, let clickTarget, session.isReady, isEnabled {
                        onActivate()
                        session.scrub(to: clickTarget, surface: .filmstripDrag)
                    }
                    finishDrag()
                })
            .onChange(of: tracking) { active in
                if !active { Task { @MainActor in if !tracking { finishDrag() } } }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): requestPreview(at: point.x, width: width, dragging: dragging)
                case .ended: hover = nil; hoverSampler.clear()
                }
            }
            .onChange(of: axis) { _ in
                if let hover, !dragging { hoverSampler.clear(); requestPreview(at: hover, width: width) }
            }
            .onChange(of: session.activeScrub) { surface in
                if surface == nil, let hover, !dragging { requestPreview(at: hover, width: width) }
                else if surface != .filmstripDrag { hoverSampler.clear() }
            }
            .overlay(alignment: .topLeading) {
                if let hover, let sample = hoverSampler.sample, sample.mediaID == session.mediaID, axis.contains(sample.actualTime) {
                    let popupWidth = min(320, width)
                    let aspect = session.displaySize.map { $0.width / $0.height } ?? (16.0 / 9)
                    let popupHeight = min(240, popupWidth / max(0.1, aspect))
                    VStack(spacing: 4) {
                        thumbnail(sample.image, width: popupWidth, height: popupHeight)
                        Text(PlayerTime.code(sample.actualTime))
                            .font(.system(.caption, design: .monospaced).weight(.medium))
                            .padding(.bottom, 5)
                    }
                    .foregroundStyle(PlayerPalette.primary)
                    .background(.black, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(PlayerPalette.separator) }
                    .position(x: min(width - popupWidth / 2, max(popupWidth / 2, hover)), y: -popupHeight / 2 - 20)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .timelineWheelSeek(isEnabled: session.isReady && isEnabled, session: session, axis: axis, priority: 1,
                               onMove: { onActivate(); session.scrubByWheel($0, surface: .filmstripWheel) },
                               onEnd: { session.finishScrub(.filmstripWheel) })
            .task(id: request) {
                await sampler.load(asset: session.isReady && isEnabled ? session.asset : nil, mediaID: session.mediaID,
                                   axis: axis, count: count, priority: session.position)
            }
            .accessibilityRepresentation {
                Slider(value: Binding(get: { min(axis.end, max(axis.start, session.position)) }, set: { onActivate(); session.seek(to: $0) }),
                       in: axis.start...max(axis.start + 0.001, axis.end)) { Text(timelineLabel ?? PlayerText.string("Video timeline", language: language)) }
                    .accessibilityValue(PlayerTime.code(session.position))
                    .accessibilityIdentifier("player-filmstrip")
                    .disabled(!session.isReady || !isEnabled)
            }
            .help(timelineHelp ?? PlayerText.string("Click a thumbnail to seek to its frame. Drag or scroll to browse.", language: language))
        }
        .frame(height: 62)
        .onDisappear { finishDrag(); session.finishScrub(.filmstripWheel); hoverSampler.clear() }
    }

    private func thumbnail(_ image: CGImage, width: CGFloat, height: CGFloat) -> some View {
        let odd = !session.rotationQuarterTurns.isMultiple(of: 2)
        return Image(decorative: image, scale: 1).resizable().scaledToFit()
            .frame(width: odd ? height : width, height: odd ? width : height)
            .rotationEffect(.degrees(Double(session.rotationQuarterTurns) * 90))
            .frame(width: width, height: height)
    }

    private func requestPreview(at x: CGFloat, width: CGFloat, dragging: Bool = false) {
        guard session.isReady, isEnabled else { return }
        hover = min(width, max(0, x))
        // The player is already decoding the browsed frame during scrolling.
        // Avoid competing hover requests until the wheel gesture has settled.
        if let surface = session.activeScrub, surface != .filmstripDrag { return }
        let time = dragging ? session.position : axis.time(at: x, width: width)
        // The media end is exclusive. Hovering the right edge should still
        // request the last real frame, just like an exact frame capture.
        hoverSampler.request(asset: session.asset, mediaID: session.mediaID,
                             time: min(time, max(0, session.duration - 1.0 / 60_000)), dragging: dragging)
    }

    private func finishDrag() {
        lastDragTranslation = nil
        clickTarget = nil
        dragging = false
        session.finishScrub(.filmstripDrag)
    }
}

@MainActor
struct MarkerLane: View {
    @Environment(\.playerLanguage) private var language
    let markers: [PlaybackMarker]
    let axis: TimeAxis
    let seek: (Double) -> Void
    var nearbyLabel: String? = nil

    private struct Group: Identifiable {
        var markers: [PlaybackMarker]
        var x: Double
        var id: String { markers[0].id }
    }

    private func groups(width: Double) -> [Group] {
        guard axis.span > 0 else { return [] }
        var result: [Group] = []
        for marker in markers.filter({ axis.contains($0.time) }).sorted(by: { $0.time < $1.time }) {
            let x = axis.fraction(for: marker.time) * width
            if let last = result.last, x - last.x < 15 {
                result[result.count - 1].markers.append(marker)
            } else {
                result.append(Group(markers: [marker], x: x))
            }
        }
        return result
    }

    var body: some View {
        GeometryReader { geometry in
            ForEach(groups(width: geometry.size.width)) { group in
                if group.markers.count == 1, let marker = group.markers.first {
                    Button { seek(marker.time) } label: { pin(count: 1) }
                        .buttonStyle(.plain)
                        .help("\(marker.label) · \(PlayerTime.code(marker.time))")
                        .accessibilityLabel("\(marker.label), \(PlayerTime.code(marker.time))")
                        .position(x: group.x, y: 9)
                } else {
                    Menu {
                        ForEach(group.markers) { marker in
                            Button("\(marker.label) · \(PlayerTime.code(marker.time))") { seek(marker.time) }
                        }
                    } label: { pin(count: group.markers.count) }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel(nearbyLabel ?? PlayerText.string("Nearby markers", language: language))
                    .position(x: group.x, y: 9)
                }
            }
        }
        .frame(height: 18)
    }

    private func pin(count: Int) -> some View {
        ZStack {
            Capsule().fill(PlayerPalette.marker).frame(width: count == 1 ? 7 : 16, height: 9)
            if count > 1 { Text("\(min(count, 9))\(count > 9 ? "+" : "")").font(.system(size: 7, weight: .bold)).foregroundStyle(.black) }
        }
        .frame(width: 20, height: 18)
        .contentShape(Rectangle())
    }
}

/// Embeds the same frame sampler, hover preview, time axis and marker lane in
/// a host that already owns its video surface and playback controls.
@MainActor
public struct EmbeddedFilmstrip: View {
    @ObservedObject private var session: PlaybackSession
    @StateObject private var sampler: FilmstripSampler
    @State private var anchor = 0.0
    private let markers: [PlaybackMarker]
    private let range: FilmstripRange
    private let timelineLabel: String?
    private let timelineHelp: String?
    private let nearbyLabel: String?
    private let onActivate: () -> Void
    private let onSelectMarker: ((Double) -> Void)?
    private let isEnabled: Bool

    public init(session: PlaybackSession, markers: [PlaybackMarker] = [], range: FilmstripRange = .whole,
                timelineLabel: String? = nil, timelineHelp: String? = nil, nearbyLabel: String? = nil,
                isEnabled: Bool = true, onActivate: @escaping () -> Void = {}, onSelectMarker: ((Double) -> Void)? = nil) {
        self.session = session
        self.markers = markers
        self.range = range
        self.timelineLabel = timelineLabel
        self.timelineHelp = timelineHelp
        self.nearbyLabel = nearbyLabel
        self.isEnabled = isEnabled
        self.onActivate = onActivate
        self.onSelectMarker = onSelectMarker
        _sampler = StateObject(wrappedValue: FilmstripSampler(maximumConcurrentDecoders: 1))
    }

    private var axis: TimeAxis { TimeAxis(duration: session.duration, window: range.duration, center: anchor) }

    public var body: some View {
        VStack(spacing: 3) {
            if !markers.isEmpty {
                MarkerLane(markers: markers, axis: axis, seek: { time in
                    guard isEnabled else { return }
                    onActivate()
                    if let onSelectMarker { onSelectMarker(time) } else { session.seek(to: time) }
                }, nearbyLabel: nearbyLabel)
            }
            FilmstripView(session: session, sampler: sampler, axis: axis, onActivate: onActivate,
                          timelineLabel: timelineLabel, timelineHelp: timelineHelp, isEnabled: isEnabled)
                .id(session.mediaID)
                .zIndex(1)
        }
        .disabled(!isEnabled)
        .onAppear { anchor = session.position }
        .onChange(of: range) { _ in anchor = session.position }
        .onChange(of: session.mediaID) { media in sampler.reset(for: media); anchor = session.position }
        .onChange(of: session.position) { position in
            if let next = axis.followAnchor(for: position, duration: session.duration, dragging: session.activeScrub != nil) {
                anchor = next
            }
        }
    }
}
