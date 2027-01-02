import AppKit
import SwiftUI

struct FilmstripGeometry: Equatable {
    static let maximumHeight: CGFloat = 62
    let width: CGFloat
    let height: CGFloat
    let tileWidth: CGFloat
    let tileCount: Int
    let sampleCount: Int

    init(width: CGFloat, displaySize: CGSize?, displayScale: CGFloat = 2) {
        self.width = width
        let size = displaySize ?? CGSize(width: 16, height: 9)
        let ratio = size.width / size.height
        let aspect = ratio.isFinite && ratio > 0 ? ratio : 16.0 / 9
        // A video narrower than a physical pixel cannot be drawn more finely.
        let widest = max(1 / max(1, displayScale), Self.maximumHeight * aspect)
        // Round the tile count up, then shrink every frame proportionally so
        // the right edge lands on a full frame and the height never exceeds 62.
        tileCount = max(1, Int(ceil(width / widest - 0.000_000_001)))
        tileWidth = width / CGFloat(tileCount)
        height = min(Self.maximumHeight, tileWidth / aspect)
        // Bound only decoding, not the natural size of a tile. On an
        // exceptionally narrow source, several tiles can reuse a representative.
        sampleCount = min(tileCount, 96)
    }

    func rect(for index: Int) -> CGRect {
        let start = width * CGFloat(index) / CGFloat(tileCount)
        let end = width * CGFloat(index + 1) / CGFloat(tileCount)
        return CGRect(x: start, y: 0, width: end - start, height: height)
    }

    func sampleIndex(for index: Int) -> Int {
        guard tileCount > sampleCount else { return index }
        let fraction = (Double(index) + 0.5) / Double(tileCount)
        return min(sampleCount - 1, Int(fraction * Double(sampleCount)))
    }
}

