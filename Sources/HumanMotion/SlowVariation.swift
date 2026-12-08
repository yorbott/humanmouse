import Foundation

/// Tempo and precision that drift slowly over time, the way a person's pace and care
/// change with attention, mood and fatigue. The settings are the average; the actual
/// values wander around it over tens of seconds (an Ornstein–Uhlenbeck process in
/// log-space, so it never goes negative and is symmetric in "twice" and "half").
public struct SlowVariation: Sendable {
    /// Typical deviation of the tempo (log-scale): 0.12 ≈ ±12%.
    public var tempoSD: Double
    /// Time (s) over which the tempo changes noticeably.
    public var tempoTau: Double
    /// Typical deviation of the effective target size (log-scale): 0.35 ≈ ±40%.
    public var sizeSD: Double
    public var sizeTau: Double

    public private(set) var tempoLog = 0.0
    public private(set) var sizeLog = 0.0

    public init(tempoSD: Double = 0.12, tempoTau: Double = 45, sizeSD: Double = 0.35, sizeTau: Double = 90) {
        self.tempoSD = tempoSD
        self.tempoTau = tempoTau
        self.sizeSD = sizeSD
        self.sizeTau = sizeTau
    }

    /// Multiplier for the tempo (1 = the setting).
    public var tempo: Double { exp(tempoLog) }
    /// Multiplier for the target size (1 = the setting).
    public var size: Double { exp(sizeLog) }

    /// Starts at a random point of the drift, not always at the average.
    public mutating func randomize(rng: inout HumanRNG) {
        tempoLog = rng.gaussian(mean: 0, sd: tempoSD)
        sizeLog = rng.gaussian(mean: 0, sd: sizeSD)
    }

    /// Advances the drift by `dt` seconds (exact OU update, any step size).
    public mutating func advance(by dt: Double, rng: inout HumanRNG) {
        guard dt > 0 else { return }
        tempoLog = SlowVariation.step(tempoLog, dt: dt, tau: tempoTau, sd: tempoSD, rng: &rng)
        sizeLog = SlowVariation.step(sizeLog, dt: dt, tau: sizeTau, sd: sizeSD, rng: &rng)
    }

    private static func step(_ x: Double, dt: Double, tau: Double, sd: Double, rng: inout HumanRNG) -> Double {
        let decay = exp(-dt / max(tau, 0.1))
        let next = x * decay + sd * (1 - decay * decay).squareRoot() * rng.gaussian()
        return clamp(next, -3 * sd, 3 * sd)
    }
}
