@preconcurrency import AVFoundation
import Combine

struct FilmstripSample {
    let mediaID: UUID
    let image: CGImage
    let requestedTime: Double
    let actualTime: Double
    let tolerance: Double
    let coverage: Double
    var needsRefinement = false
}

/// Score visual readability on a tiny luminance image. Contrast and adjacent
/// pixel detail favor clear subjects, while clipped shadows/highlights and
/// very dark or very bright frames lower the score.
enum FilmstripFrameQuality {
    static let refinementThreshold = 0.58

    static func score(_ image: CGImage) -> Double {
        let side = 48
        var pixels = [UInt8](repeating: 0, count: side * side)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard rendered else { return 1 }
        var sum = 0.0
        var squared = 0.0
        var edges = 0.0
        var clipped = 0
        for index in pixels.indices {
            let value = Double(pixels[index]) / 255
            sum += value
            squared += value * value
            if value < 0.04 || value > 0.96 { clipped += 1 }
            if index % side > 0 { edges += abs(value - Double(pixels[index - 1]) / 255) }
            if index >= side { edges += abs(value - Double(pixels[index - side]) / 255) }
        }
        let mean = sum / Double(pixels.count)
        let contrast = min(1, sqrt(max(0, squared / Double(pixels.count) - mean * mean)) / 0.20)
        let detail = min(1, edges / Double(2 * side * (side - 1)) / 0.085)
        let exposure = min(1, mean / 0.16, (1 - mean) / 0.16) * (1 - Double(clipped) / Double(pixels.count))
        return 0.45 * detail + 0.30 * contrast + 0.25 * exposure
    }
}

struct SampleKey: Hashable {
    private static let timescale: CMTimeScale = 60_000
    let mediaID: UUID
    let tick: Int64

    init(mediaID: UUID, time: Double) {
        self.mediaID = mediaID
        // CMTime(seconds:) can truncate an already quantized Double by one
        // additional tick when it is reconstructed from `.seconds`.
        let rounded = (time * Double(Self.timescale)).rounded()
        tick = rounded.isFinite && rounded >= Double(Int64.min) && rounded < Double(Int64.max) ? Int64(rounded) : 0
    }

