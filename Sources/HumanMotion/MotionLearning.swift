import Foundation

// MARK: - Data

/// One aimed movement: from where the cursor was (usually the previous click) to a target.
public struct Trial: Sendable, Codable, Equatable {
    /// Cursor positions, ending at (or just before) the press on the target.
    public var samples: [TrajectorySample]
    public var start: Vec2
    public var target: Vec2
    /// Target diameter in points.
    public var width: Double
    /// Time of the button press, on the same clock as `samples` (calibration only).
    public var pressTime: Double?
    /// Button-down → button-up duration (calibration only).
    public var pressDuration: Double?
    /// true when the target was known (calibration); false when inferred from a free recording.
    public var isLabeled: Bool

    public init(samples: [TrajectorySample], start: Vec2, target: Vec2, width: Double,
                pressTime: Double? = nil, pressDuration: Double? = nil, isLabeled: Bool = true) {
        self.samples = samples
        self.start = start
        self.target = target
        self.width = width
        self.pressTime = pressTime
        self.pressDuration = pressDuration
        self.isLabeled = isLabeled
    }
}

/// Kinematic features of a single movement, measured the same way for real and simulated data.
public struct TrialFeatures: Sendable, Equatable {
    public var distance: Double
    public var width: Double
    public var indexOfDifficulty: Double
    /// Onset to end of movement (s), lifts included.
    public var movementTime: Double
    /// Duration of the first aimed submovement (s).
    public var primaryDuration: Double
    /// Time of peak speed as a fraction of the first aimed submovement.
    public var peakFraction: Double
    /// Peak speed / mean speed of the first aimed submovement (1.875 for pure minimum jerk;
    /// higher with pointer acceleration).
    public var peakToMean: Double
    /// Where the first aimed submovement ended relative to the target, as a fraction of
    /// the distance it had to cover.
    public var primaryErrorAlong: Double
    public var primaryErrorAcross: Double
    /// Signed maximum lateral deviation of the first aimed submovement / its chord length.
    public var curvature: Double
    /// Direction of the aimed movement (radians, screen coordinates).
    public var angle: Double
    public var straightness: Double
    /// Speed peaks within the aimed phase (1 = one smooth stroke, more = corrections).
    public var speedPeaks: Int
    /// Times the finger/mouse was lifted to re-position (clutching).
    public var clutches: Int
    public var clutchPauses: [Double]
    /// Lengths (pt) of the strokes before each lift.
    public var strokeLengths: [Double]
    /// End of movement → button press (s), calibration only.
    public var dwell: Double?
    public var pressDuration: Double?
    public var reportIntervals: [Double]
}

// MARK: - Measuring one movement