/// Resolve the height from the width offered by the parent in the same layout
/// pass, including after a resize or a change in the video's display aspect.
struct FilmstripHeightLayout: Layout {
    let displaySize: CGSize?
    let displayScale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(1, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 10)
        let geometry = FilmstripGeometry(width: width, displaySize: displaySize, displayScale: displayScale)
        return CGSize(width: width, height: geometry.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// Every natural-aspect tile fits completely on the common drawing surface.
struct FilmstripImages: View, Equatable {
    let geometry: FilmstripGeometry
    let images: [CGImage?]
    let rotation: Int
    let ready: Bool

    nonisolated static func == (lhs: FilmstripImages, rhs: FilmstripImages) -> Bool {
        lhs.geometry == rhs.geometry && lhs.rotation == rhs.rotation && lhs.ready == rhs.ready
            && lhs.images.count == rhs.images.count && zip(lhs.images, rhs.images).allSatisfy { $0.0 === $0.1 }
    }

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(Path(bounds), with: .color(PlayerPalette.raised))
            if ready { context.fill(Path(bounds), with: .color(.secondary.opacity(0.1))) }
            let odd = !rotation.isMultiple(of: 2)
            for index in 0..<geometry.tileCount {
                let sampleIndex = geometry.sampleIndex(for: index)
                guard images.indices.contains(sampleIndex), let image = images[sampleIndex] else { continue }
                let tile = geometry.rect(for: index)
                let sourceWidth = odd ? tile.height : tile.width
                let sourceHeight = odd ? tile.width : tile.height
                var tileContext = context
                tileContext.translateBy(x: tile.midX, y: tile.midY)
                tileContext.rotate(by: .degrees(Double(rotation) * 90))
                tileContext.draw(Image(decorative: image, scale: 1),
                                 in: CGRect(x: -sourceWidth / 2, y: -sourceHeight / 2,
                                            width: sourceWidth, height: sourceHeight))
            }
        }
        .frame(width: geometry.width, height: geometry.height)
        .clipped()
    }
}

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
    @Environment(\.displayScale) private var displayScale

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
        FilmstripHeightLayout(displaySize: session.displaySize, displayScale: displayScale) {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                let strip = FilmstripGeometry(width: width, displaySize: session.displaySize, displayScale: displayScale)
                let height = strip.height
                let request = Request(media: session.mediaID, axis: axis, count: strip.sampleCount,
                                      ready: session.isReady && isEnabled, reload: sampler.reloadToken)
                let displayed = sampler.displayedSamples(mediaID: session.mediaID, axis: axis, count: strip.sampleCount)
                ZStack(alignment: .leading) {
                    FilmstripImages(geometry: strip, images: displayed.map { $0?.image },
                                    rotation: session.rotationQuarterTurns, ready: session.isReady)
                        .equatable()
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
                            if height >= 22 {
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
                }
                .clipped()
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($tracking) { _, tracking, _ in tracking = true }
                    .onChanged { value in
                        guard session.isReady, isEnabled else { return }
                        let x = value.location.x
                        let translation = value.translation.width
                        if lastDragTranslation == nil {
                            // Use the same continuous time axis as the hover guide.
                            // Cache reflows and thumbnail sampling must not move a click.
                            clickTarget = axis.time(at: value.startLocation.x, width: width)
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
                        let odd = !session.rotationQuarterTurns.isMultiple(of: 2)
                        let aspect = odd ? CGFloat(sample.image.height) / CGFloat(sample.image.width)
                                         : CGFloat(sample.image.width) / CGFloat(sample.image.height)
                        let popupWidth = min(320, width, 240 * aspect)
                        let popupHeight = popupWidth / aspect
                        VStack(spacing: 4) {
                            FilmstripThumbnail(image: sample.image, rotation: session.rotationQuarterTurns,
                                               size: CGSize(width: popupWidth, height: popupHeight))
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
                    // Geometry is updated immediately. Wait briefly before
                    // decoding a new grid so live resizing can reuse the old
                    // thumbnails instead of repeatedly restarting both decoders.
                    if sampler.isReflowing(mediaID: request.media, axis: request.axis, count: request.count) {
                        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                    }
                    guard !Task.isCancelled else { return }
                    await sampler.load(asset: session.isReady && isEnabled ? session.asset : nil, mediaID: session.mediaID,
                                       axis: axis, count: strip.sampleCount, priority: session.position,
                                       compatibility: session.isReady && isEnabled ? session.compatibilityPlayback : nil)
                }
                .accessibilityRepresentation {
                    Slider(value: Binding(get: { min(axis.end, max(axis.start, session.position)) }, set: { onActivate(); session.seek(to: $0) }),
                           in: axis.start...max(axis.start + 0.001, axis.end)) { Text(timelineLabel ?? PlayerText.string("Video timeline", language: language)) }
                        .accessibilityValue(PlayerTime.code(session.position))
                        .accessibilityIdentifier("player-filmstrip")
                        .disabled(!session.isReady || !isEnabled)
                }
                .help(timelineHelp ?? PlayerText.string("Click at the white line to seek. Drag or scroll to browse.", language: language))
            }
        }
        .onDisappear { finishDrag(); session.finishScrub(.filmstripWheel); hoverSampler.clear() }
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
                             time: min(time, max(0, session.duration - 1.0 / 60_000)), dragging: dragging,
                             compatibility: session.compatibilityPlayback)
    }

    private func finishDrag() {
        lastDragTranslation = nil
        clickTarget = nil
        dragging = false
        session.finishScrub(.filmstripDrag)
    }
}

/// The hover preview retains the complete rotated image.
struct FilmstripThumbnail: View {
    let image: CGImage
    let rotation: Int
    let size: CGSize

    var body: some View {
        let odd = !rotation.isMultiple(of: 2)
        Image(decorative: image, scale: 1).resizable()
            .scaledToFit()
            .frame(width: odd ? size.height : size.width, height: odd ? size.width : size.height)
            .clipped()
            .rotationEffect(.degrees(Double(rotation) * 90))
            .frame(width: size.width, height: size.height)
            .clipped()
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
            FilmstripView(session: session, sampler: sampler, axis: axis, onActivate: onActivate,
                          timelineLabel: timelineLabel, timelineHelp: timelineHelp, isEnabled: isEnabled)
                .id(session.mediaID)
                .zIndex(1)
            if !markers.isEmpty {
                MarkerLane(markers: markers, axis: axis, seek: { time in
                    guard isEnabled else { return }
                    onActivate()
                    if let onSelectMarker { onSelectMarker(time) } else { session.seek(to: time) }
                }, nearbyLabel: nearbyLabel)
            }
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
