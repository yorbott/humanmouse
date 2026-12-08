import Foundation

/// A "virtual hand" that steers the cursor to the target with feedback, instead of drawing
/// a planned curve.
///
/// Model (after Todorov & Jordan's optimal feedback control of reaching):
/// - The hand is a point mass driven through a muscle filter (two first-order lags of
///   40 ms), so force builds up and fades smoothly. That gives bell-shaped speed profiles.
/// - The command comes from an optimal (LQR) controller: reach the target at the planned
///   time with as little effort as possible, then hold still.
/// - The first part of the movement is ballistic: it is planned with a slightly wrong
///   gain (too hard or too soft, like a sensitive mouse) and direction, and the brain does
///   not see the result yet.
/// - After that the controller sees the cursor with a visual delay (~90 ms) and corrects.
///   Overshoot and springing back, or a gentle curve that is straightened out, arise from
///   this by themselves.
/// - Motor noise grows with the size of the command (signal-dependent noise).
public enum FeedbackHand {
    public struct Settings: Sendable {
        /// Time the controller plans to reach the target (s).
        public var duration: Double
        /// Error in the strength of the ballistic phase (1 = exact, >1 overshoots).
        public var gain: Double
        /// Direction error of the ballistic phase (radians).
        public var rotation: Double
        /// Share of `duration` before visual feedback starts.
        public var feedbackFraction: Double
        /// Visual feedback delay (s).
        public var delay: Double
        /// Signal-dependent motor noise (SD as a fraction of the command).
        public var noise: Double
        /// Maximum extra time after `duration` to settle on the target (s).
        public var hold: Double
        /// Distance from the target (pt) that counts as arrived.
        public var tolerance: Double

        public init(duration: Double, gain: Double = 1, rotation: Double = 0, feedbackFraction: Double = 0.62,
                    delay: Double = 0.09, noise: Double = 0.06, hold: Double = 0.5, tolerance: Double = 1.5) {
            self.duration = duration
            self.gain = gain
            self.rotation = rotation
            self.feedbackFraction = feedbackFraction
            self.delay = delay
            self.noise = noise
            self.hold = hold
            self.tolerance = tolerance
        }
    }

    // MARK: Model

    static let dt = 0.005
    static let muscleTau = 0.04
    static let positionCost = 1.0
    static let velocityCost = 0.01
    static let effortCost = 1e-6
    private static let b = dt / muscleTau

    /// State (per axis): position, velocity, force, muscle activation. Row-major 4×4.
    private static let A: [Double] = [
        1, dt, 0, 0,
        0, 1, dt, 0,
        0, 0, 1 - dt / muscleTau, dt / muscleTau,
        0, 0, 0, 1 - dt / muscleTau,
    ]

    /// One backward Riccati step for the system with input matrix B = (0, 0, 0, b).
    private static func riccatiStep(_ S: [Double]) -> (gain: [Double], cost: [Double]) {
        // S·B is column 3 of S times b.
        var sb = [Double](repeating: 0, count: 4)
        for i in 0..<4 { sb[i] = S[i * 4 + 3] * b }
        let denominator = effortCost + b * sb[3]
        var gain = [Double](repeating: 0, count: 4)
        for j in 0..<4 {
            var sum = 0.0
            for k in 0..<4 { sum += sb[k] * A[k * 4 + j] }
            gain[j] = sum / denominator
        }
        // A − B·L only differs from A in row 3.
        var closed = A
        for j in 0..<4 { closed[12 + j] -= b * gain[j] }
        // Aᵀ · S · (A − B·L)
        var sc = [Double](repeating: 0, count: 16)
        for i in 0..<4 {
            for j in 0..<4 {
                var sum = 0.0
                for k in 0..<4 { sum += S[i * 4 + k] * closed[k * 4 + j] }
                sc[i * 4 + j] = sum
            }
        }
        var next = [Double](repeating: 0, count: 16)
        for i in 0..<4 {
            for j in 0..<4 {
                var sum = 0.0
                for k in 0..<4 { sum += A[k * 4 + i] * sc[k * 4 + j] }
                next[i * 4 + j] = sum
            }
        }
        return (gain, next)
    }

    private static func addHoldCost(_ S: inout [Double]) {
        S[0] += positionCost
        S[5] += velocityCost
    }

    /// Steady-state controller for holding still on the target, and its cost-to-go.
    private static let hold: (gain: [Double], cost: [Double]) = {
        var S = [Double](repeating: 0, count: 16)
        addHoldCost(&S)
        var gain = [Double](repeating: 0, count: 4)
        for _ in 0..<3000 {
            let step = riccatiStep(S)
            gain = step.gain
            S = step.cost
            addHoldCost(&S)
        }
        return (gain, S)
    }()

