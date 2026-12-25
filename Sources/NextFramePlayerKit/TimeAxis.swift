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