public enum TrialAnalyzer {
    public static func features(of trial: Trial) -> TrialFeatures? {
        // A still device sends no reports: drop repeated positions, so real recordings
        // and generated movements are measured on the same footing.
        var s: [TrajectorySample] = []
        s.reserveCapacity(trial.samples.count)
        for x in trial.samples {
            if let last = s.last, last.position.distance(to: x.position) < 0.01 { continue }
            s.append(x)
        }
        guard s.count >= 6 else { return nil }
        let speeds = TrajectoryStats.smoothedSpeeds(s, window: 2)
        guard let peak = speeds.max(), peak > 60 else { return nil }
        // Onset: the last report before the cursor clearly leaves its resting place. (A
        // threshold relative to the peak speed would miss the slow start of a fast flick.)
        guard let firstMoved = s.firstIndex(where: { $0.position.distance(to: s[0].position) > 2 }) else { return nil }
        let o = max(0, firstMoved - 1)
        // End: the last report before the click when it is known, so the slow final
        // corrections count too (that is where small targets cost their time). Otherwise
        // the last report that still moves at a perceptible speed.
        var e: Int
        if let press = trial.pressTime, let last = s.lastIndex(where: { $0.t <= press + 1e-6 }) {
            e = last
        } else if let endIndex = speeds.lastIndex(where: { $0 > 25 }) {
            e = min(s.count - 1, endIndex + 1)
        } else {
            return nil
        }
        guard e > o + 2 else { return nil }

        let target = trial.target
        let startPos = s[o].position
        let distance = startPos.distance(to: target)
        guard distance > 20 else { return nil }
        // The resting sample can be from long before the hand started (reaction time):
        // the movement starts one report interval before the first moved report.
        let firstGap = s[o + 1].t - s[o].t
        let startTime = firstGap > 0.05 ? s[o + 1].t - 0.008 : s[o].t
        let movementTime = s[e].t - startTime
        guard movementTime > 0.05 else { return nil }

        var path = 0.0
        var intervals: [Double] = []
        for j in (o + 1)...e {
            path += s[j].position.distance(to: s[j - 1].position)
            let dt = s[j].t - s[j - 1].t
            if dt > 0 && dt < 0.05 { intervals.append(dt) }
        }
        let straightness = path > 0 ? startPos.distance(to: s[e].position) / path : 1
        let typicalInterval = Stats.median(intervals) ?? 0.008
        // A mouse that stands still sends nothing either, so only clear gaps count as lifts.
        let liftGap = max(0.06, 5 * typicalInterval)

        // Lifts: a gap in the reports while the target is still far away. (Short stops
        // near the target are pauses between corrections, not lifts.)
        var strokeStart = o
        var clutchPauses: [Double] = []
        var strokeLengths: [Double] = []
        // (The gap before the first moved report is the hand at rest, not a lift.)
        for j in (o + 1)...e where j > o + 1 {
            let gap = s[j].t - s[j - 1].t
            guard gap > liftGap else { continue }
            if s[j - 1].position.distance(to: target) > 0.25 * distance {
                clutchPauses.append(gap)
                strokeLengths.append(s[strokeStart].position.distance(to: s[j - 1].position))
                strokeStart = j
            }
        }

        // The aimed phase starts after the last lift.
        let a = strokeStart
        let aimStart = a > o ? s[a - 1].position : startPos
        let aimStartTime = a > o ? s[a].t - typicalInterval : startTime
        let aimDistance = aimStart.distance(to: target)
        guard aimDistance > 5, e > a + 1 else { return nil }
        let dir = (target - aimStart) / aimDistance
        let side = dir.perpendicular

        // Peak speed, then the end of the first aimed submovement: the speed minimum that is
        // followed by a clear re-acceleration (a correction), or the movement end.
        var peakIndex = a
        for i in a...e where speeds[i] > speeds[peakIndex] { peakIndex = i }
        let aimPeak = speeds[peakIndex]
        var runningMin = peakIndex
        var primaryEnd = e
        if peakIndex < e {
            for i in (peakIndex + 1)...e {
                if speeds[i] < speeds[runningMin] { runningMin = i }
                if speeds[runningMin] < 0.6 * aimPeak && speeds[i] - speeds[runningMin] > 0.08 * aimPeak {
                    primaryEnd = runningMin
                    break
                }
            }
        }
        let primaryDuration = s[primaryEnd].t - aimStartTime
        guard primaryDuration > 0.03 else { return nil }
        let peakFraction = clamp((s[peakIndex].t - aimStartTime) / primaryDuration, 0, 1)

        let p1 = s[primaryEnd].position
        let err = p1 - target
        let errorAlong = err.dot(dir) / aimDistance
        let errorAcross = err.dot(side) / aimDistance

        // Curvature of the first aimed stroke relative to its own chord (same sign
        // convention as Submovement: positive bulges towards chord.perpendicular).
        var curvature = 0.0
        let chord = p1 - aimStart
        let chordLength = chord.length
        if chordLength > 10 && primaryEnd > a {
            let cp = chord.normalized.perpendicular
            var best = 0.0
            for j in a...primaryEnd {
                let dev = (s[j].position - aimStart).dot(cp)
                if abs(dev) > abs(best) { best = dev }
            }
            curvature = best / chordLength
        }
        let meanSpeed = chordLength / primaryDuration
        let peakToMean = meanSpeed > 1 ? aimPeak / meanSpeed : 1.875

        var dwell: Double? = nil
        if let press = trial.pressTime {
            dwell = max(0, press - s[e].t)
        }

        return TrialFeatures(
            distance: distance,
            width: trial.width,
            indexOfDifficulty: log2(distance / max(trial.width, 1) + 1),
            movementTime: movementTime,
            primaryDuration: primaryDuration,
            peakFraction: peakFraction,
            peakToMean: peakToMean,
            primaryErrorAlong: errorAlong,
            primaryErrorAcross: errorAcross,
            curvature: curvature,
            angle: (target - aimStart).angle,
            straightness: straightness,
            speedPeaks: TrajectoryStats(Array(s[a...e])).speedPeaks,
            clutches: clutchPauses.count,
            clutchPauses: clutchPauses,
            strokeLengths: strokeLengths,
            dwell: dwell,
            pressDuration: trial.pressDuration,
            reportIntervals: intervals)
    }
}

