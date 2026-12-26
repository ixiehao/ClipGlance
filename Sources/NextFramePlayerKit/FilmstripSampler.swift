@preconcurrency import AVFoundation
import Combine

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
    let generator: AVAssetImageGenerator

    @MainActor
    init(asset: AVURLAsset, tolerance: Double) {
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 224, height: 144)
        generator.requestedTimeToleranceBefore = CMTime(seconds: tolerance, preferredTimescale: 60_000)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
    }

    func cancel() { generator.cancelAllCGImageGeneration() }
}

/// Cache thumbnails by source and time, so reflow and local zoom can reuse decoded frames.
@MainActor
final class FilmstripSampler: ObservableObject {
    private(set) var cache: [SampleKey: FilmstripSample] = [:]
    // Playback ticks and cursor movement do not change the displayed images.
    // Reuse one layout until its source, range, cell count or cache changes.
    private var layout: (axis: TimeAxis, count: Int, samples: [FilmstripSample?])?
    private var order: [SampleKey] = []
    @Published private(set) var cachedBytes = 0
    /// Monotonic change counter. `cachedBytes` alone cannot signal a change when
    /// a sample is replaced by one of the same size, so observers also watch this
    /// value to know that the images on screen moved.
    @Published private(set) var cacheRevision = 0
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
        layout = nil
        cache = [:]
        order = []
        if cachedBytes != 0 { cachedBytes = 0 }
        cacheRevision &+= 1
    }

    func sample(at target: Double, mediaID: UUID, axis: TimeAxis, count: Int) -> FilmstripSample? {
        guard self.mediaID == mediaID, count > 0 else { return nil }
        if let exact = cache[SampleKey(mediaID: mediaID, time: target)], axis.contains(exact.actualTime) { return exact }
        let halfCell = axis.span / Double(count) / 2
        var best: FilmstripSample?
        var distance = Double.infinity
        for candidate in cache.values where axis.contains(candidate.actualTime) {
            let delta = abs(candidate.actualTime - target)
            guard delta < distance, delta <= max(halfCell, candidate.coverage) + candidate.tolerance else { continue }
            best = candidate
            distance = delta
        }
        return best
    }

    func displayedSamples(mediaID: UUID, axis: TimeAxis, count: Int) -> [FilmstripSample?] {
        guard self.mediaID == mediaID else { return [] }
        if let layout, layout.axis == axis, layout.count == count { return layout.samples }
        let samples = axis.sampleTimes(count: count).map { sample(at: $0, mediaID: mediaID, axis: axis, count: count) }
        layout = (axis, count, samples)
        return samples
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
        for case let sample? in displayedSamples(mediaID: mediaID, axis: axis, count: count) {
            touch(SampleKey(mediaID: mediaID, time: sample.requestedTime))
        }
        let missing = times.sorted(by: { abs($0 - priority) < abs($1 - priority) }).filter { time in
            let key = SampleKey(mediaID: mediaID, time: time)
            guard let existing = cache[key] else { return true }
            return existing.tolerance > tolerance + 0.0001 || !axis.contains(existing.actualTime)
        }
        // A warm layout needs no decoder. Each cold lane starts with its
        // closest frame, so a batch cannot delay both neighbors of the playhead.
        let workerCount = min(maximumConcurrentDecoders, missing.count)
        guard workerCount > 0 else { return }
        let workers = (0..<workerCount).map { _ in FilmstripDecoder(asset: asset, tolerance: tolerance) }
        generators = workers
        defer { if requestID == request { generators = [] } }
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                for (index, decoder) in workers.enumerated() {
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
        guard !Task.isCancelled, requestID == request else { return }
        let lane = stride(from: index, to: times.count, by: workerCount).map {
            CMTime(seconds: times[$0], preferredTimescale: 60_000)
        }
        guard let first = lane.first else { return }
        func publish(_ requested: CMTime, _ image: CGImage, _ actual: CMTime) {
            guard !Task.isCancelled, requestID == request, requested.isNumeric, actual.isNumeric else { return }
            let key = SampleKey(mediaID: mediaID, time: requested.seconds)
            store(FilmstripSample(mediaID: mediaID, image: image, requestedTime: requested.seconds,
                                  actualTime: actual.seconds, tolerance: tolerance, coverage: coverage), for: key)
        }
        if let result = try? await decoder.generator.image(at: first) {
            publish(first, result.image, result.actualTime)
        }
        guard !Task.isCancelled, requestID == request, lane.count > 1 else { return }
        // Give AVFoundation the remaining requests together. A decoder may
        // return them out of order, so key by requested PTS, never by slot.
        for await result in decoder.generator.images(for: Array(lane.dropFirst())) {
            guard !Task.isCancelled, requestID == request else { return }
            if case let .success(requested, image, actual) = result { publish(requested, image, actual) }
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
        layout = nil
        var bytes = cachedBytes
        if let old = cache[key] {
            bytes -= old.image.bytesPerRow * old.image.height
            touch(key)
        } else {
            order.append(key)
        }
        cache[key] = sample
        bytes += sample.image.bytesPerRow * sample.image.height
        while bytes > budget, let oldest = order.first {
            order.removeFirst()
            if let removed = cache.removeValue(forKey: oldest) {
                bytes -= removed.image.bytesPerRow * removed.image.height
            }
        }
        // One update per decoded frame. The revision bump keeps SwiftUI
        // refreshing even when the replacement has exactly the same size.
        cachedBytes = bytes
        cacheRevision &+= 1
    }

    /// Drop everything the filmstrip is not showing, which is what an idle
    /// player is holding on to for no reason. Pass `nil` to empty the cache.
    /// Returns the bytes released so callers can log or assert the effect.
    @discardableResult
    func releaseSamples(outside window: ClosedRange<Double>?) -> Int {
        guard !cache.isEmpty else { return 0 }
        let before = cachedBytes
        var kept: [SampleKey: FilmstripSample] = [:]
        kept.reserveCapacity(cache.count)
        var bytes = before
        for (key, sample) in cache {
            if let window, window.contains(sample.actualTime) {
                kept[key] = sample
            } else {
                bytes -= sample.image.bytesPerRow * sample.image.height
            }
        }
        guard kept.count != cache.count else { return 0 }
        cache = kept
        order = order.filter { kept[$0] != nil }
        layout = nil
        cachedBytes = bytes
        cacheRevision &+= 1
        return before - bytes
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
        let generator = self.generator ?? AVAssetImageGenerator(asset: asset)
        if self.generator == nil {
            self.generator = generator
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
        }
        let request = requestID
        task = Task { [weak self] in
            var next = ContinuousClock.now + (self?.interval ?? .zero)
            while !Task.isCancelled, let self, self.requestID == request {
                try? await Task.sleep(until: next, clock: .continuous)
                guard !Task.isCancelled, self.requestID == request, let time = self.pending else { return }
                self.pending = nil
                generator.maximumSize = self.lowResolution ? CGSize(width: 240, height: 135) : CGSize(width: 480, height: 270)
                let start = ContinuousClock.now
                next = start + self.interval
                let result = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 60_000))
                guard !Task.isCancelled, self.requestID == request else { return }
                if let result, result.actualTime.seconds.isFinite {
                    self.sample = FilmstripSample(mediaID: mediaID, image: result.image, requestedTime: time,
                                                  actualTime: result.actualTime.seconds, tolerance: 0, coverage: 0)
                    if start.duration(to: .now) > .milliseconds(200) { self.lowResolution = true }
                } else if self.sample != nil { self.sample = nil }
                if self.pending == nil {
                    self.task = nil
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
        if sample != nil { sample = nil }
        mediaID = nil
        lowResolution = false
    }
}
