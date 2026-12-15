import Foundation

/// One ballistic submovement: a minimum-jerk stroke of the hand with a skewed velocity
/// profile and a slight lateral curve, seen through the pointer-acceleration curve.
/// A full human movement is a superposition of these.
public struct Submovement: Sendable, Equatable {
    /// Start time (s) relative to the beginning of the movement.
    public var start: Double
    public var duration: Double
    public var displacement: Vec2
    /// Maximum lateral bulge as a fraction of |displacement|; sign selects the side.
    public var curvature: Double
    /// Time-warp exponent (< 1 shifts the speed peak earlier).
    public var skew: Double
    /// Pointer-acceleration exponent γ: cursor speed ∝ hand speed^γ (1 = no acceleration).
    public var acceleration: Double
    /// Cumulative cursor progress at evenly spaced times (empty when γ = 1).
    private var progressTable: [Double]

    static let tableSize = 256

    public init(start: Double, duration: Double, displacement: Vec2, curvature: Double, skew: Double, acceleration: Double = 1) {
        self.start = start
        self.duration = duration
        self.displacement = displacement
        self.curvature = curvature
        self.skew = skew
        self.acceleration = acceleration
        self.progressTable = Submovement.makeProgressTable(skew: skew, acceleration: acceleration)
    }

    public var end: Double { start + duration }

    /// Minimum-jerk position profile (Flash & Hogan 1985): 10x³ − 15x⁴ + 6x⁵.
    @inline(__always)
    static func minimumJerk(_ x: Double) -> Double {
        x * x * x * (10 + x * (-15 + 6 * x))
    }

    /// The hand moves with a (skewed) minimum-jerk profile. With acceleration the cursor's
    /// speed is the hand's speed to the power γ, rescaled so the stroke still covers its
    /// displacement: a sharper speed peak with longer, slower tails.
    private static func makeProgressTable(skew k: Double, acceleration g: Double) -> [Double] {
        guard abs(g - 1) > 1e-6 else { return [] }
        let n = tableSize
        var table = [Double](repeating: 0, count: n + 1)
        var previous = 0.0
        for i in 1...n {
            let s = minimumJerk(pow(Double(i) / Double(n), k))
            let handSpeed = max(0, s - previous) * Double(n)
            table[i] = table[i - 1] + pow(handSpeed, g)
            previous = s
        }
        let total = table[n]
        guard total > 0 else { return [] }
        for i in 0...n { table[i] /= total }
        return table
    }

    /// Fraction of the displacement covered at normalised time tau ∈ [0, 1].
    func progress(_ tau: Double) -> Double {
        guard !progressTable.isEmpty else { return Submovement.minimumJerk(pow(tau, skew)) }
        let x = tau * Double(Submovement.tableSize)
        let i = Int(x)
        if i >= Submovement.tableSize { return 1 }
        let f = x - Double(i)
        return progressTable[i] + (progressTable[i + 1] - progressTable[i]) * f
    }

    /// Offset contributed by this submovement at time t (0 before, full displacement after).
    public func offset(at t: Double) -> Vec2 {
        if t <= start { return .zero }
        if t >= end { return displacement }
        let s = progress((t - start) / duration)
        let along = displacement * s
        // The bulge goes out and comes back: 4s(1−s) peaks at mid-path and is 0 at both ends.
        let bulge = curvature * displacement.length * 4 * s * (1 - s)
        return along + displacement.perpendicular.normalized * bulge
    }
}

/// The intended (noise-free) movement: a sequence of overlapping submovements, with
/// pauses where the finger or mouse is lifted to re-position (clutching).
public struct MovementPlan: Sendable {
    public var origin: Vec2
    public var target: Vec2
    public var targetWidth: Double
    public var submovements: [Submovement]
    /// Intervals during which the device is lifted: the cursor is completely still.
    public var pauses: [ClosedRange<Double>]

    public init(origin: Vec2, target: Vec2, targetWidth: Double, submovements: [Submovement], pauses: [ClosedRange<Double>] = []) {
        self.origin = origin
        self.target = target
        self.targetWidth = targetWidth
        self.submovements = submovements
        self.pauses = pauses
    }

    public var duration: Double { submovements.map { $0.end }.max() ?? 0 }

    public var endpoint: Vec2 { submovements.reduce(origin) { $0 + $1.displacement } }

    /// Number of times the device is lifted during this movement.
    public var clutchCount: Int { pauses.count }

    public func position(at t: Double) -> Vec2 {
        submovements.reduce(origin) { $0 + $1.offset(at: t) }
    }