// MARK: - Summary statistics over many movements

public struct MotionMetrics: Sendable {
    public var trials: Int
    /// Regression of movement time on index of difficulty: MT = a + b·ID.
    public var fittsA: Double
    public var fittsB: Double
    public var fittsR2: Double
    /// SD of log(MT / fitted MT): trial-to-trial timing variability.
    public var movementTimeSigma: Double
    public var idRange: Double
    public var peakFraction: Double
    public var peakFractionSD: Double
    public var straightness: Double
    public var speedPeaks: Double
    public var errorAlongMean: Double
    public var errorAlongSD: Double
    public var errorAcrossSD: Double
    /// Curvature model c = α·cos(angle) + β·sin(angle) + noise.
    public var curvatureCos: Double
    public var curvatureSin: Double
    public var curvatureResidualSD: Double
    public var reportRate: Double
    public var reportJitter: Double
    public var dwellMedian: Double?
    public var dwellSigma: Double?
    public var pressMedian: Double?
    public var pressSigma: Double?
    /// Mean peak/mean speed ratio of the first aimed stroke.
    public var peakToMean: Double
    /// Mean number of lifts per movement, and the share of movements with at least one.
    public var meanClutches: Double
    public var clutchFraction: Double
    public var strokeLengthMedian: Double?
    public var strokeLengthSigma: Double?
    public var clutchPauseMedian: Double?
    public var clutchPauseSigma: Double?

    public init(_ f: [TrialFeatures]) {
        trials = f.count
        let ids = f.map { $0.indexOfDifficulty }
        let mts = f.map { $0.movementTime }
        let reg = Stats.linearRegression(x: ids, y: mts)
        fittsA = reg.intercept
        fittsB = reg.slope
        fittsR2 = reg.r2
        movementTimeSigma = Stats.sd(zip(ids, mts).map { id, mt in
            log(mt / max(0.05, reg.intercept + reg.slope * id))
        })
        idRange = (ids.max() ?? 0) - (ids.min() ?? 0)
        peakFraction = Stats.mean(f.map { $0.peakFraction })
        peakFractionSD = Stats.sd(f.map { $0.peakFraction })
        straightness = Stats.mean(f.map { $0.straightness })
        speedPeaks = Stats.mean(f.map { Double($0.speedPeaks) })

        // Endpoint errors are only meaningful above the absolute noise floor.
        let far = f.filter { $0.distance >= 80 }
        let errSource = far.count >= 5 ? far : f
        errorAlongMean = Stats.mean(errSource.map { $0.primaryErrorAlong })
        errorAlongSD = Stats.sd(errSource.map { $0.primaryErrorAlong })
        errorAcrossSD = Stats.sd(errSource.map { $0.primaryErrorAcross })

        // Least squares without intercept for c = α cos θ + β sin θ.
        var scc = 0.0, scs = 0.0, sss = 0.0, syc = 0.0, sys = 0.0
        for x in f {
            let c = cos(x.angle), s = sin(x.angle)
            scc += c * c; scs += c * s; sss += s * s
            syc += x.curvature * c; sys += x.curvature * s
        }
        let det = scc * sss - scs * scs
        if abs(det) > 1e-9 {
            curvatureCos = (syc * sss - sys * scs) / det
            curvatureSin = (sys * scc - syc * scs) / det
        } else {
            curvatureCos = 0
            curvatureSin = 0
        }
        let a = curvatureCos, b = curvatureSin
        curvatureResidualSD = Stats.sd(f.map { $0.curvature - a * cos($0.angle) - b * sin($0.angle) })

        let intervals = f.flatMap { $0.reportIntervals }
        let medianInterval = Stats.median(intervals) ?? (1.0 / 125)
        reportRate = 1 / max(medianInterval, 0.0005)
        // Robust spread (MAD); polling quantises to ~1 ms, so cap it.
        let mad = Stats.median(intervals.map { abs($0 - medianInterval) }) ?? 0
        reportJitter = min(0.002, max(0.0002, 1.4826 * mad))

        let dwells = f.compactMap { $0.dwell }.filter { $0 > 0.005 }
        dwellMedian = Stats.median(dwells)
        dwellSigma = dwells.count >= 5 ? Stats.sd(dwells.map { log($0) }) : nil
        let presses = f.compactMap { $0.pressDuration }.filter { $0 > 0.01 }
        pressMedian = Stats.median(presses)
        pressSigma = presses.count >= 5 ? Stats.sd(presses.map { log($0) }) : nil

        peakToMean = Stats.mean(f.map { $0.peakToMean })
        meanClutches = Stats.mean(f.map { Double($0.clutches) })
        clutchFraction = f.isEmpty ? 0 : Double(f.filter { $0.clutches > 0 }.count) / Double(f.count)
        let strokes = f.flatMap { $0.strokeLengths }.filter { $0 > 20 }
        strokeLengthMedian = Stats.median(strokes)
        strokeLengthSigma = strokes.count >= 4 ? Stats.sd(strokes.map { log($0) }) : nil
        let lifts = f.flatMap { $0.clutchPauses }
        clutchPauseMedian = Stats.median(lifts)
        clutchPauseSigma = lifts.count >= 4 ? Stats.sd(lifts.map { log($0) }) : nil
    }
}

