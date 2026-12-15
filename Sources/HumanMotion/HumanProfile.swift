import Foundation

/// All tunable parameters of the motor model. Units: seconds, screen points, Hz.
///
/// The defaults are taken from the human-motor-control literature (Fitts 1954,
/// Flash & Hogan 1985, Meyer et al. 1988, Harris & Wolpert 1998) and tuned
/// against recordings of real mouse use.
public struct HumanProfile: Sendable, Codable, Equatable {
    // MARK: Timing (Fitts' law: MT = a + b·log2(D/W + 1))

    /// Fitts intercept (s): reaction/initiation overhead of a submovement.
    public var fittsA: Double = 0.07
    /// Fitts slope (s/bit): how much each "bit" of difficulty costs.
    public var fittsB: Double = 0.115
    /// Global tempo multiplier. 1.2 = 20% faster.
    public var speedFactor: Double = 1.0
    /// Trial-to-trial variability of movement time (log-normal sigma).
    public var durationSigma: Double = 0.13

    // MARK: Aiming error of the primary (ballistic) submovement

    /// Mean endpoint error along the movement axis, as a fraction of distance.
    /// Negative = people tend to undershoot slightly and then correct.
    public var aimBiasAlong: Double = -0.035
    /// SD of endpoint error along the axis, fraction of distance (signal-dependent noise).
    public var aimErrorAlong: Double = 0.05
    /// SD of endpoint error perpendicular to the axis, fraction of distance.
    public var aimErrorAcross: Double = 0.022
    /// Floor for endpoint SD in points, so short moves are not unrealistically perfect.
    public var minAimErrorSD: Double = 0.7

    // MARK: Corrective submovements

    /// Relative error of corrective submovements compared with the primary one.
    public var correctionErrorGain: Double = 1.4
    /// Corrections are executed slower than Fitts predicts for a fresh movement.
    public var correctionDurationScale: Double = 1.15
    public var minCorrectionDuration: Double = 0.075
    /// Maximum number of corrective submovements after the primary one.
    public var maxCorrections: Int = 4
    /// Landing within this fraction of the target width (as radius) counts as "on target".
    public var targetTolerance: Double = 0.3
    /// When the next submovement starts, as a fraction of the previous one's duration.
    /// < 1 overlaps (velocity never reaches zero), > 1 inserts a short pause.
    public var submovementOverlap: ClosedRange<Double> = 0.72...1.12

    // MARK: Path shape

    /// SD of path curvature (max lateral bulge as fraction of distance).
    public var curvatureSD: Double = 0.045
    /// Systematic arc caused by rotating the hand around the wrist/elbow.
    public var curvatureBias: Double = 0.035
    /// 1 = right-handed, -1 = left-handed (mirrors the systematic arc).
    public var handedness: Double = 1
    /// Time-warp exponent of the velocity profile. < 1 puts peak speed before
    /// the midpoint, giving the long deceleration tail of aimed movements.
    public var velocitySkew: ClosedRange<Double> = 0.80...0.95
    /// Fraction of a movement's shape variance that is carried by a stable, per-direction
    /// "motor program" shared across the session, instead of being redrawn every movement.
    /// 0 = fully independent per movement (as the model was); higher makes repeated moves
    /// toward the same relative target trace a more consistent path, like a real hand.
    public var motorConsistency: Double = 0

    // MARK: Pointer device

    /// Pointer-acceleration exponent γ: cursor speed ∝ hand speed^γ. macOS accelerates
    /// both mice and trackpads, which sharpens the speed peak and lengthens the slow tails.
    public var accelerationExponent: Double = 1.25
    /// Distance (pt) one stroke of the finger/hand can cover before it must be lifted and
    /// put back (clutching, typical for trackpads). 0 = never lift.
    public var strokeReach: Double = 0
    /// Stroke-to-stroke variability of that reach (log-normal sigma).
    public var strokeReachSigma: Double = 0.2
    /// How long the finger/mouse is lifted between strokes (s).
    public var clutchPauseMedian: Double = 0.1
    public var clutchPauseSigma: Double = 0.35

    // MARK: Neuromotor noise

    /// Physiological tremor amplitude (points) and frequency (Hz).
    public var tremorAmplitude: Double = 0.12
    public var tremorFrequency: Double = 9.5
    /// Slow postural drift: Ornstein–Uhlenbeck SD (points) and time constant (s).
    public var driftSD: Double = 0.3
    public var driftTau: Double = 0.4
    /// Signal-dependent noise: positional SD per unit of speed (points per point/s).
    public var speedNoise: Double = 0.0005

    // MARK: Sampling (how a physical mouse reports)

