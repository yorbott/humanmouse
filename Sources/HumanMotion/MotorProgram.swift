import Foundation

/// A person's stable "motor program" for a session: the part of a movement's shape that
/// repeats whenever they aim in the same direction, as opposed to the fresh noise that
/// differs on every repetition.
///
/// The parametric planner otherwise draws every shape parameter (curvature, endpoint error,
/// correction pattern) independently for each movement, so two movements toward the same
/// relative target scatter far more than a real hand does. A real motor system reuses a
/// consistent plan for a given direction and only jitters a little around it.
///
/// `consistency` is the fraction of each shape parameter's *variance* that is carried by
/// the stable, per-direction component; the remaining `1 - consistency` stays independent
/// per movement. At 0 the program is inert and the planner behaves exactly as before, which
/// keeps `.neutral` and every existing seed bit-for-bit unchanged.
public struct MotorProgram: Sendable {
    private let seed: UInt64
    public let consistency: Double

    public init(seed: UInt64, consistency: Double) {
        self.seed = seed
        self.consistency = min(max(consistency, 0), 1)
    }

    /// Inert program: no stable component, full per-movement noise (original behaviour).
    public static let neutral = MotorProgram(seed: 0, consistency: 0)

    /// A fixed unit-normal value for one (channel, direction bucket, stroke index), identical
    /// across every movement in a session — this is what makes the shape repeat. It draws from
    /// its own generator seeded by a hash of the inputs, so it never touches the planner's RNG
    /// stream: turning consistency on changes the *values* a movement uses, not how many random
    /// draws it makes, so nothing downstream desynchronises.
    private func unitNormal(channel: UInt64, angle: Double, index: Int) -> Double {
        // ~15° direction buckets: two movements with the same displacement land in the same one.
        let bucket = Int64((angle / (.pi / 12)).rounded())
        var mix = seed &* 0x9E37_79B9_7F4A_7C15 &+ channel
        mix = (mix &* 0x9E37_79B9_7F4A_7C15) &+ UInt64(bitPattern: bucket)
        mix = (mix &* 0x9E37_79B9_7F4A_7C15) &+ UInt64(bitPattern: Int64(index))
        var r = HumanRNG(seed: mix)
        return r.gaussian()
    }

    /// The stable offset to add to a shape parameter whose per-movement SD is `sd`.
    /// `channel` separates independent quantities (curvature, along-, across-error); `index`
    /// separates the strokes within a movement so each correction keeps its own habit.
    public func stableOffset(channel: UInt64, angle: Double, index: Int, sd: Double) -> Double {
        guard consistency > 0 else { return 0 }
        return unitNormal(channel: channel, angle: angle, index: index) * sd * consistency.squareRoot()
    }

    /// Multiplier for the remaining per-movement (independent) noise, so stable and residual
    /// variances add back up to the original: `c·σ² + (1−c)·σ² = σ²`.
    public var residualScale: Double {
        consistency > 0 ? (1 - consistency).squareRoot() : 1
    }

    // Channels.
    public static let curvatureChannel: UInt64 = 1
    public static let alongChannel: UInt64 = 2
    public static let acrossChannel: UInt64 = 3
}