// MARK: - Fitting a profile

public enum FitError: Error, CustomStringConvertible {
    case notEnoughData(usable: Int, needed: Int)

    public var description: String {
        switch self {
        case let .notEnoughData(usable, needed):
            return "only \(usable) usable movements, at least \(needed) are needed"
        }
    }
}

/// Caveats about the data a profile was fitted on.
public enum FitNote: Sendable, CustomStringConvertible {
    case littleVariety
    case weakFitts(r2: Double)
    case freeRecording
    /// The finger/mouse was lifted mid-movement in this share of movements.
    case clutching(fraction: Double)
    /// These parameters ended at the edge of their plausible range: the model could not
    /// fully reproduce this aspect of the data.
    case parametersAtLimit([String])
    /// Movements are generated from this many of your own recorded movements.
    case library(templates: Int)

    public var description: String {
        switch self {
        case let .library(templates):
            return "Generated from \(templates) of your own movements (each compared without its own recording)."
        case let .clutching(fraction):
            return String(format: "Lifting detected in %.0f%% of movements (trackpad or repositioned mouse); modelled as separate strokes.", fraction * 100)
        case let .parametersAtLimit(names):
            return "At the edge of the plausible range (the model cannot fully match this yet): " + names.joined(separator: ", ")
        case .littleVariety:
            return "Little variety in distance/target size: the speed (Fitts) estimate is uncertain."
        case let .weakFitts(r2):
            return "Movement times barely follow distance/size (R² \(String(format: "%.2f", r2))); were you distracted or moving at a constant pace?"
        case .freeRecording:
            return "Free recording: targets and sizes were inferred, so accuracy and click timing were not measured."
        }
    }
}

public struct FitReport: Sendable {
    public var profile: HumanProfile
    /// Statistics of your own movements.
    public var measured: MotionMetrics
    /// The same statistics for movements generated with the fitted profile.
    public var simulated: MotionMetrics
    public var realFeatures: [TrialFeatures]
    public var simulatedFeatures: [TrialFeatures]
    /// Generated counterparts of the first trials, for side-by-side drawing.
    public var examplePairs: [(real: Trial, simulated: Trial)]
    public var notes: [FitNote]
    /// The same comparison for movements generated from your own recordings
    /// (what profile "mine" uses), when there were enough of them.
    public var library: LibraryComparison?
}

/// Movements generated by MotionLibrary, each without its own recording (leave-one-out).
public struct LibraryComparison: Sendable {
    public var templates: Int
    public var simulated: MotionMetrics
    public var simulatedFeatures: [TrialFeatures]
    public var examplePairs: [(real: Trial, simulated: Trial)]

    /// The report as it reads when compared with these movements instead.
    public func applied(to report: FitReport) -> FitReport {
        var r = report
        r.simulated = simulated
        r.simulatedFeatures = simulatedFeatures
        r.examplePairs = examplePairs
        return r
    }
}

/// Estimates a HumanProfile from real movements by the method of simulated moments:
/// start from direct estimates, then repeatedly generate the same movements (same
/// start, target and size) and nudge each parameter until the generated statistics,
/// measured with exactly the same code, match yours.
public enum ProfileFitter {
    public static let minimumTrials = 12

