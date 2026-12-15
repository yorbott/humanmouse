import Foundation

/// A timestamped cursor position. `t` is seconds from the start of the sequence.
public struct TrajectorySample: Sendable, Equatable, Codable {
    public var t: Double
    public var position: Vec2

    public init(t: Double, position: Vec2) {
        self.t = t
        self.position = position
    }
}

/// Stateful generator for a "virtual hand": keeps one random stream and one noise
/// state across movements, hovers and clicks, so a sequence of actions is continuous.
public final class MotionSession {
    public var profile: HumanProfile
    /// Your own recorded movements. When set (and large enough), movements are built from
    /// them, with the feedback-controlled hand for the rest.
    public var library: MotionLibrary?
    /// When set, tempo and target size drift slowly around the profile's values.
    public var variation: SlowVariation? {
        didSet { variationTime = clock }
    }
    /// Extra tempo spread from one movement to the next (log-scale SD; 0.2 ≈ ±20%), on top
    /// of the slow drift. 0 = off.
    public var moveTempoSD = 0.0
    /// Seconds of generated motion (movements and hovers) so far.
    public private(set) var clock = 0.0
    private var variationTime = 0.0
    public let seed: UInt64
    private var rng: HumanRNG
    private var noise: MotorNoise
    private let program: MotorProgram

    public init(profile: HumanProfile = .standard, seed: UInt64? = nil, library: MotionLibrary? = nil) {
        let s = seed ?? UInt64.random(in: 0...UInt64.max)
        self.profile = profile
        self.library = library
        self.seed = s
        var r = HumanRNG(seed: s)
        self.noise = MotorNoise(profile: profile, rng: &r)
        self.rng = r
        // Derived from the session seed so each session is a different "person", but stable
        // within the session: repeated aims in the same direction share their shape.
        self.program = MotorProgram(seed: s ^ 0x5DEE_CE66_D1B2_A5A5, consistency: profile.motorConsistency)
    }

    /// Plans a movement from the actual cursor position to `target`.
    /// The noise currently displacing the cursor is subtracted, so the intended path
    /// starts where the "hand" really is and the first sample does not jump.
    public func plan(from cursor: Vec2, to target: Vec2, targetWidth: Double) -> MovementPlan {
        TrajectoryPlanner.plan(
            from: cursor - noise.offset,
            to: target,
            targetWidth: targetWidth,
            profile: profile,
            rng: &rng,
            program: program)
    }

    /// Samples a plan at the mouse's report rate and adds neuromotor noise.
    public func render(_ plan: MovementPlan) -> [TrajectorySample] {
        var samples: [TrajectorySample] = []
        let end = plan.duration
        guard end > 0 else { return samples }
        samples.reserveCapacity(Int(end * profile.pollingRate) + 4)
        var t = 0.0
        let unit = max(0, profile.deviceUnit)
        var lastKept: Vec2? = nil
        while t < end {
            let next = min(t + nextReportInterval(), end)
            let dt = next - t
            t = next
            // While the finger/mouse is lifted the sensor reports nothing: no tremor, no drift.
            let offset = plan.isPaused(at: t)
                ? noise.offset
                : noise.step(dt: dt, velocity: plan.velocity(at: t), profile: profile, rng: &rng)
            let position = plan.position(at: t) + offset
            // Drop reports the cursor is too slow to trigger: an observer polling on change sees
            // nothing until the cursor has moved a whole device unit, so the interval stretches.
            // Noise still steps every tick above, so the dynamics are unchanged — only whether a
            // sample is emitted. The final sample is always kept so the move ends where it should.
            if unit > 0, let last = lastKept, t < end, (position - last).length < unit {
                continue
            }
            samples.append(TrajectorySample(t: t, position: position))
            lastKept = position
        }
        return samples
    }

    /// Turns slow variation on with a random starting point.
    public func enableSlowVariation(_ v: SlowVariation = SlowVariation()) {
        var v = v
        v.randomize(rng: &rng)
        variation = v
    }

    public func move(from cursor: Vec2, to target: Vec2, targetWidth: Double = 24) -> [TrajectorySample] {
        var width = targetWidth
        let baseSpeed = profile.speedFactor
        if var v = variation {
            v.advance(by: clock - variationTime, rng: &rng)
            variation = v
            profile.speedFactor = baseSpeed * v.tempo
            width = clamp(targetWidth * v.size, 4, 400)
        }
        if moveTempoSD > 0 {
            profile.speedFactor *= exp(clamp(rng.gaussian(mean: 0, sd: moveTempoSD), -2.5 * moveTempoSD, 2.5 * moveTempoSD))
        }
        defer { profile.speedFactor = baseSpeed }
        let samples = generateMove(from: cursor, to: target, targetWidth: width)
        clock += samples.last?.t ?? 0
        return samples
    }

