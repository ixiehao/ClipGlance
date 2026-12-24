import AVFoundation
import MediaPlayback
import SwiftUI

struct FilmstripSample {
    let image: CGImage
    let actualTime: Double
}

@MainActor
final class FilmstripSampler: ObservableObject {
    @Published private(set) var samples: [Int: FilmstripSample] = [:]
    private var requestID = UUID()

    static func times(duration: Double, count: Int) -> [Double] {
        guard duration.isFinite, duration > 0, count > 0 else { return [] }
        return (0..<count).map { (Double($0) + 0.5) * duration / Double(count) }
    }

    func load(asset: AVURLAsset?, duration: Double, count: Int) async {
        let request = UUID()
        requestID = request
        samples = [:]
        guard let asset else { return }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 224, height: 144)
        generator.requestedTimeToleranceBefore = CMTime(seconds: min(0.5, duration / Double(count * 4)), preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        await withTaskCancellationHandler {
            for (index, time) in Self.times(duration: duration, count: count).enumerated() {
                guard !Task.isCancelled, requestID == request else { return }
                guard let result = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 60_000)) else { continue }
                guard !Task.isCancelled, requestID == request else { return }
                samples[index] = FilmstripSample(image: result.image, actualTime: result.actualTime.seconds)
            }
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }
}

@MainActor
struct FilmstripView: View {
    @ObservedObject var session: PlaybackSession
    @StateObject private var sampler = FilmstripSampler()
    @State private var hover: CGFloat?
    @State private var lastDragX: CGFloat?
    @GestureState private var tracking = false

    private struct Request: Hashable {
        let media: UUID
        let ready: Bool
        let count: Int
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let height = geometry.size.height
            let count = min(16, max(6, Int(width / 82)))
            let cellWidth = max(1, (width - CGFloat(count - 1)) / CGFloat(count))
            let request = Request(media: session.mediaID, ready: session.isReady, count: count)
            ZStack(alignment: .leading) {
                HStack(spacing: 1) {
                    ForEach(0..<count, id: \.self) { index in
                        ZStack {
                            Rectangle().fill(PlayerPalette.raised)
                            if let sample = sampler.samples[index] {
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
                    let offset = playhead(width: width)
                    Rectangle().fill(Color.accentColor).frame(width: 2)
                        .shadow(color: .black.opacity(0.5), radius: 1)
                        .offset(x: max(0, min(width - 2, offset - 1)))
                        .allowsHitTesting(false)
                    if let hover {
                        Rectangle().fill(.white.opacity(0.7)).frame(width: 1)
                            .offset(x: max(0, min(width - 1, hover)))
                            .allowsHitTesting(false)
                        Text(PlayerTime.code(PlayerTime.time(at: hover, width: width, duration: session.duration)))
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
                    let target: Double
                    if let previous = lastDragX {
                        let scale = NSEvent.modifierFlags.contains(.option) ? 0.2 : 1.0
                        target = session.position + Double(x - previous) / Double(width) * session.duration * scale
                    } else {
                        target = PlayerTime.time(at: x, width: width, duration: session.duration)
                    }
                    lastDragX = x
                    session.scrub(to: target, surface: .filmstripDrag)
                }
                .onEnded { _ in finishDrag() })
            .onChange(of: tracking) { active in
                if !active { Task { @MainActor in if !tracking { finishDrag() } } }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hover = session.isReady ? point.x : nil
                case .ended: hover = nil
                }
            }
            .playbackWheelSeek(isEnabled: session.isReady,
                               onMove: { session.scrubByWheel($0, surface: .filmstripWheel) },
                               onEnd: { session.finishScrub(.filmstripWheel) })
            .task(id: request) {
                await sampler.load(asset: session.isReady ? session.asset : nil, duration: session.duration, count: count)
            }
            .accessibilityRepresentation {
                Slider(value: Binding(get: { session.position }, set: { session.seek(to: $0) }),
                       in: 0...max(0.001, session.duration)) { Text(PlayerText.string("Video timeline")) }
                    .accessibilityValue(PlayerTime.code(session.position))
                    .accessibilityIdentifier("player-filmstrip")
                    .disabled(!session.isReady)
            }
            .help(PlayerText.string("Click, drag or scroll to seek. Hold Option for finer movement."))
        }
        .frame(height: 62)
        .onDisappear { finishDrag(); session.finishScrub(.filmstripWheel) }
    }

    private func finishDrag() {
        lastDragX = nil
        session.finishScrub(.filmstripDrag)
    }

    private func playhead(width: CGFloat) -> CGFloat {
        guard session.duration > 0 else { return 0 }
        return width * CGFloat(session.position / session.duration)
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