    /// Plausible range per fitted parameter. A value pinned at an edge means the data
    /// asked for something the model cannot express; it is reported, not hidden.
    static let limits: [(name: String, key: WritableKeyPath<HumanProfile, Double>, range: ClosedRange<Double>)] = [
        ("fittsA", \HumanProfile.fittsA, 0...0.6),
        ("fittsB", \HumanProfile.fittsB, 0.02...0.4),
        ("durationSigma", \HumanProfile.durationSigma, 0.02...0.45),
        ("aimBiasAlong", \HumanProfile.aimBiasAlong, -0.3...0.2),
        ("aimErrorAlong", \HumanProfile.aimErrorAlong, 0.01...0.3),
        ("aimErrorAcross", \HumanProfile.aimErrorAcross, 0.005...0.15),
        ("curvatureSD", \HumanProfile.curvatureSD, 0.005...0.2),
        ("curvatureBias", \HumanProfile.curvatureBias, -0.15...0.15),
        ("accelerationExponent", \HumanProfile.accelerationExponent, 0.8...2.5),
        ("clutchPauseMedian", \HumanProfile.clutchPauseMedian, 0.02...0.8),
    ]

    public static func fit(_ trials: [Trial], base: HumanProfile = .standard, iterations: Int = 8, seed: UInt64 = 1) throws -> FitReport {
        let real = trials.compactMap(TrialAnalyzer.features)
        guard real.count >= minimumTrials else {
            throw FitError.notEnoughData(usable: real.count, needed: minimumTrials)
        }
        let m = MotionMetrics(real)
        let usable = trials.filter { TrialAnalyzer.features(of: $0) != nil }
        var notes: [FitNote] = []

        var p = base
        p.speedFactor = 1
        func set(_ key: WritableKeyPath<HumanProfile, Double>, _ value: Double) {
            guard value.isFinite else { return }
            if let limit = limits.first(where: { $0.key == key }) {
                p[keyPath: key] = clamp(value, limit.range.lowerBound, limit.range.upperBound)
            } else {
                p[keyPath: key] = value
            }
        }

        // Direct estimates.
        if m.reportRate >= 30 && m.reportRate <= 2000 {
            p.pollingRate = m.reportRate
            p.pollingJitter = m.reportJitter
        }
        let clutching = m.clutchFraction >= 0.3 && m.strokeLengthMedian != nil
        if clutching, let reach = m.strokeLengthMedian {
            p.strokeReach = clamp(reach, 80, 3000)
            if let sigma = m.strokeLengthSigma { p.strokeReachSigma = clamp(sigma, 0.05, 0.6) }
            if let pause = m.clutchPauseMedian { set(\.clutchPauseMedian, pause) }
            if let sigma = m.clutchPauseSigma { p.clutchPauseSigma = clamp(sigma, 0.05, 1.0) }
            notes.append(.clutching(fraction: m.clutchFraction))
        } else {
            p.strokeReach = 0
        }
        set(\.fittsA, m.fittsA * 0.9)
        set(\.fittsB, m.fittsB * 0.85)
        set(\.aimBiasAlong, m.errorAlongMean)
        set(\.aimErrorAlong, m.errorAlongSD)
        set(\.aimErrorAcross, m.errorAcrossSD)
        set(\.curvatureSD, m.curvatureResidualSD)
        var curveBias = -m.curvatureCos
        var curveSin = m.curvatureSin
        applyCurvature(&p, bias: curveBias, sinTerm: curveSin)
        var skewCenter = skew(forPeakFraction: m.peakFraction)
        var skewHalfWidth = clamp(m.peakFractionSD * 2.5, 0.02, 0.2)
        p.velocitySkew = skewRange(center: skewCenter, halfWidth: skewHalfWidth)

        if let median = m.pressMedian {
            p.clickHoldMedian = clamp(median, 0.03, 0.4)
            if let s = m.pressSigma { p.clickHoldSigma = clamp(s, 0.05, 0.8) }
        }
        if let median = m.dwellMedian {
            p.preClickDwellMedian = clamp(median, 0.02, 1.0)
            if let s = m.dwellSigma { p.preClickDwellSigma = clamp(s, 0.05, 1.2) }
        }

        // Simulated-moments refinement: generate the same movements, measure them with the
        // same code, and nudge every parameter towards matching your statistics.
        var sim = m
        var simFeatures: [TrialFeatures] = []
        for _ in 0..<max(1, iterations) {
            simFeatures = simulateFeatures(usable, profile: p, seed: seed)
            guard simFeatures.count >= minimumTrials / 2 else { break }
            sim = MotionMetrics(simFeatures)

            if sim.fittsB > 0.005 { set(\.fittsB, p.fittsB * damped(m.fittsB / sim.fittsB)) }
            set(\.fittsA, p.fittsA + 0.8 * (m.fittsA - sim.fittsA))
            if sim.movementTimeSigma > 0.005 {
                set(\.durationSigma, p.durationSigma * damped(m.movementTimeSigma / sim.movementTimeSigma))
            }
            set(\.aimBiasAlong, p.aimBiasAlong + 0.8 * (m.errorAlongMean - sim.errorAlongMean))
            if sim.errorAlongSD > 1e-4 { set(\.aimErrorAlong, p.aimErrorAlong * damped(m.errorAlongSD / sim.errorAlongSD)) }
            if sim.errorAcrossSD > 1e-4 { set(\.aimErrorAcross, p.aimErrorAcross * damped(m.errorAcrossSD / sim.errorAcrossSD)) }
            if sim.curvatureResidualSD > 1e-4 {
                set(\.curvatureSD, p.curvatureSD * damped(m.curvatureResidualSD / sim.curvatureResidualSD))
            }
            curveBias += 0.8 * (-m.curvatureCos + sim.curvatureCos)
            curveSin += 0.8 * (m.curvatureSin - sim.curvatureSin)
            applyCurvature(&p, bias: curveBias, sinTerm: curveSin)
            // Peak fraction rises with the skew exponent by roughly 0.4 per unit.
            skewCenter = clamp(skewCenter + 2.5 * (m.peakFraction - sim.peakFraction), 0.45, 1.35)
            if sim.peakFractionSD > 1e-4 {
                skewHalfWidth = clamp(skewHalfWidth * damped(m.peakFractionSD / sim.peakFractionSD), 0.02, 0.2)
            }
            p.velocitySkew = skewRange(center: skewCenter, halfWidth: skewHalfWidth)
            // A peakier speed profile than minimum jerk means stronger pointer acceleration.
            set(\.accelerationExponent, p.accelerationExponent + 0.9 * (m.peakToMean - sim.peakToMean))
            if clutching {
                p.strokeReach = clamp(p.strokeReach * damped((sim.meanClutches + 0.05) / (m.meanClutches + 0.05)), 80, 3000)
                if let measuredPause = m.clutchPauseMedian, let generatedPause = sim.clutchPauseMedian, generatedPause > 0 {
                    set(\.clutchPauseMedian, p.clutchPauseMedian * damped(measuredPause / generatedPause))
                }
            }
        }
        simFeatures = simulateFeatures(usable, profile: p, seed: seed &+ 1000)
        if simFeatures.count >= 3 { sim = MotionMetrics(simFeatures) }

        if m.idRange < 1.5 { notes.append(.littleVariety) }
        if m.fittsR2 < 0.1 { notes.append(.weakFitts(r2: m.fittsR2)) }  // per-movement R² of 0.1–0.4 is normal
        if !trials.contains(where: { $0.isLabeled }) { notes.append(.freeRecording) }
        var pinned = limits.filter { limit in
            let v = p[keyPath: limit.key]
            return abs(v - limit.range.lowerBound) < 1e-9 || abs(v - limit.range.upperBound) < 1e-9
        }.map { $0.name }
        if p.velocitySkew.lowerBound <= 0.45 + 1e-9 || p.velocitySkew.upperBound >= 1.35 - 1e-9 {
            pinned.append("velocitySkew")
        }
        if !pinned.isEmpty { notes.append(.parametersAtLimit(pinned)) }

        // Example pairs for drawing.
        let session = MotionSession(profile: p, seed: seed &+ 2000)
        let pairs = usable.prefix(6).map { trial -> (real: Trial, simulated: Trial) in
            (real: trial, simulated: simulate(trial, session: session))
        }

        var report = FitReport(profile: p, measured: m, simulated: sim, realFeatures: real,
                               simulatedFeatures: simFeatures, examplePairs: pairs, notes: notes)

        // With enough recordings, "mine" is generated from them. Compare that honestly:
        // every movement is imitated without its own recording.
        let library = MotionLibrary(trials: usable)
        if library.isUsable {
            let libSession = MotionSession(profile: p, seed: seed &+ 3000, library: library)
            var libTrials: [Trial] = []
            for (i, trial) in usable.enumerated() {
                libSession.library?.excludedSource = i
                libTrials.append(simulate(trial, session: libSession))
            }
            let libFeatures = libTrials.compactMap(TrialAnalyzer.features)
            if libFeatures.count >= 3 {
                report.library = LibraryComparison(
                    templates: library.templates.count,
                    simulated: MotionMetrics(libFeatures),
                    simulatedFeatures: libFeatures,
                    examplePairs: Array(zip(usable, libTrials).prefix(6)).map { (real: $0.0, simulated: $0.1) })
                report.notes.insert(.library(templates: library.templates.count), at: 0)
            }
        }
        return report
    }