    public func isPaused(at t: Double) -> Bool {
        pauses.contains { $0.contains(t) }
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
///
/// When the distance exceeds what one stroke of the finger or hand can cover
/// (`strokeReach`), the movement starts with "transport" strokes separated by lifts,
/// as on a trackpad or with a mouse that runs out of desk.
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
        rng: inout HumanRNG,
        program: MotorProgram = .neutral
    ) -> MovementPlan {
        let width = max(targetWidth, 1)
        let tolerance = max(0.75, width * p.targetTolerance)
        var submovements: [Submovement] = []
        var pauses: [ClosedRange<Double>] = []
        var current = origin
        var t = 0.0

        // Transport strokes: full-reach swipes towards the target, each followed by a lift.
        if p.strokeReach > 0 {
            for _ in 0..<20 {
                let remaining = target - current
                let d = remaining.length
                let reach = p.strokeReach * rng.logNormal(median: 1, sigma: p.strokeReachSigma)
                // The final, aimed stroke takes over once the target is within one reach.
                if d <= reach * 1.15 { break }
                let angleError = rng.gaussian(sd: 0.07)
                let dir = remaining.normalized
                let rotated = Vec2(dir.x * cos(angleError) - dir.y * sin(angleError),
                                   dir.x * sin(angleError) + dir.y * cos(angleError))
                let displacement = rotated * reach
                // Not aimed at anything precise: an easy, fixed-difficulty swipe.
                let duration = fittsTime(distance: reach, width: reach * 0.35, profile: p)
                    * rng.logNormal(median: 1, sigma: p.durationSigma)
                submovements.append(Submovement(
                    start: t,
                    duration: duration,
                    displacement: displacement,
                    curvature: strokeCurvature(displacement, primary: true, profile: p, rng: &rng, program: program),
                    skew: rng.uniform(p.velocitySkew),
                    acceleration: p.accelerationExponent))
                let pause = min(1.0, rng.logNormal(median: p.clutchPauseMedian, sigma: p.clutchPauseSigma))
                pauses.append((t + duration)...(t + duration + pause))
                current = current + displacement
                t += duration + pause
            }
        }

        // The aimed phase: primary stroke plus corrections.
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
            // The scatter is split into a stable, per-direction part (shared across the
            // session, keyed by the aim direction and the stroke index) and a residual that
            // is fresh each movement, so repeated aims land in a repeatable pattern.
            let aimAngle = dir.angle
            let along: Double
            let across: Double
            if isLast {
                // Final fine adjustment: slow and accurate.
                let sd = min(0.4, tolerance * 0.3)
                along = program.stableOffset(channel: MotorProgram.alongChannel, angle: aimAngle, index: index, sd: sd)
                    + rng.gaussian(sd: sd * program.residualScale)
                across = program.stableOffset(channel: MotorProgram.acrossChannel, angle: aimAngle, index: index, sd: sd)
                    + rng.gaussian(sd: sd * program.residualScale)
            } else {
                let gain = isPrimary ? 1.0 : p.correctionErrorGain
                let sdAlong = max(p.minAimErrorSD, p.aimErrorAlong * gain * d)
                let sdAcross = max(p.minAimErrorSD * 0.7, p.aimErrorAcross * gain * d)
                along = p.aimBiasAlong * d
                    + program.stableOffset(channel: MotorProgram.alongChannel, angle: aimAngle, index: index, sd: sdAlong)
                    + rng.gaussian(sd: sdAlong * program.residualScale)
                across = program.stableOffset(channel: MotorProgram.acrossChannel, angle: aimAngle, index: index, sd: sdAcross)
                    + rng.gaussian(sd: sdAcross * program.residualScale)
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

            submovements.append(Submovement(
                start: t,
                duration: duration,
                displacement: displacement,
                curvature: strokeCurvature(displacement, primary: isPrimary, profile: p, rng: &rng, program: program),
                skew: rng.uniform(p.velocitySkew),
                acceleration: p.accelerationExponent))

            current = aim
            t += duration * rng.uniform(p.submovementOverlap)
            index += 1
        }

        return MovementPlan(origin: origin, target: target, targetWidth: width,
                            submovements: submovements, pauses: pauses)
    }

    private static func strokeCurvature(_ displacement: Vec2, primary: Bool, profile p: HumanProfile, rng: inout HumanRNG, program: MotorProgram) -> Double {
        // Random bulge, split into a stable per-direction component and fresh residual noise.
        let sd = p.curvatureSD * (primary ? 1 : 1.6)
        var curvature = program.stableOffset(channel: MotorProgram.curvatureChannel, angle: displacement.angle, index: 0, sd: sd)
            + rng.gaussian(sd: sd * program.residualScale)
        if primary {
            // Rotation about the wrist/elbow (below the cursor) bows horizontal
            // strokes upward; handedness tilts diagonal strokes to one side.
            let angle = displacement.angle
            curvature += -p.curvatureBias * cos(angle)
                + 0.5 * p.curvatureBias * p.handedness * sin(angle)
        }
        return min(max(curvature, -0.3), 0.3)
    }
}