    /// Time-varying gains for a movement of `steps` steps that ends in the hold controller.
    private static func movementGains(steps: Int) -> [[Double]] {
        var gains = [[Double]](repeating: [], count: steps)
        var S = hold.cost
        var t = steps - 1
        while t >= 0 {
            let step = riccatiStep(S)
            gains[t] = step.gain
            S = step.cost
            t -= 1
        }
        return gains
    }

    private static func advance(_ x: [Double], _ u: Double) -> [Double] {
        [
            x[0] + dt * x[1],
            x[1] + dt * x[2],
            x[2] + dt * (x[3] - x[2]) / muscleTau,
            x[3] + dt * (u - x[3]) / muscleTau,
        ]
    }

    // MARK: Simulation

    /// The path of the hand from `start` to `target`, sampled every 5 ms.
    public static func path(from start: Vec2, to target: Vec2, settings: Settings, rng: inout HumanRNG) -> DensePath {
        let steps = max(8, Int((settings.duration / dt).rounded()))
        let holdSteps = max(4, Int((settings.hold / dt).rounded()))
        let gains = movementGains(steps: steps)
        let delaySteps = max(1, Int((settings.delay / dt).rounded()))
        let feedbackStart = settings.feedbackFraction * Double(steps) * dt

        // Per-axis state relative to the target: the controller drives it to zero.
        let offset = start - target
        var state = [[offset.x, 0, 0, 0], [offset.y, 0, 0, 0]]
        var estimate = state
        var stateHistory: [[[Double]]] = []
        var commandHistory: [[Double]] = []
        stateHistory.reserveCapacity(steps + holdSteps)
        commandHistory.reserveCapacity(steps + holdSteps)

        var times = [0.0]
        var points = [start]
        var settled = 0

        for step in 0..<(steps + holdSteps) {
            let t = Double(step) * dt
            let gain = step < steps ? gains[step] : hold.gain
            let command = (0..<2).map { axis -> Double in
                var u = 0.0
                for j in 0..<4 { u -= gain[j] * estimate[axis][j] }
                return u
            }

            // The ballistic part is executed with the planning errors; once feedback starts
            // they fade out over 50 ms, as later corrections are made with fresh information.
            let w = clamp((t - feedbackStart) / 0.05, 0, 1)
            let g = settings.gain + (1 - settings.gain) * w
            let angle = settings.rotation * (1 - w)
            let c = cos(angle), s = sin(angle)
            let noisy = command.map { $0 + rng.gaussian(mean: 0, sd: settings.noise * abs($0)) }
            let applied = [g * (c * noisy[0] - s * noisy[1]), g * (s * noisy[0] + c * noisy[1])]

            stateHistory.append(state)
            commandHistory.append(command)
            state = [advance(state[0], applied[0]), advance(state[1], applied[1])]

            // Internal model: predicts the result of its own (error-free) commands.
            estimate = [advance(estimate[0], command[0]), advance(estimate[1], command[1])]
            if t >= feedbackStart && stateHistory.count >= delaySteps {
                // Sees where the hand was `delay` ago and predicts forward from there.
                let from = stateHistory.count - delaySteps
                var e = stateHistory[from]
                for i in from..<commandHistory.count {
                    e = [advance(e[0], commandHistory[i][0]), advance(e[1], commandHistory[i][1])]
                }
                estimate = e
            }

            let position = target + Vec2(state[0][0], state[1][0])
            guard position.isFinite else { break }
            times.append(Double(step + 1) * dt)
            points.append(position)

            // After the planned time, stop once the hand has come to rest on the target.
            if step >= steps {
                let error = Vec2(state[0][0], state[1][0]).length
                let speed = Vec2(state[0][1], state[1][1]).length
                settled = (error < settings.tolerance && speed < 25) ? settled + 1 : 0
                if settled >= 8 { break }
            }
        }
        return DensePath(times: times, points: points)
    }

    /// Settings for one movement, with the planning errors drawn from the profile.
    public static func settings(distance: Double, width: Double, duration: Double,
                                profile p: HumanProfile, rng: inout HumanRNG) -> Settings {
        let alongSD = clamp(p.aimErrorAlong, 0.04, 0.2)
        let bias = clamp(p.aimBiasAlong, -0.15, 0.1)
        let acrossSD = clamp(p.aimErrorAcross, 0.01, 0.08)
        return Settings(
            duration: max(0.12, duration),
            gain: clamp(rng.logNormal(median: 1 + bias, sigma: alongSD), 0.6, 1.5),
            rotation: clamp(rng.gaussian(mean: 0, sd: acrossSD), -0.2, 0.2),
            feedbackFraction: clamp(rng.gaussian(mean: 0.62, sd: 0.06), 0.45, 0.8),
            delay: clamp(rng.gaussian(mean: 0.09, sd: 0.01), 0.06, 0.12),
            noise: 0.06,
            hold: 0.5,
            tolerance: clamp(width * 0.15, 0.8, 3))
    }
}