    /// Generates the same movement (start, target, size) with the given session.
    public static func simulate(_ trial: Trial, session: MotionSession) -> Trial {
        var samples = [TrajectorySample(t: 0, position: trial.start)]
        samples += session.move(from: trial.start, to: trial.target, targetWidth: trial.width)
        let end = samples.last?.t ?? 0
        return Trial(samples: samples, start: trial.start, target: trial.target, width: trial.width,
                     pressTime: trial.isLabeled ? end + session.preClickDwell() : nil,
                     pressDuration: trial.isLabeled ? session.clickHold() : nil,
                     isLabeled: trial.isLabeled)
    }

    static func simulateFeatures(_ trials: [Trial], profile: HumanProfile, seed: UInt64, replicates: Int = 2) -> [TrialFeatures] {
        let session = MotionSession(profile: profile, seed: seed)
        var out: [TrialFeatures] = []
        for _ in 0..<replicates {
            for trial in trials {
                if let f = TrialAnalyzer.features(of: simulate(trial, session: session)) { out.append(f) }
            }
        }
        return out
    }

    private static func applyCurvature(_ p: inout HumanProfile, bias: Double, sinTerm: Double) {
        // Model: c = −bias·cos θ + 0.5·bias·handedness·sin θ.
        p.curvatureBias = clamp(bias, -0.15, 0.15)
        if abs(p.curvatureBias) > 0.004 {
            p.handedness = clamp(sinTerm / (0.5 * p.curvatureBias), -1, 1)
        }
    }

