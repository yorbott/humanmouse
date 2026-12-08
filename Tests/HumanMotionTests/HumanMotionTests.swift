import XCTest
@testable import HumanMotion

final class HumanMotionTests: XCTestCase {
    func testDeterministicWithSeed() {
        let a = MotionSession(seed: 1234).move(from: Vec2(10, 10), to: Vec2(900, 400))
        let b = MotionSession(seed: 1234).move(from: Vec2(10, 10), to: Vec2(900, 400))
        XCTAssertEqual(a, b)
        let c = MotionSession(seed: 1235).move(from: Vec2(10, 10), to: Vec2(900, 400))
        XCTAssertNotEqual(a, c)
    }

    func testStartsAtCursorAndEndsOnTarget() {
        let origin = Vec2(100, 700)
        let target = Vec2(1200, 150)
        let width = 20.0
        var misses = 0
        for seed in 0..<300 {
            let samples = MotionSession(seed: UInt64(seed)).move(from: origin, to: target, targetWidth: width)
            XCTAssertFalse(samples.isEmpty)
            XCTAssertLessThan(samples[0].position.distance(to: origin), 2.0, "first sample jumps (seed \(seed))")
            if samples.last!.position.distance(to: target) > width / 2 + 1.5 { misses += 1 }
            XCTAssertTrue(samples.allSatisfy { $0.position.isFinite })
        }
        XCTAssertLessThan(misses, 6, "too many endpoints outside the target")
    }

    func testTimestampsIncreaseAndMatchPollingRate() {
        let session = MotionSession(seed: 7)
        let samples = session.move(from: .zero, to: Vec2(600, 0))
        var intervals: [Double] = []
        for i in 1..<samples.count {
            XCTAssertGreaterThan(samples[i].t, samples[i - 1].t)
            intervals.append(samples[i].t - samples[i - 1].t)
        }
        // Exclude the final (truncated) interval.
        let body = intervals.dropLast()
        let mean = body.reduce(0, +) / Double(body.count)
        XCTAssertEqual(mean, 1 / 125, accuracy: 0.0005)
    }

    func testFittsLawLongerMovesTakeLonger() {
        var rng = HumanRNG(seed: 99)
        func meanDuration(_ d: Double, _ w: Double) -> Double {
            var total = 0.0
            for _ in 0..<200 {
                total += TrajectoryPlanner.plan(from: .zero, to: Vec2(d, 0), targetWidth: w,
                                                profile: .standard, rng: &rng).duration
            }
            return total / 200
        }
        let short = meanDuration(80, 24)
        let long = meanDuration(1000, 24)
        let longBig = meanDuration(1000, 200)
        XCTAssertLessThan(short, long)
        XCTAssertLessThan(longBig, long, "bigger targets should be faster")
        XCTAssertGreaterThan(long, 0.45)
        XCTAssertLessThan(long, 1.6)
    }

    func testSubmovementPeakSpeedIsEarlyAndSmooth() {
        let sub = Submovement(start: 0, duration: 1, displacement: Vec2(500, 0), curvature: 0.05, skew: 0.88)
        var best = 0.0
        var bestT = 0.0
        var t = 0.001
        while t < 1 {
            let v = (sub.offset(at: t + 0.001) - sub.offset(at: t - 0.001)).length / 0.002
            if v > best { best = v; bestT = t }
            t += 0.001
        }
        XCTAssertLessThan(bestT, 0.5)
        XCTAssertGreaterThan(bestT, 0.3)
        XCTAssertEqual(sub.offset(at: 1).x, 500, accuracy: 1e-9)
        XCTAssertEqual(sub.offset(at: 1).y, 0, accuracy: 1e-9)
        XCTAssertGreaterThan(abs(sub.offset(at: 0.5).y), 1, "path should be curved")
    }

    func testPathsAreCurvedButNotWild() {
        var straightness: [Double] = []
        for seed in 0..<100 {
            let s = MotionSession(seed: UInt64(seed)).move(from: Vec2(0, 0), to: Vec2(800, 300), targetWidth: 30)
            straightness.append(TrajectoryStats(s).straightness)
        }
        let mean = straightness.reduce(0, +) / Double(straightness.count)
        XCTAssertGreaterThan(mean, 0.85)
        XCTAssertLessThan(mean, 0.999, "paths are suspiciously straight")
    }

    func testCorrectionsDependOnDifficulty() {
        var rng = HumanRNG(seed: 5)
        func corrected(_ d: Double, _ w: Double) -> Int {
            var n = 0
            for _ in 0..<200 {
                let plan = TrajectoryPlanner.plan(from: .zero, to: Vec2(d, 0), targetWidth: w,
                                                  profile: .standard, rng: &rng)
                if plan.submovements.count > 1 { n += 1 }
            }
            return n
        }
        XCTAssertGreaterThan(corrected(900, 10), 150, "small distant targets need corrections")
        XCTAssertLessThan(corrected(300, 120), 100, "big nearby targets are usually hit in one stroke")
    }

    func testHoverStaysPut() {
        let session = MotionSession(seed: 3)
        let samples = session.hover(at: Vec2(500, 500), duration: 1.0)
        let maxDev = samples.map { $0.position.distance(to: Vec2(500, 500)) }.max() ?? 0
        XCTAssertLessThan(maxDev, 3)
    }

    func testCursorIsPerfectlyStillAfterArriving() {
        let session = MotionSession(seed: 5)
        let move = session.move(from: Vec2(100, 100), to: Vec2(800, 400), targetWidth: 30)
        let end = move.last!.position
        // A short fade as the hand stops, then nothing: no tremor, no drift.
        let rest = session.hover(at: end, duration: 2)
        let settled = rest.filter { $0.t > 0.3 }.map { $0.position }
        XCTAssertFalse(settled.isEmpty)
        XCTAssertTrue(settled.allSatisfy { $0.distance(to: settled[0]) < 0.05 }, "no jiggle at rest")
        XCTAssertLessThan(rest[0].position.distance(to: end), 1, "no jump when the pause starts")
    }

    func testCSVRoundTrip() {
        let samples = MotionSession(seed: 11).move(from: .zero, to: Vec2(300, 200))
        let decoded = TrajectoryCSV.decode(TrajectoryCSV.encode(samples))
        XCTAssertEqual(decoded.count, samples.count)
        XCTAssertEqual(decoded.last!.position.x, samples.last!.position.x, accuracy: 0.001)
    }

    func testSVGRenders() {
        let samples = MotionSession(seed: 2).move(from: .zero, to: Vec2(300, 200))
        let svg = SVGRenderer.render([samples], target: Vec2(300, 200), targetWidth: 24)
        XCTAssertTrue(svg.hasPrefix("<svg"))
        XCTAssertTrue(svg.contains("polyline"))
    }
}