    /// Report rate in Hz. Office mice: 125, gaming mice: 500–1000, trackpads ~90–120.
    public var pollingRate: Double = 125
    /// SD of the report interval (s), USB polling is not perfectly regular.
    public var pollingJitter: Double = 0.0006
    /// Smallest cursor movement (points) an observer polling on change registers as a new
    /// report. A real sensor reports in whole device counts, so while the cursor moves less
    /// than this between ticks — at the slow start and end of a move — no change is seen and
    /// the gap grows, giving the right-skewed, irregular report intervals a real mouse shows.
    /// 0 keeps every rendered sample (the original behaviour).
    public var deviceUnit: Double = 0

    // MARK: Clicks

    public var clickHoldMedian: Double = 0.095
    public var clickHoldSigma: Double = 0.25
    public var preClickDwellMedian: Double = 0.14
    public var preClickDwellSigma: Double = 0.45
    public var doubleClickGapMedian: Double = 0.11
    public var doubleClickGapSigma: Double = 0.2
    /// Dragging with a button held is slower and more careful.
    public var dragSpeedFactor: Double = 0.8

    // MARK: Habits while wandering (learned from a free recording, see InputHabits)

    /// Chance of a click after a move (with clicks enabled).
    public var wanderClickChance: Double = 0.35
    /// Share of those clicks that are right-clicks.
    public var wanderRightShare: Double = 0.12
    /// Chance of a drag with the middle button instead of a plain move (when enabled).
    public var wanderMiddleChance: Double = 0.08
    /// Chance of scrolling after a move (when enabled).
    public var wanderScrollChance: Double = 0.12
    /// Typical number of wheel notches in one flick.
    public var scrollTicksPerFlick: Double = 6
    /// Typical time between notches within a flick (s).
    public var scrollTickGap: Double = 0.05
    /// Share of flicks that scroll down (negative lines).
    public var scrollDownShare: Double = 0.65
    /// Chance that a scroll burst has a second flick in the same direction.
    public var scrollSecondFlick: Double = 0.3
    /// Chance that a burst ends with a small correction back.
    public var scrollBack: Double = 0.15

    public init() {}

    /// Tolerant decoding: keys missing from older profile files keep their defaults,
    /// so a profile saved by an earlier version still loads.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws {
            if let v = try c.decodeIfPresent(T.self, forKey: key) { value = v }
        }
        try read(.fittsA, &fittsA)
        try read(.fittsB, &fittsB)
        try read(.speedFactor, &speedFactor)
        try read(.durationSigma, &durationSigma)
        try read(.aimBiasAlong, &aimBiasAlong)
        try read(.aimErrorAlong, &aimErrorAlong)
        try read(.aimErrorAcross, &aimErrorAcross)
        try read(.minAimErrorSD, &minAimErrorSD)
        try read(.correctionErrorGain, &correctionErrorGain)
        try read(.correctionDurationScale, &correctionDurationScale)
        try read(.minCorrectionDuration, &minCorrectionDuration)
        try read(.maxCorrections, &maxCorrections)
        try read(.targetTolerance, &targetTolerance)
        try read(.submovementOverlap, &submovementOverlap)
        try read(.curvatureSD, &curvatureSD)
        try read(.curvatureBias, &curvatureBias)
        try read(.handedness, &handedness)
        try read(.velocitySkew, &velocitySkew)
        try read(.motorConsistency, &motorConsistency)
        try read(.accelerationExponent, &accelerationExponent)
        try read(.strokeReach, &strokeReach)
        try read(.strokeReachSigma, &strokeReachSigma)
        try read(.clutchPauseMedian, &clutchPauseMedian)
        try read(.clutchPauseSigma, &clutchPauseSigma)
        try read(.tremorAmplitude, &tremorAmplitude)
        try read(.tremorFrequency, &tremorFrequency)
        try read(.driftSD, &driftSD)
        try read(.driftTau, &driftTau)
        try read(.speedNoise, &speedNoise)
        try read(.pollingRate, &pollingRate)
        try read(.pollingJitter, &pollingJitter)
        try read(.deviceUnit, &deviceUnit)
        try read(.clickHoldMedian, &clickHoldMedian)
        try read(.clickHoldSigma, &clickHoldSigma)
        try read(.preClickDwellMedian, &preClickDwellMedian)
        try read(.preClickDwellSigma, &preClickDwellSigma)
        try read(.doubleClickGapMedian, &doubleClickGapMedian)
        try read(.doubleClickGapSigma, &doubleClickGapSigma)
        try read(.dragSpeedFactor, &dragSpeedFactor)
        try read(.wanderClickChance, &wanderClickChance)
        try read(.wanderRightShare, &wanderRightShare)
        try read(.wanderMiddleChance, &wanderMiddleChance)
        try read(.wanderScrollChance, &wanderScrollChance)
        try read(.scrollTicksPerFlick, &scrollTicksPerFlick)
        try read(.scrollTickGap, &scrollTickGap)
        try read(.scrollDownShare, &scrollDownShare)
        try read(.scrollSecondFlick, &scrollSecondFlick)
        try read(.scrollBack, &scrollBack)
    }

    // MARK: Presets

    public static let standard = HumanProfile()

    /// Unhurried, casual use: slower, rounder paths, a bit sloppier.
    public static var relaxed: HumanProfile {
        var p = HumanProfile()
        p.fittsB = 0.15
        p.speedFactor = 0.85
        p.curvatureSD = 0.06
        p.aimErrorAlong = 0.06
        p.preClickDwellMedian = 0.22
        return p
    }

    /// Careful, precise work (e.g. design tools): more and finer corrections.
    public static var precise: HumanProfile {
        var p = HumanProfile()
        p.fittsB = 0.14
        p.aimErrorAlong = 0.04
        p.aimErrorAcross = 0.016
        p.targetTolerance = 0.18
        p.curvatureSD = 0.025
        return p
    }

    /// Fast, confident user with a high-rate mouse: overshoots more often.
    public static var fast: HumanProfile {
        var p = HumanProfile()
        p.fittsA = 0.05
        p.fittsB = 0.09
        p.aimBiasAlong = 0.01
        p.aimErrorAlong = 0.07
        p.pollingRate = 500
        p.pollingJitter = 0.0002
        p.preClickDwellMedian = 0.09
        return p
    }

    /// Built-in trackpad: lower report rate, stronger acceleration, long moves in several swipes.
    public static var trackpad: HumanProfile {
        var p = HumanProfile()
        p.pollingRate = 90
        p.accelerationExponent = 1.5
        p.strokeReach = 420
        p.fittsA = 0.12
        p.curvatureSD = 0.06
        p.preClickDwellMedian = 0.25
        return p
    }

    public static func named(_ name: String) -> HumanProfile? {
        switch name.lowercased() {
        case "standard", "default": return .standard
        case "relaxed": return .relaxed
        case "precise": return .precise
        case "fast": return .fast
        case "trackpad": return .trackpad
        default: return nil
        }
    }
}

