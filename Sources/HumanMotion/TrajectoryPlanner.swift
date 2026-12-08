import Foundation

/// One ballistic submovement: a minimum-jerk stroke with a skewed velocity profile
/// and a slight lateral curve. A full human movement is a superposition of these.
public struct Submovement: Sendable, Equatable {
    /// Start time (s) relative to the beginning of the movement.
    public var start: Double
    public var duration: Double
    public var displacement: Vec2
    /// Maximum lateral bulge as a fraction of |displacement|; sign selects the side.
    public var curvature: Double
    /// Time-warp exponent (< 1 shifts the speed peak earlier).
    public var skew: Double

    public init(start: Double, duration: Double, displacement: Vec2, curvature: Double, skew: Double) {
        self.start = start
        self.duration = duration
        self.displacement = displacement
        self.curvature = curvature
        self.skew = skew
    }

    public var end: Double { start + duration }

    /// Minimum-jerk position profile (Flash & Hogan 1985): 10x³ − 15x⁴ + 6x⁵.
    @inline(__always)
    static func minimumJerk(_ x: Double) -> Double {
        x * x * x * (10 + x * (-15 + 6 * x))
    }

    /// Offset contributed by this submovement at time t (0 before, full displacement after).
    public func offset(at t: Double) -> Vec2 {
        if t <= start { return .zero }
        if t >= end { return displacement }
        let tau = (t - start) / duration
        let s = Submovement.minimumJerk(pow(tau, skew))
        let along = displacement * s
        // The bulge goes out and comes back: 4s(1−s) peaks at mid-path and is 0 at both ends.
        let bulge = curvature * displacement.length * 4 * s * (1 - s)
        return along + displacement.perpendicular.normalized * bulge
    }
}

/// The intended (noise-free) movement: a sequence of overlapping submovements.
public struct MovementPlan: Sendable {
    public var origin: Vec2
    public var target: Vec2
    public var targetWidth: Double
    public var submovements: [Submovement]

    public init(origin: Vec2, target: Vec2, targetWidth: Double, submovements: [Submovement]) {
        self.origin = origin
        self.target = target
        self.targetWidth = targetWidth
        self.submovements = submovements
    }

    public var duration: Double { submovements.map { $0.end }.max() ?? 0 }

    public var endpoint: Vec2 { submovements.reduce(origin) { $0 + $1.displacement } }

    public func position(at t: Double) -> Vec2 {
        submovements.reduce(origin) { $0 + $1.offset(at: t) }
    }

    /// Central-difference velocity of the intended path (points/s).
    public func velocity(at t: Double) -> Vec2 {
        let h = 0.001
        let a = max(0, t - h)
        let b = t + h
        return (position(at: b) - position(at: a)) / (b - a)
    }
}

/// Plans a movement the way the motor system does it (Meyer's optimized submovement model):
/// a fast, imprecise primary stroke, followed by smaller corrective strokes until the
/// cursor is on the target. Each stroke's duration follows Fitts' law.
public enum TrajectoryPlanner {
    public static func fittsTime(distance: Double, width: Double, profile p: HumanProfile) -> Double {
        let difficulty = log2(distance / max(width, 1) + 1)
        return (p.fittsA + p.fittsB * difficulty) / max(p.speedFactor, 0.05)
    }

    public static func plan(
        from origin: Vec2,
        to target: Vec2,
        targetWidth: Double,
        profile p: HumanProfile,
        rng: inout HumanRNG
    ) -> MovementPlan {
        let width = max(targetWidth, 1)
        let tolerance = max(0.75, width * p.targetTolerance)
        var submovements: [Submovement] = []
        var current = origin
        var t = 0.0
        var index = 0

        while index <= p.maxCorrections {
            let remaining = target - current
            let d = remaining.length
            if d < 0.5 { break }
            if index > 0 && d <= tolerance { break }

            let isPrimary = index == 0
            let isLast = index == p.maxCorrections
            let dir = remaining.normalized
            let side = dir.perpendicular

            // Where this stroke will actually end up (signal-dependent endpoint noise).
            let along: Double
            let across: Double
            if isLast {
                // Final fine adjustment: slow and accurate.
                let sd = min(0.4, tolerance * 0.3)
                along = rng.gaussian(sd: sd)
                across = rng.gaussian(sd: sd)
            } else {
                let gain = isPrimary ? 1.0 : p.correctionErrorGain
                along = rng.gaussian(
                    mean: p.aimBiasAlong * d,
                    sd: max(p.minAimErrorSD, p.aimErrorAlong * gain * d))
                across = rng.gaussian(
                    sd: max(p.minAimErrorSD * 0.7, p.aimErrorAcross * gain * d))
            }
            let aim = target + dir * along + side * across
            let displacement = aim - current
            let distance = displacement.length
            if distance < 0.3 { break }

            var duration = fittsTime(distance: distance, width: width, profile: p)
                * rng.logNormal(median: 1, sigma: p.durationSigma)
            if !isPrimary {
                duration = max(p.minCorrectionDuration, duration * p.correctionDurationScale)
            }

            var curvature = rng.gaussian(sd: p.curvatureSD * (isPrimary ? 1 : 1.6))
            if isPrimary {
                // Rotation about the wrist/elbow (below the cursor) bows horizontal
                // strokes upward; handedness tilts diagonal strokes to one side.
                let angle = displacement.angle
                curvature += -p.curvatureBias * cos(angle)
                    + 0.5 * p.curvatureBias * p.handedness * sin(angle)
            }
            curvature = min(max(curvature, -0.25), 0.25)

            submovements.append(Submovement(
                start: t,
                duration: duration,
                displacement: displacement,
                curvature: curvature,
                skew: rng.uniform(p.velocitySkew)))

            current = aim
            t += duration * rng.uniform(p.submovementOverlap)
            index += 1
        }

        return MovementPlan(origin: origin, target: target, targetWidth: width, submovements: submovements)
    }
}