    private func generateMove(from cursor: Vec2, to target: Vec2, targetWidth: Double) -> [TrajectorySample] {
        guard var library = library, library.isUsable else {
            return render(plan(from: cursor, to: target, targetWidth: targetWidth))
        }
        let start = cursor - noise.offset
        let synthesized = library.synthesize(from: start, to: target, width: targetWidth,
                                             speedFactor: profile.speedFactor, rng: &rng)
        self.library = library  // keeps which recordings were used recently
        if var path = synthesized {
            // A recorded movement already has your tremor and sensor steps: no extra noise.
            // If it lands outside the target, the hand corrects the last bit with feedback.
            if path.end.distance(to: target) > max(2, targetWidth * 0.55) {
                path.append(handPath(from: path.end, to: target, width: targetWidth, library: library))
            }
            return render(path, addNoise: false)
        }
        // Nothing similar recorded (e.g. a much longer distance): the feedback hand.
        return render(handPath(from: start, to: target, width: targetWidth, library: library), addNoise: true)
    }

    private func handPath(from start: Vec2, to target: Vec2, width: Double, library: MotionLibrary) -> DensePath {
        let d = start.distance(to: target)
        let jitter = rng.logNormal(median: 1, sigma: clamp(profile.durationSigma, 0.04, 0.2))
        let duration = library.predictedDuration(distance: d, width: width) * jitter / max(profile.speedFactor, 0.1)
        let settings = FeedbackHand.settings(distance: d, width: width, duration: duration, profile: profile, rng: &rng)
        return FeedbackHand.path(from: start, to: target, settings: settings, rng: &rng)
    }

    /// Samples a path at the mouse's report rate; optionally adds neuromotor noise.
    public func render(_ path: DensePath, addNoise: Bool) -> [TrajectorySample] {
        var samples: [TrajectorySample] = []
        let end = path.duration
        guard end > 0 else { return samples }
        samples.reserveCapacity(Int(end * profile.pollingRate) + 4)
        var t = 0.0
        while t < end {
            let next = min(t + nextReportInterval(), end)
            let dt = next - t
            t = next
            let offset = addNoise
                ? noise.step(dt: dt, velocity: path.velocity(at: t), profile: profile, rng: &rng)
                : noise.offset
            samples.append(TrajectorySample(t: t, position: path.position(at: t) + offset))
        }
        return samples
    }

    /// A resting hand for `duration` seconds: only tremor and drift remain. After pixel
    /// quantisation this is mostly stillness with an occasional one-pixel creep.
    public func hover(at cursor: Vec2, duration: Double) -> [TrajectorySample] {
        var samples: [TrajectorySample] = []
        let intended = cursor - noise.offset
        var t = 0.0
        while t < duration {
            let next = min(t + nextReportInterval(), duration)
            let dt = next - t
            t = next
            let offset = noise.step(dt: dt, velocity: .zero, profile: profile, rng: &rng)
            samples.append(TrajectorySample(t: t, position: intended + offset))
        }
        clock += duration
        return samples
    }

    public func nextReportInterval() -> Double {
        let mean = 1 / max(profile.pollingRate, 1)
        return max(mean * 0.25, rng.gaussian(mean: mean, sd: profile.pollingJitter))
    }

    public func preClickDwell() -> Double {
        min(1.5, rng.logNormal(median: profile.preClickDwellMedian, sigma: profile.preClickDwellSigma))
    }

    public func clickHold() -> Double {
        min(0.4, max(0.03, rng.logNormal(median: profile.clickHoldMedian, sigma: profile.clickHoldSigma)))
    }

    public func doubleClickGap() -> Double {
        min(0.3, max(0.04, rng.logNormal(median: profile.doubleClickGapMedian, sigma: profile.doubleClickGapSigma)))
    }

    /// A natural pause between actions (s).
    public func thinkingPause(median: Double = 0.45) -> Double {
        // In a slower phase you also pause a little longer between actions.
        min(4, rng.logNormal(median: median / (variation?.tempo ?? 1), sigma: 0.5))
    }

    /// A pause while idling at the desk: usually a few seconds, sometimes much longer.
    public func idlePause() -> Double {
        min(30, max(0.8, rng.logNormal(median: 4 / (variation?.tempo ?? 1), sigma: 0.8)))
    }

    public func uniform(_ range: ClosedRange<Double>) -> Double {
        rng.uniform(range)
    }

    public func logNormal(median: Double, sigma: Double) -> Double {
        rng.logNormal(median: median, sigma: sigma)
    }
}
