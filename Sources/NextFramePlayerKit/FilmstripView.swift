import AppKit
import MediaPlayback
import SwiftUI

@MainActor
struct FilmstripView: View {
    @ObservedObject var session: PlaybackSession
    @ObservedObject var sampler: FilmstripSampler
    let axis: TimeAxis
    var onActivate: () -> Void
    @StateObject private var hoverSampler = HoverFrameSampler()
    @State private var hover: CGFloat?
    @State private var lastDragX: CGFloat?
    @State private var clickTarget: Double?
    @State private var dragging = false
    @GestureState private var tracking = false

    private struct Request: Hashable {
        let media: UUID
        let axis: TimeAxis
        let count: Int
        let ready: Bool
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let height = geometry.size.height
            let count = min(16, max(6, Int(width / 82)))
            let cellWidth = max(1, (width - CGFloat(count - 1)) / CGFloat(count))
            let request = Request(media: session.mediaID, axis: axis, count: count, ready: session.isReady)
            let times = axis.sampleTimes(count: count)
            ZStack(alignment: .leading) {
                HStack(spacing: 1) {
                    ForEach(0..<count, id: \.self) { index in
                        ZStack {
                            Rectangle().fill(PlayerPalette.raised)
                            if times.indices.contains(index), let sample = displayedSample(at: times[index], count: count) {
                                Image(decorative: sample.image, scale: 1).resizable().scaledToFit()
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
                        Rectangle().fill(.white.opacity(0.7)).frame(width: 1)
                            .offset(x: max(0, min(width - 1, hover))).allowsHitTesting(false)
                        Text(PlayerTime.code(axis.time(at: hover, width: width)))
                            .font(.system(.caption2, design: .monospaced).weight(.medium))
                            .padding(.horizontal, 5).padding(.vertical, 3)
                            .foregroundStyle(.white)
                            .background(.black.opacity(0.83), in: RoundedRectangle(cornerRadius: 4))
                            .position(x: min(width - 50, max(50, hover)), y: height - 11)
                            .allowsHitTesting(false)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($tracking) { _, tracking, _ in tracking = true }
                .onChanged { value in
                    guard session.isReady else { return }
                    let x = value.location.x
                    if lastDragX == nil {
                        clickTarget = sampler.clickTime(at: x, width: width, mediaID: session.mediaID, axis: axis, count: count)
                    }
                    if dragging || abs(value.translation.width) >= 3 {
                        let scale = NSEvent.modifierFlags.contains(.option) ? 0.2 : 1.0
                        let target: Double
                        if dragging, let previous = lastDragX {
                            target = session.position + Double(x - previous) / Double(width) * axis.span * scale
                        } else if scale < 1 {
                            target = session.position + Double(value.translation.width) / Double(width) * axis.span * scale
                        } else {
                            target = axis.time(at: x, width: width)
                        }
                        dragging = true
                        onActivate()
                        session.scrub(to: target, surface: .filmstripDrag)
                        requestPreview(at: x, width: width, dragging: true)
                    }
                    lastDragX = x
                }
                .onEnded { _ in
                    if !dragging, let clickTarget, session.isReady {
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
                case .active(let point): requestPreview(at: point.x, width: width)
                case .ended: hover = nil; hoverSampler.clear()
                }
            }
            .onChange(of: axis) { _ in
                if let hover { hoverSampler.clear(); requestPreview(at: hover, width: width, dragging: dragging) }
            }
            .overlay(alignment: .topLeading) {
                if let hover, let sample = hoverSampler.sample, sample.mediaID == session.mediaID, axis.contains(sample.actualTime) {
                    let popupWidth = min(320, width)
                    let popupHeight = popupWidth * 9 / 16
                    VStack(spacing: 4) {
                        Image(decorative: sample.image, scale: 1).resizable().scaledToFit()
                            .frame(width: popupWidth, height: popupHeight)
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
            .playbackWheelSeek(isEnabled: session.isReady,
                               onMove: { onActivate(); session.scrubByWheel($0, surface: .filmstripWheel) },
                               onEnd: { session.finishScrub(.filmstripWheel) })
            .task(id: request) {
                await sampler.load(asset: session.isReady ? session.asset : nil, mediaID: session.mediaID,
                                   axis: axis, count: count, priority: session.position)
            }
            .accessibilityRepresentation {
                Slider(value: Binding(get: { min(axis.end, max(axis.start, session.position)) }, set: { session.seek(to: $0) }),
                       in: axis.start...max(axis.start + 0.001, axis.end)) { Text(PlayerText.string("Video timeline")) }
                    .accessibilityValue(PlayerTime.code(session.position))
                    .accessibilityIdentifier("player-filmstrip")
                    .disabled(!session.isReady)
            }
            .help(PlayerText.string("Click a thumbnail to seek to its frame. Drag or scroll to browse."))
        }
        .frame(height: 62)
        .onDisappear { finishDrag(); session.finishScrub(.filmstripWheel); hoverSampler.clear() }
    }

    private func displayedSample(at time: Double, count: Int) -> FilmstripSample? {
        sampler.sample(at: time, mediaID: session.mediaID, axis: axis, count: count)
    }

    private func requestPreview(at x: CGFloat, width: CGFloat, dragging: Bool = false) {
        guard session.isReady else { return }
        hover = min(width, max(0, x))
        hoverSampler.request(asset: session.asset, mediaID: session.mediaID,
                             time: axis.time(at: x, width: width), dragging: dragging)
    }

    private func finishDrag() {
        lastDragX = nil
        clickTarget = nil
        dragging = false
        session.finishScrub(.filmstripDrag)
    }
}

@MainActor
struct MarkerLane: View {
    let markers: [PlaybackMarker]
    let duration: Double
    let seek: (Double) -> Void

    private struct Group: Identifiable {
        var markers: [PlaybackMarker]
        var x: Double
        var id: String { markers[0].id }
    }

    private func groups(width: Double) -> [Group] {
        guard duration.isFinite, duration > 0 else { return [] }
        var result: [Group] = []
        for marker in markers.filter({ $0.time.isFinite && $0.time >= 0 && $0.time <= duration }).sorted(by: { $0.time < $1.time }) {
            let x = max(6, min(width - 6, marker.time / duration * width))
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
                    .accessibilityLabel(PlayerText.string("Nearby markers"))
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