// MARK: - Persistence

/// Saves and loads profiles as JSON. The personal profile ("mine") lives in
/// ~/Library/Application Support/humanmouse/profile.json.
public enum ProfileStore {
    public static var personalProfileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("humanmouse/profile.json")
    }

    public static func load(from url: URL) throws -> HumanProfile {
        try JSONDecoder().decode(HumanProfile.self, from: Data(contentsOf: url))
    }

    public static func save(_ profile: HumanProfile, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(profile).write(to: url, options: .atomic)
    }

    public static func loadPersonal() -> HumanProfile? {
        try? load(from: personalProfileURL)
    }

    public static func savePersonal(_ profile: HumanProfile) throws {
        try save(profile, to: personalProfileURL)
    }

    /// Your recorded movements, from which profile "mine" generates its movements.
    public static var personalRecordingURL: URL {
        personalProfileURL.deletingLastPathComponent().appendingPathComponent("movements.json")
    }

    public static func savePersonalRecording(_ recording: TrialRecording, to url: URL = personalRecordingURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try recording.save(to: url)
    }

    /// Adds movements to the saved ones (skipping any already saved) and keeps the most
    /// recent `limit`. Calibrating a few times therefore builds a richer library.
    ///
    /// When a saved file exists but cannot be read (damaged, or written by a newer version),
    /// this throws `RecordingError.savedUnreadable` and leaves the file untouched, instead
    /// of overwriting all your saved movements with only the new ones.
    @discardableResult
    public static func addToPersonalRecording(_ trials: [Trial], habits: InputHabits? = nil, source: String,
                                              limit: Int = 800, at url: URL = personalRecordingURL) throws -> TrialRecording {
        var saved: TrialRecording?
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                saved = try TrialRecording.load(from: url)
            } catch {
                throw RecordingError.savedUnreadable(path: url.path, reason: "\(error)")
            }
        }
        var all = saved?.trials ?? []
        for trial in trials where !all.contains(trial) { all.append(trial) }
        if all.count > limit { all.removeFirst(all.count - limit) }
        let merged = InputHabits.merge(saved?.habits, habits)
        let recording = TrialRecording(source: source, trials: all, habits: merged)
        try savePersonalRecording(recording, to: url)
        return recording
    }

    /// The library built from your saved movements, or nil if there are too few.
    public static func loadPersonalLibrary() -> MotionLibrary? {
        guard let recording = try? TrialRecording.load(from: personalRecordingURL) else { return nil }
        let library = MotionLibrary(trials: recording.trials)
        return library.isUsable ? library : nil
    }
}
