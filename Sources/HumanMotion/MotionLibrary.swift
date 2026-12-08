import Foundation

/// One of your own recorded movements, stored in its own frame so it can be replayed
/// between any two points: x runs along start → target in units of the distance,
/// y runs across it.
public struct MotionTemplate: Sendable {
    /// Index of the trial it came from (for leave-one-out comparisons).
    public var source: Int
    public var distance: Double
    public var angle: Double
    public var width: Double
    public var duration: Double
    /// Seconds since movement onset; strictly increasing, starting at 0.
    public var times: [Double]
    public var shape: [Vec2]

    public var indexOfDifficulty: Double { log2(distance / max(width, 1) + 1) }

    /// The shape at a fraction (0...1) of the duration.
    func shape(atFraction f: Double) -> Vec2 {
        let t = clamp(f, 0, 1) * duration
        var lo = 0
        var hi = times.count - 1
        if t <= times[0] { return shape[0] }
        if t >= times[hi] { return shape[hi] }
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if times[mid] <= t { lo = mid } else { hi = mid }
        }
        let span = times[hi] - times[lo]
        let w = span > 0 ? (t - times[lo]) / span : 0
        return shape[lo] + (shape[hi] - shape[lo]) * w
    }

    /// Cuts a recorded trial down to the movement itself: from the moment the cursor
    /// starts moving to the moment it comes to rest (before the click).
    public init?(trial: Trial, source: Int) {
        var s: [TrajectorySample] = []
        for sample in trial.samples {
            if let press = trial.pressTime, sample.t > press + 1e-6 { break }
            if let last = s.last {
                guard sample.t > last.t else { continue }
                if sample.position == last.position { continue }
            }
            s.append(sample)
        }
        guard s.count >= 6 else { return nil }

        // Onset: walk back from the first clearly displaced sample to where the hand was still.
        let origin = s[0].position
        let provisional = trial.isLabeled ? trial.target : s[s.count - 1].position
        let roughDistance = origin.distance(to: provisional)
        guard let far = s.firstIndex(where: { $0.position.distance(to: origin) > max(2, 0.03 * roughDistance) }) else {
            return nil
        }
        var o = max(0, far - 1)
        // Only changes are stored, so a still hand shows up as a gap in time.
        while o > 0 && s[o].t - s[o - 1].t < 0.1 { o -= 1 }
        let e = s.count - 1
        guard e - o >= 4 else { return nil }

        let start = s[o].position
        let target = trial.isLabeled ? trial.target : s[e].position
        let d = start.distance(to: target)
        let duration = s[e].t - s[o].t
        guard d >= 25, duration >= 0.08, duration <= 4 else { return nil }

        var path = 0.0
        for j in (o + 1)...e {
            path += s[j].position.distance(to: s[j - 1].position)
            // A long standstill in the middle is a hesitation, not part of the gesture.
            if s[j].t - s[j - 1].t > 0.35 { return nil }
        }
        guard path / d < 4 else { return nil }

        let dir = (target - start) / d
        let side = dir.perpendicular
        var times: [Double] = []
        var shape: [Vec2] = []
        for j in o...e {
            let rel = s[j].position - start
            times.append(s[j].t - s[o].t)
            shape.append(Vec2(rel.dot(dir) / d, rel.dot(side) / d))
        }
        self.source = source
        self.distance = d
        self.angle = (target - start).angle
        self.width = max(trial.width, 2)
        self.duration = duration
        self.times = times
        self.shape = shape
    }
}

/// Generates movements from your own recordings: picks recorded movements with a similar
/// distance, direction and target size, turns and stretches them onto the new start and
/// target, blends in a second one, warps the timing a little and lands within the target
/// the way you did. No two generated movements are the same, yet every one is built from
/// how you actually move.
public struct MotionLibrary: Sendable {
    public static let minimumTemplates = 12

    public private(set) var templates: [MotionTemplate]
    /// A trial index to leave out, so a movement is never imitated from its own recording.
    public var excludedSource: Int?
    /// Movement time ≈ a + b·ID, fitted on the templates.
    public private(set) var timingA: Double
    public private(set) var timingB: Double
    /// Templates used most recently (last = newest). They are chosen less often for a while,
    /// so the same recorded movement does not keep coming back.
    public private(set) var recentlyUsed: [Int] = []
    public static let recencyMemory = 12

    public init(trials: [Trial]) {
        templates = trials.enumerated().compactMap { MotionTemplate(trial: $0.element, source: $0.offset) }
        timingA = 0.2
        timingB = 0.12
        if templates.count >= 5 {
            let reg = Stats.linearRegression(x: templates.map { $0.indexOfDifficulty }, y: templates.map { $0.duration })
            let b = clamp(reg.slope, 0.02, 0.35)
            let meanID = Stats.mean(templates.map { $0.indexOfDifficulty })
            let meanDuration = Stats.mean(templates.map { $0.duration })
            timingB = b
            timingA = clamp(meanDuration - b * meanID, 0.02, 1.5)
        }
    }

