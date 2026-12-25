import CoreGraphics
import Foundation

public enum FilmstripRange: String, CaseIterable {
    case whole, tenSeconds, thirtySeconds

    public var titleKey: String {
        switch self {
        case .whole: return "Full Video"
        case .tenSeconds: return "10 Seconds"
        case .thirtySeconds: return "30 Seconds"
        }
    }

    var shortTitleKey: String {
        switch self {
        case .whole: return "Full Video"
        case .tenSeconds: return "10s"
        case .thirtySeconds: return "30s"
        }
    }

    var duration: Double? {
        switch self {
        case .whole: return nil
        case .tenSeconds: return 10
        case .thirtySeconds: return 30
        }
    }
}

/// The same visible media interval is used by the filmstrip, marker lane and progress track.
struct TimeAxis: Hashable {
    let start: Double
    let end: Double

    init(duration: Double, window: Double? = nil, center: Double = 0) {
        let duration = duration.isFinite ? max(0, duration) : 0
        let length = window.flatMap { $0.isFinite && $0 > 0 ? min(duration, $0) : nil } ?? duration
        let center = center.isFinite ? center : 0
        start = min(max(0, center - length / 2), duration - length)
        end = start + length
    }

    var span: Double { end - start }

    func contains(_ time: Double) -> Bool { time.isFinite && time >= start && time <= end }

    func fraction(for time: Double) -> Double {
        guard span > 0, time.isFinite else { return 0 }
        return min(1, max(0, (time - start) / span))
    }

    func time(at x: CGFloat, width: CGFloat) -> Double {
        guard x.isFinite, width.isFinite, width > 0 else { return start }
        return start + span * Double(min(1, max(0, x / width)))
    }

    /// Advance an overlapping window rather than jumping the playhead back to its center.
    /// Gesture movement remains relative to the current time across each window change.
    func followAnchor(for time: Double, duration: Double, dragging: Bool) -> Double? {
        guard time.isFinite, duration.isFinite, span > 0, duration > span else { return nil }
        let stride = span * (dragging ? 0.25 : 0.5)
        let center = start + span / 2
        if start > 0, time <= start {
            let steps = floor((start - max(0, time)) / stride) + 1
            return max(span / 2, center - steps * stride)
        }
        if end < duration, time >= end {
            let steps = floor((min(duration, time) - end) / stride) + 1
            return min(duration - span / 2, center + steps * stride)
        }
        return nil
    }

    /// Apply a pointer delta to the playhead in the current time scale. It may
    /// advance beyond the visible window; the caller bounds it to the whole media.
    func dragTime(from time: Double, delta: CGFloat, width: CGFloat, fine: Bool) -> Double {
        guard time.isFinite, delta.isFinite, width.isFinite, width > 0 else { return time }
        return time + Double(delta / width) * span * (fine ? 0.2 : 1)
    }

    func sampleTimes(count: Int) -> [Double] {
        guard span > 0, count > 0 else { return [] }
        return (0..<count).map { start + (Double($0) + 0.5) * span / Double(count) }
    }

    func slot(at x: CGFloat, width: CGFloat, count: Int, spacing: CGFloat = 0) -> Int {
        guard count > 0, width > 0, width.isFinite, x.isFinite else { return 0 }
        let step = (width + max(0, spacing)) / CGFloat(count)
        return min(count - 1, Int(max(0, min(width, x)) / step))
    }
}