    private static func damped(_ ratio: Double) -> Double {
        guard ratio.isFinite, ratio > 0 else { return 1 }
        return clamp(ratio.squareRoot(), 0.6, 1.6)
    }

    private static func skewRange(center: Double, halfWidth: Double) -> ClosedRange<Double> {
        let lo = clamp(center - halfWidth, 0.45, 1.3)
        let hi = clamp(center + halfWidth, lo + 0.01, 1.35)
        return lo...hi
    }

    // MARK: Skew ↔ peak fraction

    /// Where the speed peak falls (fraction of duration) for a time-warp exponent k.
    static func peakFraction(forSkew k: Double) -> Double {
        let n = 400
        let h = 1.0 / Double(n)
        var best = -1.0
        var bestT = 0.5
        for i in 1..<n {
            let t = Double(i) * h
            let v = Submovement.minimumJerk(pow(t + h / 2, k)) - Submovement.minimumJerk(pow(max(0, t - h / 2), k))
            if v > best {
                best = v
                bestT = t
            }
        }
        return bestT
    }

    private static let skewTable: [(k: Double, fraction: Double)] = stride(from: 0.45, through: 1.35, by: 0.01).map {
        (k: $0, fraction: ProfileFitter.peakFraction(forSkew: $0))
    }

    static func skew(forPeakFraction f: Double) -> Double {
        var best = skewTable[0]
        for entry in skewTable where abs(entry.fraction - f) < abs(best.fraction - f) { best = entry }
        return best.k
    }
}

// MARK: - Free recordings

/// Splits a free recording (e.g. from `humanmouse record`) into separate movements at pauses.
/// Target and size are unknown, so the end point is taken as the target.
public enum MovementSegmenter {
    public static func trials(from samples: [TrajectorySample], assumedWidth: Double = 24, pause: Double = 0.12) -> [Trial] {
        var trials: [Trial] = []
        var current: [TrajectorySample] = []

        func flush() {
            defer { current.removeAll() }
            guard current.count >= 6, let first = current.first, let last = current.last else { return }
            let duration = last.t - first.t
            let distance = first.position.distance(to: last.position)
            guard distance >= 60, duration >= 0.1, duration <= 3 else { return }
            trials.append(Trial(samples: current, start: first.position, target: last.position,
                                width: assumedWidth, isLabeled: false))
        }

        for sample in samples {
            if let last = current.last, sample.t - last.t > pause {
                flush()
            }
            current.append(sample)
        }
        flush()
        return trials
    }
}