    public var isUsable: Bool { templates.count >= MotionLibrary.minimumTemplates }

    public func predictedDuration(distance: Double, width: Double) -> Double {
        max(0.08, timingA + timingB * log2(distance / max(width, 1) + 1))
    }

    /// A path from `start` to `target`, or nil when no recorded movement is similar enough.
    public mutating func synthesize(from start: Vec2, to target: Vec2, width: Double, speedFactor: Double = 1,
                                    rng: inout HumanRNG) -> DensePath? {
        let d = start.distance(to: target)
        guard d >= 8 else { return nil }
        let angle = (target - start).angle
        let w = max(width, 2)

        var scored: [(index: Int, score: Double)] = []
        for (i, template) in templates.enumerated() where template.source != excludedSource {
            let ds = abs(log(d / template.distance)) / 0.4
            guard ds <= 1.6 else { continue }  // at most about 1.9× longer or shorter
            let da = abs(remainder(angle - template.angle, 2 * Double.pi))
            let dw = abs(log(w / template.width)) / 1.5
            var score = ds * ds + da * da + dw * dw
            if let k = recentlyUsed.lastIndex(of: i) {
                // The more recent, the bigger the penalty; it fades over recencyMemory uses.
                let age = Double(recentlyUsed.count - 1 - k)
                score += 3 * (1 - age / Double(MotionLibrary.recencyMemory))
            }
            scored.append((i, score))
        }
        guard !scored.isEmpty else { return nil }
        scored.sort { $0.score < $1.score }
        var candidates = Array(scored.prefix(6))

        func pick() -> Int {
            let weights = candidates.map { exp(-$0.score) }
            var r = rng.uniform() * weights.reduce(0, +)
            for (k, weight) in weights.enumerated() {
                r -= weight
                if r <= 0 { return k }
            }
            return candidates.count - 1
        }
        let baseIndex = pick()
        let base = templates[candidates[baseIndex].index]
        recentlyUsed.append(candidates[baseIndex].index)
        if recentlyUsed.count > MotionLibrary.recencyMemory { recentlyUsed.removeFirst() }
        candidates.remove(at: baseIndex)
        let other: MotionTemplate? = candidates.isEmpty ? nil : templates[candidates[pick()].index]

        // Variation.
        let timeRatio = predictedDuration(distance: d, width: w) / predictedDuration(distance: base.distance, width: base.width)
            * rng.logNormal(median: 1, sigma: 0.06) / max(speedFactor, 0.1)
        let warp = rng.uniform(-0.2...0.2)
        let lateralScale = clamp(rng.gaussian(mean: 1, sd: 0.12), 0.75, 1.25)
        let blend = other == nil ? 0 : rng.uniform(0...0.3)

        // Land where you landed, relative to the size of the target.
        let baseEnd = base.shape[base.shape.count - 1]
        let baseError = (baseEnd - Vec2(1, 0)) * base.distance
        var landing = baseError * (w / base.width)
        if landing.length > 0.6 * w { landing = landing.normalized * (0.6 * w) }

        let dir = (target - start) / d
        let side = dir.perpendicular
        var endLocal = Vec2(baseEnd.x * d, baseEnd.y * d)
        if let other = other {
            endLocal.y = ((1 - blend) * baseEnd.y + blend * other.shape(atFraction: 1).y) * lateralScale * d
        } else {
            endLocal.y *= lateralScale
        }
        let shift = Vec2(d, 0) + landing - endLocal

        var times: [Double] = []
        var points: [Vec2] = []
        times.reserveCapacity(base.times.count)
        points.reserveCapacity(base.times.count)
        let total = base.duration * timeRatio
        for j in 0..<base.times.count {
            let f = base.duration > 0 ? base.times[j] / base.duration : 0
            let p = base.shape[j]
            var y = p.y
            if let other = other { y = (1 - blend) * y + blend * other.shape(atFraction: f).y }
            var local = Vec2(p.x * d, y * lateralScale * d)
            // Spread the landing adjustment over the second part of the movement.
            let u = clamp((f - 0.25) / 0.75, 0, 1)
            local = local + shift * (u * u * u * (10 - 15 * u + 6 * u * u))
            let t = (f + warp * f * (1 - f)) * total
            if let last = times.last, t <= last { continue }
            times.append(t)
            points.append(start + dir * local.x + side * local.y)
        }
        guard points.count >= 2 else { return nil }
        points[0] = start
        times[0] = 0
        return DensePath(times: times, points: points)
    }
}