    var cmTime: CMTime { CMTime(value: tick, timescale: Self.timescale) }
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
    private var lastDisplayed: (axis: TimeAxis, count: Int)?
    /// During a resize, retain a stable cached representative for each new
    /// slot until its own decoded thumbnail arrives. Keys avoid retaining
    /// images outside the cache's byte budget.
    private var resizeFallback: (axis: TimeAxis, count: Int, keys: [SampleKey?])?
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
        lastDisplayed = nil
        resizeFallback = nil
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
        let times = axis.sampleTimes(count: count)
        if let previous = lastDisplayed, previous.count != count,
           previous.axis.start < axis.end, axis.start < previous.axis.end {
            let candidates = resizeCandidates(axis: axis)
            resizeFallback = (axis, count, times.map { target in
                nearest(to: target, candidates: candidates).map { SampleKey(mediaID: mediaID, time: $0.requestedTime) }
            })
        } else if lastDisplayed?.axis != axis {
            resizeFallback = nil
        }
        lastDisplayed = (axis, count)
        let samples: [FilmstripSample?]
        if let fallback = resizeFallback, fallback.axis == axis, fallback.count == count {
            let candidates = resizeCandidates(axis: axis)
            samples = times.enumerated().map { index, time in
                if let exact = cache[SampleKey(mediaID: mediaID, time: time)], axis.contains(exact.actualTime) { return exact }
                if let key = fallback.keys[index], let previous = cache[key], axis.contains(previous.actualTime) { return previous }
                return nearest(to: time, candidates: candidates)
            }
        } else {
            samples = times.map { sample(at: $0, mediaID: mediaID, axis: axis, count: count) }
        }
        layout = (axis, count, samples)
        return samples
    }

    private func resizeCandidates(axis: TimeAxis) -> [FilmstripSample] {
        cache.values.filter { axis.contains($0.actualTime) }.sorted { $0.requestedTime < $1.requestedTime }
    }

    private func nearest(to target: Double, candidates: [FilmstripSample]) -> FilmstripSample? {
        candidates.min { abs($0.actualTime - target) < abs($1.actualTime - target) }
    }

    func isReflowing(mediaID: UUID, axis: TimeAxis, count: Int) -> Bool {
        guard let presented, presented.mediaID == mediaID, presented.axis == axis else { return false }
        return presented.count != count && !cache.isEmpty
    }

    func load(asset: AVURLAsset?, mediaID: UUID, axis: TimeAxis, count: Int, priority: Double, compatibility: IntegratedCompatibilityPlayback? = nil) async {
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
        guard !times.isEmpty, asset != nil || compatibility != nil else { return }
        let tolerance = min(0.15, axis.span / Double(count * 4))
        let halfCell = axis.span / Double(count) / 2
        // Keep displayed fallback entries recent while fetching the new layout.
        for case let sample? in displayedSamples(mediaID: mediaID, axis: axis, count: count) {
            touch(SampleKey(mediaID: mediaID, time: sample.requestedTime))
        }
        let missing = times.sorted(by: { abs($0 - priority) < abs($1 - priority) }).filter { time in
            let key = SampleKey(mediaID: mediaID, time: time)
            guard let existing = cache[key] else { return true }
            return existing.needsRefinement || existing.tolerance > tolerance + 0.0001
                || !axis.contains(existing.actualTime) || abs(existing.actualTime - time) > halfCell + tolerance
        }
        if let compatibility {
            guard !missing.isEmpty, let decoder = try? await compatibility.thumbnailDecoder() else { return }
            defer { decoder.close() }
            for time in missing {
                guard !Task.isCancelled, requestID == request, !suspended else { return }
                guard let frame = try? await compatibility.thumbnail(at: time, decoder: decoder),
                      let image = IntegratedCompatibilityPlayback.image(frame) else { continue }
                guard !Task.isCancelled, requestID == request, !suspended else { return }
                let sample = FilmstripSample(mediaID: mediaID, image: image, requestedTime: time,
                                             actualTime: frame.confirmedSourceTime - compatibility.origin,
                                             tolerance: tolerance, coverage: halfCell)
                store(sample, for: SampleKey(mediaID: mediaID, time: time))
            }
            return
        }
        guard let asset else { return }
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
            SampleKey(mediaID: mediaID, time: times[$0]).cmTime
        }
        guard let first = lane.first else { return }
        let offset = coverage * 0.6
        var choices: [SampleKey: (sample: FilmstripSample, score: Double)] = [:]
        func publish(_ requested: CMTime, _ image: CGImage, _ actual: CMTime) {
            guard !Task.isCancelled, requestID == request, mediaID == self.mediaID,
                  !suspended, requested.isNumeric, actual.isNumeric else { return }
            let key = SampleKey(mediaID: mediaID, time: requested.seconds)
            let quality = FilmstripFrameQuality.score(image)
            var sample = FilmstripSample(mediaID: mediaID, image: image, requestedTime: requested.seconds,
                                         actualTime: actual.seconds, tolerance: tolerance, coverage: coverage)
            if offset >= 0.04, quality < FilmstripFrameQuality.refinementThreshold {
                sample.needsRefinement = true
                // Require a meaningful improvement to displace the center.
                choices[key] = (sample, quality + 0.04)
            }
            store(sample, for: key)
        }
        if let result = try? await decoder.generator.image(at: first) {
            publish(first, result.image, result.actualTime)
        }
        guard !Task.isCancelled, requestID == request else { return }
        // Give AVFoundation the remaining requests together. A decoder may
        // return them out of order, so key by requested PTS, never by slot.
        if lane.count > 1 {
            for await result in decoder.generator.images(for: Array(lane.dropFirst())) {
                guard !Task.isCancelled, requestID == request else { return }
                if case let .success(requested, image, actual) = result { publish(requested, image, actual) }
            }
        }

        // The system occasionally omits an individual result from a batch.
        // Retry a small number of missing slots while the previous thumbnails
        // remain visible in their place.
        let omitted = lane.filter { cache[SampleKey(mediaID: mediaID, time: $0.seconds)] == nil }
        for time in omitted.prefix(4) {
            guard !Task.isCancelled, requestID == request else { return }
            if let result = try? await decoder.generator.image(at: time) {
                publish(time, result.image, result.actualTime)
            }
        }

        // Show every center first. Then spend at most two extra requests on
        // each weak frame, strictly inside its own time cell. Keep only the
        // winning image in the thumbnail cache.
        guard !Task.isCancelled, requestID == request, !choices.isEmpty else { return }
        var owners: [SampleKey: SampleKey] = [:]
        var alternatives: [CMTime] = []
        for time in lane {
            let key = SampleKey(mediaID: mediaID, time: time.seconds)
            guard choices[key] != nil else { continue }
            for seconds in [time.seconds - offset, time.seconds + offset] {
                let alternative = SampleKey(mediaID: mediaID, time: seconds)
                owners[alternative] = key
                alternatives.append(alternative.cmTime)
            }
        }
        for await result in decoder.generator.images(for: alternatives) {
            guard !Task.isCancelled, requestID == request else { return }
            guard case let .success(requested, image, actual) = result, requested.isNumeric, actual.isNumeric,
                  let key = owners[SampleKey(mediaID: mediaID, time: requested.seconds)],
                  let choice = choices[key] else { continue }
            let center = choice.sample.requestedTime
            let distance = abs(actual.seconds - center)
            guard distance <= coverage else { continue }
            let score = FilmstripFrameQuality.score(image) - 0.02 * distance / coverage
            let previousDistance = abs(choice.sample.actualTime - center)
            guard score > choice.score || (score == choice.score && (distance < previousDistance
                || (distance == previousDistance && actual.seconds < choice.sample.actualTime))) else { continue }
            choices[key] = (FilmstripSample(mediaID: mediaID, image: image, requestedTime: center,
                                            actualTime: actual.seconds, tolerance: tolerance, coverage: coverage), score)
        }
        guard !Task.isCancelled, requestID == request, mediaID == self.mediaID, !suspended else { return }
        for time in lane {
            let key = SampleKey(mediaID: mediaID, time: time.seconds)
            guard var sample = choices[key]?.sample, cache[key] != nil else { continue }
            sample.needsRefinement = false
            store(sample, for: key)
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
        Set(displayedSamples(mediaID: mediaID, axis: axis, count: count).compactMap { sample in
            sample.map { SampleKey(mediaID: mediaID, time: $0.requestedTime) }
        })
    }

    /// Drop cached frames outside `window`. `nil` empties the cache. The range
    /// is honoured exactly as passed: a narrow window really removes the cells
    /// outside it. Callers that want to keep the strip intact use
    /// `releaseIdleSamples()`, which derives the keep set from what is shown.
    @discardableResult
    func releaseSamples(outside window: ClosedRange<Double>?) -> Int {
        resizeFallback = nil
        lastDisplayed = nil
        layout = nil
        return release { _, sample in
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
    private var compatibilityPlayback: IntegratedCompatibilityPlayback?
    private var compatibilityDecoder: OptionalMPVSession?
    private var requestID = UUID()
    private var lowResolution = false
    private var interval: Duration = .milliseconds(80)

    func request(asset: AVURLAsset?, mediaID: UUID, time: Double, dragging: Bool = false,
                 compatibility: IntegratedCompatibilityPlayback? = nil) {
        guard time.isFinite, asset != nil || compatibility != nil else { clear(); return }
        if self.mediaID != mediaID || compatibilityPlayback !== compatibility {
            clear()
            self.mediaID = mediaID
            compatibilityPlayback = compatibility
        }
        interval = .milliseconds(dragging ? 120 : 80)
        if task == nil, let sample, abs(sample.requestedTime - time) < 0.005 { return }
        pending = time
        guard task == nil else { return }
        if compatibility == nil, generator == nil, let asset {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            self.generator = generator
        }
        let request = requestID
        task = Task { [weak self] in
            var next = ContinuousClock.now + (self?.interval ?? .zero)
            while !Task.isCancelled, let self, self.requestID == request {
                try? await Task.sleep(until: next, clock: .continuous)
                guard !Task.isCancelled, self.requestID == request, let time = self.pending else { return }
                self.pending = nil
                let start = ContinuousClock.now
                next = start + self.interval
                if let playback = self.compatibilityPlayback {
                    if self.compatibilityDecoder == nil {
                        let decoder = try? await playback.thumbnailDecoder()
                        guard !Task.isCancelled, self.requestID == request else { decoder?.close(); return }
                        self.compatibilityDecoder = decoder
                    }
                    if let decoder = self.compatibilityDecoder {
                        let frame = try? await playback.thumbnail(at: time, decoder: decoder)
                        guard !Task.isCancelled, self.requestID == request else { return }
                        if let frame, let image = IntegratedCompatibilityPlayback.image(frame) {
                            self.sample = FilmstripSample(mediaID: mediaID, image: image, requestedTime: time,
                                                          actualTime: frame.confirmedSourceTime - playback.origin,
                                                          tolerance: 0, coverage: 0)
                        } else { self.sample = nil }
                    } else { self.sample = nil }
                } else if let generator = self.generator {
                    generator.maximumSize = self.lowResolution ? CGSize(width: 240, height: 135) : CGSize(width: 480, height: 270)
                    let result = try? await generator.image(at: SampleKey(mediaID: mediaID, time: time).cmTime)
                    guard !Task.isCancelled, self.requestID == request else { return }
                    if let result, result.actualTime.seconds.isFinite {
                        self.sample = FilmstripSample(mediaID: mediaID, image: result.image, requestedTime: time,
                                                      actualTime: result.actualTime.seconds, tolerance: 0, coverage: 0)
                        if start.duration(to: .now) > .milliseconds(200) { self.lowResolution = true }
                    } else { self.sample = nil }
                }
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
        compatibilityDecoder?.close()
        compatibilityDecoder = nil
        compatibilityPlayback = nil
        pending = nil
        if sample != nil { sample = nil }
        mediaID = nil
        lowResolution = false
    }
}
