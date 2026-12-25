@preconcurrency import AVFoundation
import SwiftUI

struct FilmstripSample {
    let mediaID: UUID
    let image: CGImage
    let requestedTime: Double
    let actualTime: Double
    let tolerance: Double
    let coverage: Double
}

struct SampleKey: Hashable {
    let mediaID: UUID
    let tick: Int64

    init(mediaID: UUID, time: Double) {
        self.mediaID = mediaID
        tick = CMTime(seconds: time, preferredTimescale: 60_000).value
    }
}

/// Each worker owns one AVFoundation decoder. Generation and configuration
/// stay on the main actor; cancellation may arrive concurrently via the task's
/// cancellation handler, which AVAssetImageGenerator supports for pending work.
private final class FilmstripDecoder: @unchecked Sendable {
    private let generator: AVAssetImageGenerator

    @MainActor
    init(asset: AVURLAsset, tolerance: Double) {
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 224, height: 144)
        generator.requestedTimeToleranceBefore = CMTime(seconds: tolerance, preferredTimescale: 60_000)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
    }

    @MainActor
    func image(at time: CMTime) async throws -> (image: CGImage, actualTime: CMTime) {
        try await generator.image(at: time)
    }

    func cancel() { generator.cancelAllCGImageGeneration() }
}

/// Cache thumbnails by source and time, so reflow and local zoom can reuse decoded frames.
@MainActor
final class FilmstripSampler: ObservableObject {
    @Published private(set) var cache: [SampleKey: FilmstripSample] = [:]
    private var order: [SampleKey] = []
    private var bytes = 0
    private let budget: Int
    private let maximumConcurrentDecoders: Int
    private var mediaID: UUID?
    private var requestID = UUID()
    private var generators: [FilmstripDecoder] = []

    init(budget: Int = 24 * 1024 * 1024, maximumConcurrentDecoders: Int = 2) {
        self.budget = budget
        self.maximumConcurrentDecoders = min(2, max(1, maximumConcurrentDecoders))
    }

    static func times(duration: Double, count: Int) -> [Double] {
        TimeAxis(duration: duration).sampleTimes(count: count)
    }

    func reset(for nextMedia: UUID) {
        guard mediaID != nextMedia else { return }
        requestID = UUID()
        cancelDecoders()
        mediaID = nextMedia
        cache = [:]
        order = []
        bytes = 0
    }

    func sample(at target: Double, mediaID: UUID, axis: TimeAxis, count: Int) -> FilmstripSample? {
        guard self.mediaID == mediaID, count > 0 else { return nil }
        if let exact = cache[SampleKey(mediaID: mediaID, time: target)], axis.contains(exact.actualTime) { return exact }
        let halfCell = axis.span / Double(count) / 2
        return cache.values.filter {
            $0.mediaID == mediaID && axis.contains($0.actualTime) &&
            abs($0.actualTime - target) <= max(halfCell, $0.coverage) + $0.tolerance
        }.min { abs($0.actualTime - target) < abs($1.actualTime - target) }
    }

    func displayedSamples(mediaID: UUID, axis: TimeAxis, count: Int) -> [FilmstripSample?] {
        axis.sampleTimes(count: count).map { sample(at: $0, mediaID: mediaID, axis: axis, count: count) }
    }

    static func clickTime(at x: CGFloat, width: CGFloat, axis: TimeAxis, displayed: [FilmstripSample?]) -> Double {
        let index = axis.slot(at: x, width: width, count: displayed.count, spacing: 1)
        guard displayed.indices.contains(index) else { return axis.time(at: x, width: width) }
        return displayed[index]?.actualTime ?? axis.time(at: x, width: width)
    }

