import Foundation

/// An intended cursor path given as timestamped points (from a recorded template or the
/// feedback-controlled hand). Positions in between are interpolated linearly.
public struct DensePath: Sendable {
    /// Strictly increasing, starting at 0.
    public private(set) var times: [Double]
    public private(set) var points: [Vec2]

    public init(times: [Double], points: [Vec2]) {
        precondition(times.count == points.count, "times and points must have the same length")
        self.times = times
        self.points = points
    }

    public var duration: Double { times.last ?? 0 }
    public var start: Vec2 { points.first ?? .zero }
    public var end: Vec2 { points.last ?? .zero }
    public var isEmpty: Bool { points.isEmpty }

    public func position(at t: Double) -> Vec2 {
        guard let first = times.first, let last = times.last else { return .zero }
        if t <= first { return points[0] }
        if t >= last { return points[points.count - 1] }
        // Binary search for the segment that contains t.
        var lo = 0
        var hi = times.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if times[mid] <= t { lo = mid } else { hi = mid }
        }
        let span = times[hi] - times[lo]
        let f = span > 0 ? (t - times[lo]) / span : 0
        return points[lo] + (points[hi] - points[lo]) * f
    }

    /// Central-difference velocity (points/s).
    public func velocity(at t: Double) -> Vec2 {
        let h = 0.004
        let a = max(0, t - h)
        let b = min(duration, t + h)
        guard b > a else { return .zero }
        return (position(at: b) - position(at: a)) / (b - a)
    }

    /// Continues this path with `other`, which should start where this one ends.
    public mutating func append(_ other: DensePath) {
        guard !other.isEmpty else { return }
        guard !isEmpty else {
            self = other
            return
        }
        let offset = duration
        for i in 1..<other.times.count {
            times.append(offset + other.times[i])
            points.append(other.points[i])
        }
    }
}