// MARK: - Small statistics helpers

enum Stats {
    static func mean(_ x: [Double]) -> Double {
        x.isEmpty ? 0 : x.reduce(0, +) / Double(x.count)
    }

    static func sd(_ x: [Double]) -> Double {
        guard x.count > 1 else { return 0 }
        let m = mean(x)
        return (x.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(x.count - 1)).squareRoot()
    }

    static func median(_ x: [Double]) -> Double? {
        guard !x.isEmpty else { return nil }
        let s = x.sorted()
        let mid = s.count / 2
        return s.count % 2 == 0 ? (s[mid - 1] + s[mid]) / 2 : s[mid]
    }

    static func linearRegression(x: [Double], y: [Double]) -> (intercept: Double, slope: Double, r2: Double) {
        let n = Double(min(x.count, y.count))
        guard n >= 2 else { return (mean(y), 0, 0) }
        let mx = mean(x), my = mean(y)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for (a, b) in zip(x, y) {
            sxy += (a - mx) * (b - my)
            sxx += (a - mx) * (a - mx)
            syy += (b - my) * (b - my)
        }
        guard sxx > 1e-12 else { return (my, 0, 0) }
        let slope = sxy / sxx
        let r2 = syy > 1e-12 ? (sxy * sxy) / (sxx * syy) : 0
        return (my - slope * mx, slope, r2)
    }
}

@inline(__always)
func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
    min(max(v, lo), hi)
}

// MARK: - Text report

public enum LearnReportFormatter {
    /// Rows of (label, yours, generated) for display in the CLI and the app.
    public static func rows(_ r: FitReport) -> [(label: String, real: String, simulated: String)] {
        func ms(_ v: Double) -> String { String(format: "%.0f ms", v * 1000) }
        func pct(_ v: Double) -> String { String(format: "%.1f%%", v * 100) }
        func f2(_ v: Double) -> String { String(format: "%.3f", v) }
        let m = r.measured, s = r.simulated
        let mt = Stats.mean(r.realFeatures.map { $0.movementTime })
        let smt = Stats.mean(r.simulatedFeatures.map { $0.movementTime })
        var rows: [(label: String, real: String, simulated: String)] = [
            ("Movements analysed", "\(m.trials)", "\(s.trials)"),
            ("Mean movement time", ms(mt), ms(smt)),
            ("Fitts: time per bit", ms(m.fittsB), ms(s.fittsB)),
            ("Fitts: base time", ms(m.fittsA), ms(s.fittsA)),
            ("Timing variability", f2(m.movementTimeSigma), f2(s.movementTimeSigma)),
            ("Speed peak at (of 1st stroke)", pct(m.peakFraction), pct(s.peakFraction)),
            ("Straightness", f2(m.straightness), f2(s.straightness)),
            ("Strokes per movement", String(format: "%.2f", m.speedPeaks), String(format: "%.2f", s.speedPeaks)),
            ("1st stroke ends short by", pct(-m.errorAlongMean), pct(-s.errorAlongMean)),
            ("1st stroke spread (along)", pct(m.errorAlongSD), pct(s.errorAlongSD)),
            ("1st stroke spread (sideways)", pct(m.errorAcrossSD), pct(s.errorAcrossSD)),
            ("Curvature spread", pct(m.curvatureResidualSD), pct(s.curvatureResidualSD)),
            ("Peak / mean speed", String(format: "%.2f", m.peakToMean), String(format: "%.2f", s.peakToMean)),
            ("Lifts per movement", String(format: "%.2f", m.meanClutches), String(format: "%.2f", s.meanClutches)),
            ("Mouse report rate", String(format: "%.0f Hz", m.reportRate), String(format: "%.0f Hz", s.reportRate)),
        ]
        if let d = m.dwellMedian, let sd = s.dwellMedian { rows.append(("Pause before click", ms(d), ms(sd))) }
        if let h = m.pressMedian, let sh = s.pressMedian { rows.append(("Click hold", ms(h), ms(sh))) }
        return rows
    }

    public static func table(_ r: FitReport) -> String {
        let lines = [("", "you", "generated")] + rows(r).map { ($0.label, $0.real, $0.simulated) }
        return lines.map { row in
            row.0.padding(toLength: 32, withPad: " ", startingAt: 0)
                + row.1.padding(toLength: 12, withPad: " ", startingAt: 0)
                + row.2
        }.joined(separator: "\n")
    }
}
