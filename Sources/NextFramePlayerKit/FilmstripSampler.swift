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
    /// Bytes of cached thumbnails. Assigned on every store and release, and
    /// `@Published` notifies on each assignment even when the value is equal,
    /// so this single signal tells SwiftUI when the images behind the cells
    /// changed (including a replacement of exactly the same size).
    @Published private(set) var cachedBytes = 0
    /// Bumped when a suspended strip becomes visible again. The filmstrip view
    /// folds this into its load request, so the task runs again after a restore
    /// without changing the axis or the cell count.
    @Published private(set) var reloadToken = 0
    /// The layout the strip last asked for. Every cell on screen comes from
    /// this axis and count, so idle reclamation keeps exactly its samples.
    private var presented: (mediaID: UUID, axis: TimeAxis, count: Int)?
    /// True between `suspend()` and `resume()`. While hidden, neither a late
    /// task nor a cancelled decoder may refill the cache.
    private var suspended = false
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
        invalidateRequests()
        mediaID = nextMedia
        presented = nil
        layout = nil
        cache = [:]
        order = []
        if cachedBytes != 0 { cachedBytes = 0 }
    }

    func sample(at target: Double, mediaID: UUID, axis: TimeAxis, count: Int) -> FilmstripSample? {
        guard self.mediaID == mediaID, count > 0 else { return nil }
        if let exact = cache[SampleKey(mediaID: mediaID, time: target)], axis.contains(exact.actualTime) { return exact }
        let halfCell = axis.span / Double(count) / 2
        var best: FilmstripSample?
        var distance = Double.infinity
        for candidate in cache.values where candidate.mediaID == mediaID && axis.contains(candidate.actualTime) {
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
        // A hidden window must not be refilled by a request that starts late,
        // and a torn-down task must not start decoding at all.
        guard !Task.isCancelled, !suspended else { return }
        reset(for: mediaID)
        guard !suspended else { return }
        presented = (mediaID, axis, count)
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
            guard !Task.isCancelled, requestID == request, mediaID == self.mediaID,
                  !suspended, requested.isNumeric, actual.isNumeric else { return }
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

    /// Retire the current generation so results that are still in flight can
    /// no longer be published, then stop its decoders.
    private func invalidateRequests() {
        requestID = UUID()
        cancelDecoders()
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
        // One update per decoded frame. `cachedBytes` is published on every
        // assignment, including an equal one, so a same-size replacement still
        // refreshes SwiftUI without a second revision property.
        cachedBytes = bytes
    }

    /// Keys of the samples that currently back the visible cells for `axis`
    /// and `count`. `sample(at:)` is what the view calls for each cell, so
    /// every key returned here is on screen and must survive reclamation.
    private func displayedKeys(mediaID: UUID, axis: TimeAxis, count: Int) -> Set<SampleKey> {
        var keys: Set<SampleKey> = []
        guard self.mediaID == mediaID, count > 0 else { return keys }
        for sample in axis.sampleTimes(count: count).compactMap({ sample(at: $0, mediaID: mediaID, axis: axis, count: count) }) {
            keys.insert(SampleKey(mediaID: mediaID, time: sample.requestedTime))
        }
        return keys
    }

    /// Drop cached frames outside `window`. `nil` empties the cache. The range
    /// is honoured exactly as passed: a narrow window really removes the cells
    /// outside it. Callers that want to keep the strip intact use
    /// `releaseIdleSamples()`, which derives the keep set from what is shown.
    @discardableResult
    func releaseSamples(outside window: ClosedRange<Double>?) -> Int {
        release { _, sample in
            guard let window else { return false }
            return window.contains(sample.actualTime)
        }
    }

    /// Reclaim every cached frame that is not backing a visible cell of the
    /// last requested layout. Visible thumbnails stay byte for byte, while
    /// frames from a wider range, a panned window or an older layout go.
    @discardableResult
    func releaseIdleSamples() -> Int {
        guard !cache.isEmpty else { return 0 }
        guard let presented, presented.mediaID == mediaID else { return releaseSamples(outside: nil) }
        let keys = displayedKeys(mediaID: presented.mediaID, axis: presented.axis, count: presented.count)
        return release { key, _ in keys.contains(key) }
    }

    /// The window is hidden or torn down: stop every generation in flight and
    /// empty the cache, because nothing on screen needs it. `resume()` makes
    /// the strip load its layout again.
    @discardableResult
    func suspend() -> Int {
        suspended = true
        invalidateRequests()
        return releaseSamples(outside: nil)
    }

    /// The window is visible again. Bumping the token restarts the strip's
    /// load request for the same axis and cell count.
    func resume() {
        guard suspended else { return }
        suspended = false
        reloadToken &+= 1
    }

    private func release(keeping keep: (SampleKey, FilmstripSample) -> Bool) -> Int {
        guard !cache.isEmpty else { return 0 }
        let before = cachedBytes
        var kept: [SampleKey: FilmstripSample] = [:]
        kept.reserveCapacity(cache.count)
        var bytes = before
        for (key, sample) in cache {
            if keep(key, sample) {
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