    func load(asset: AVURLAsset?, mediaID: UUID, axis: TimeAxis, count: Int, priority: Double) async {
        guard !Task.isCancelled else { return }
        reset(for: mediaID)
        let request = UUID()
        requestID = request
        cancelDecoders()
        let times = axis.sampleTimes(count: count)
        guard let asset, !times.isEmpty else { return }
        let tolerance = min(0.15, axis.span / Double(count * 4))
        let halfCell = axis.span / Double(count) / 2
        // Keep displayed fallback entries recent while fetching the new layout.
        for time in times {
            if let sample = sample(at: time, mediaID: mediaID, axis: axis, count: count) {
                touch(SampleKey(mediaID: mediaID, time: sample.requestedTime))
            }
        }
        let missing = times.sorted(by: { abs($0 - priority) < abs($1 - priority) }).filter { time in
            let key = SampleKey(mediaID: mediaID, time: time)
            if let existing = cache[key], existing.tolerance <= tolerance + 0.0001 {
                touch(key)
                return false
            }
            return true
        }
        // A warm layout needs no decoder. Cold requests use at most two independent
        // generators, one outstanding frame per generator.
        let workerCount = min(maximumConcurrentDecoders, missing.count)
        guard workerCount > 0 else { return }
        let workers = (0..<workerCount).map { _ in FilmstripDecoder(asset: asset, tolerance: tolerance) }
        generators = workers
        defer { if requestID == request { generators = [] } }
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                for (index, decoder) in workers.enumerated() {
                    // Independent lanes each have one outstanding decode.
                    group.addTask {
                        await self.decode(decoder, index: index, workerCount: workerCount, times: missing,
                                          mediaID: mediaID, request: request, tolerance: tolerance, coverage: halfCell)
                    }
                }
            }
        } onCancel: {
            for decoder in workers { decoder.cancel() }
        }
    }

    private func decode(_ decoder: FilmstripDecoder, index: Int, workerCount: Int, times: [Double],
                        mediaID: UUID, request: UUID, tolerance: Double, coverage: Double) async {
        // Publish each result incrementally, without waiting for the other lane.
        for slot in stride(from: index, to: times.count, by: workerCount) {
            guard !Task.isCancelled, requestID == request else { return }
            let time = times[slot]
            let key = SampleKey(mediaID: mediaID, time: time)
            guard let result = try? await decoder.image(at: CMTime(seconds: time, preferredTimescale: 60_000)),
                  !Task.isCancelled, requestID == request, result.actualTime.seconds.isFinite else { continue }
            store(FilmstripSample(mediaID: mediaID, image: result.image, requestedTime: time,
                                  actualTime: result.actualTime.seconds, tolerance: tolerance, coverage: coverage), for: key)
        }
    }

    private func cancelDecoders() {
        for decoder in generators { decoder.cancel() }
        generators = []
    }

    private func touch(_ key: SampleKey) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func store(_ sample: FilmstripSample, for key: SampleKey) {
        if let old = cache[key] { bytes -= old.image.bytesPerRow * old.image.height }
        cache[key] = sample
        bytes += sample.image.bytesPerRow * sample.image.height
        touch(key)
        while bytes > budget, let oldest = order.first {
            order.removeFirst()
            if let removed = cache.removeValue(forKey: oldest) {
                bytes -= removed.image.bytesPerRow * removed.image.height
            }
        }
    }
}

/// A separate decoder previews the cursor without touching the playback session.
@MainActor
final class HoverFrameSampler: ObservableObject {
    @Published private(set) var sample: FilmstripSample?
    private var mediaID: UUID?
    private var pending: Double?
    private var task: Task<Void, Never>?
    private var generator: AVAssetImageGenerator?
    private var requestID = UUID()
    private var lowResolution = false
    private var interval: Duration = .milliseconds(80)

    func request(asset: AVURLAsset?, mediaID: UUID, time: Double, dragging: Bool = false) {
        guard let asset, time.isFinite else { clear(); return }
        if self.mediaID != mediaID { clear(); self.mediaID = mediaID }
        interval = .milliseconds(dragging ? 120 : 80)
        if task == nil, let sample, abs(sample.requestedTime - time) < 0.005 { return }
        pending = time
        guard task == nil else { return }
        let generator = AVAssetImageGenerator(asset: asset)
        self.generator = generator
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let request = requestID
        task = Task { [weak self] in
            while !Task.isCancelled, let self, self.requestID == request {
                try? await Task.sleep(for: self.interval)
                guard !Task.isCancelled, self.requestID == request, let time = self.pending else { return }
                self.pending = nil
                generator.maximumSize = self.lowResolution ? CGSize(width: 240, height: 135) : CGSize(width: 480, height: 270)
                let start = ContinuousClock.now
                let result = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 60_000))
                guard !Task.isCancelled, self.requestID == request else { return }
                if let result, result.actualTime.seconds.isFinite {
                    self.sample = FilmstripSample(mediaID: mediaID, image: result.image, requestedTime: time,
                                                  actualTime: result.actualTime.seconds, tolerance: 0, coverage: 0)
                    if start.duration(to: .now) > .milliseconds(200) { self.lowResolution = true }
                }
                if self.pending == nil {
                    self.task = nil
                    self.generator = nil
                    return
                }
            }
        }
    }

    func clear() {
        requestID = UUID()
        task?.cancel()
        task = nil
        generator?.cancelAllCGImageGeneration()
        generator = nil
        pending = nil
        sample = nil
        mediaID = nil
        lowResolution = false
    }
}
