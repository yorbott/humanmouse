import Foundation

/// Tempo and precision that drift slowly over time, the way a person's pace and care
/// change with attention, mood and fatigue. The settings are the average; the actual
/// values wander around it over tens of seconds (an Ornstein–Uhlenbeck process in
/// log-space, so it never goes negative and is symmetric in "twice" and "half").
///
/// How fast it changes varies too: a second, slower process speeds the drift up (restless
/// moments, quick shifts) or slows it down (long steady stretches). The range of tempo and
/// size stays the same; only the rate of change wanders.
public struct SlowVariation: Sendable {
    /// Typical deviation of the tempo (log-scale): 0.12 ≈ ±12%.
    public var tempoSD: Double
    /// Time (s) over which the tempo changes noticeably.
    public var tempoTau: Double
    /// Typical deviation of the effective target size (log-scale): 0.35 ≈ ±40%.
    public var sizeSD: Double
    public var sizeTau: Double
    /// How much the rate of change varies (log-scale): 0.7 ≈ from about half to twice as fast.
    public var paceSD: Double
    /// Time (s) over which the rate of change itself changes.
    public var paceTau: Double

    public private(set) var tempoLog = 0.0
    public private(set) var sizeLog = 0.0
    private var tempoPaceLog = 0.0
    private var sizePaceLog = 0.0

    public init(tempoSD: Double = 0.12, tempoTau: Double = 45, sizeSD: Double = 0.35, sizeTau: Double = 90,
                paceSD: Double = 0.7, paceTau: Double = 150) {
        self.tempoSD = tempoSD
        self.tempoTau = tempoTau
        self.sizeSD = sizeSD
        self.sizeTau = sizeTau
        self.paceSD = paceSD
        self.paceTau = paceTau
    }

    /// Current speed of the tempo drift relative to normal (1 = `tempoTau`).
    public var tempoPace: Double { exp(tempoPaceLog) }
    public var sizePace: Double { exp(sizePaceLog) }

    /// Multiplier for the tempo (1 = the setting).
    public var tempo: Double { exp(tempoLog) }
    /// Multiplier for the target size (1 = the setting).
    public var size: Double { exp(sizeLog) }

    /// Starts at a random point of the drift, not always at the average.
    public mutating func randomize(rng: inout HumanRNG) {
        tempoLog = rng.gaussian(mean: 0, sd: tempoSD)
        sizeLog = rng.gaussian(mean: 0, sd: sizeSD)
        tempoPaceLog = rng.gaussian(mean: 0, sd: paceSD)
        sizePaceLog = rng.gaussian(mean: 0, sd: paceSD)
    }

    /// Advances the drift by `dt` seconds, in steps of at most 2 s so the changing pace is followed.
    public mutating func advance(by dt: Double, rng: inout HumanRNG) {
        guard dt > 0 else { return }
        var remaining = dt
        while remaining > 1e-9 {
            let h = min(remaining, 2)
            remaining -= h
            tempoPaceLog = SlowVariation.step(tempoPaceLog, dt: h, tau: paceTau, sd: paceSD, rng: &rng)
            sizePaceLog = SlowVariation.step(sizePaceLog, dt: h, tau: paceTau, sd: paceSD, rng: &rng)
            // A faster pace means a shorter time constant: the value moves on more quickly,
            // but its spread around the average stays the same.
            tempoLog = SlowVariation.step(tempoLog, dt: h, tau: tempoTau / tempoPace, sd: tempoSD, rng: &rng)
            sizeLog = SlowVariation.step(sizeLog, dt: h, tau: sizeTau / sizePace, sd: sizeSD, rng: &rng)
        }
    }

    private static func step(_ x: Double, dt: Double, tau: Double, sd: Double, rng: inout HumanRNG) -> Double {
        let decay = exp(-dt / max(tau, 0.1))
        let next = x * decay + sd * (1 - decay * decay).squareRoot() * rng.gaussian()
        return clamp(next, -3 * sd, 3 * sd)
    }
}
