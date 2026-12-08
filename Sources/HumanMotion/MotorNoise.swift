import Foundation

/// Continuous neuromotor noise added on top of the intended path:
/// physiological tremor, slow postural drift and speed-dependent jitter.
///
/// The state persists between movements, so the cursor never "snaps" when a new
/// movement begins: the noise simply carries on, as it does in a real hand.
///
/// Tremor and drift only show while the hand moves. A real mouse reports nothing while
/// it rests on the desk (its sensor ignores sub-count motion), so a resting cursor stands
/// perfectly still instead of jiggling.
public struct MotorNoise: Sendable {
    private var drift = Vec2.zero
    private var jitterAcross = 0.0
    private var jitterAlong = 0.0
    private var tremorPhaseX: Double
    private var tremorPhaseY: Double
    private var tremorFreqX: Double
    private var tremorFreqY: Double
    /// 0 = hand at rest, 1 = moving: fades in fast and out over ~80 ms as the hand stops.
    private var motion = 0.0

    /// Offset currently applied to the intended position.
    public private(set) var offset = Vec2.zero

    public init(profile p: HumanProfile, rng: inout HumanRNG) {
        tremorPhaseX = rng.uniform(0...(2 * Double.pi))
        tremorPhaseY = rng.uniform(0...(2 * Double.pi))
        tremorFreqX = p.tremorFrequency * rng.uniform(0.9...1.1)
        tremorFreqY = p.tremorFrequency * rng.uniform(0.9...1.1)
    }

    /// Exact discretisation of an Ornstein–Uhlenbeck process with stationary SD `sd`.
    @inline(__always)
    private static func ou(_ x: Double, dt: Double, tau: Double, sd: Double, rng: inout HumanRNG) -> Double {
        let a = exp(-dt / tau)
        return x * a + sd * (1 - a * a).squareRoot() * rng.gaussian()
    }

    /// Advances the noise by `dt` seconds, given the intended velocity, and returns the new offset.
    public mutating func step(dt: Double, velocity: Vec2, profile p: HumanProfile, rng: inout HumanRNG) -> Vec2 {
        let dt = max(dt, 1e-5)
        let speed = velocity.length

        let moving = min(1, speed / 150)
        let rate = moving > motion ? 0.03 : 0.08
        motion += (moving - motion) * (1 - exp(-dt / rate))

        // Drift only advances while moving, so it is frozen (not jumping) when still.
        let driftDT = max(dt * motion, 1e-9)
        drift.x = MotorNoise.ou(drift.x, dt: driftDT, tau: p.driftTau, sd: p.driftSD, rng: &rng)
        drift.y = MotorNoise.ou(drift.y, dt: driftDT, tau: p.driftTau, sd: p.driftSD, rng: &rng)
        jitterAcross = MotorNoise.ou(jitterAcross, dt: dt, tau: 0.06, sd: 1, rng: &rng)
        jitterAlong = MotorNoise.ou(jitterAlong, dt: dt, tau: 0.05, sd: 1, rng: &rng)

        // Tremor: two slightly detuned oscillators whose frequency wanders.
        tremorFreqX += rng.gaussian(sd: 0.3 * dt.squareRoot())
        tremorFreqY += rng.gaussian(sd: 0.3 * dt.squareRoot())
        tremorFreqX = min(max(tremorFreqX, p.tremorFrequency * 0.8), p.tremorFrequency * 1.2)
        tremorFreqY = min(max(tremorFreqY, p.tremorFrequency * 0.8), p.tremorFrequency * 1.2)
        tremorPhaseX += 2 * Double.pi * tremorFreqX * dt
        tremorPhaseY += 2 * Double.pi * tremorFreqY * dt
        let tremor = Vec2(sin(tremorPhaseX), 0.8 * sin(tremorPhaseY)) * (p.tremorAmplitude * motion)

        // Signal-dependent noise: proportional to speed, so it vanishes as the hand stops.
        var jitter = Vec2.zero
        if speed > 1e-6 {
            let dir = velocity / speed
            let k = p.speedNoise * speed
            jitter = dir.perpendicular * (k * jitterAcross) + dir * (0.6 * k * jitterAlong)
        }

        offset = drift + tremor + jitter
        return offset
    }
}
