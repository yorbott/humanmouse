import XCTest
@testable import HumanMotion

final class OrganicMotionTests: XCTestCase {
    private func maxAlong(_ path: DensePath, from start: Vec2, to target: Vec2) -> Double {
        let d = start.distance(to: target)
        let dir = (target - start) / d
        return path.points.map { ($0 - start).dot(dir) }.max() ?? 0
    }

    private func maxAcross(_ path: DensePath, from start: Vec2, to target: Vec2) -> Double {
        let dir = (target - start).normalized
        return path.points.map { abs(($0 - start).dot(dir.perpendicular)) }.max() ?? 0
    }

    // MARK: Feedback hand

    func testHandReachesTargetWithBellShapedSpeed() {
        var rng = HumanRNG(seed: 1)
        let start = Vec2(100, 100), target = Vec2(700, 300)
        let path = FeedbackHand.path(from: start, to: target, settings: .init(duration: 0.45), rng: &rng)
        XCTAssertTrue(path.points.allSatisfy { $0.isFinite })
        XCTAssertEqual(path.start, start)
        XCTAssertLessThan(path.end.distance(to: target), 2.5)
        XCTAssertLessThan(path.duration, 0.45 + 0.5 + 0.01)

        // Speed starts and ends near zero and peaks in between.
        let speeds = stride(from: 0.0, through: path.duration, by: 0.01).map { path.velocity(at: $0).length }
        let peakIndex = speeds.indices.max { speeds[$0] < speeds[$1] }!
        let peakTime = Double(peakIndex) * 0.01
        XCTAssertGreaterThan(peakTime, 0.12)
        XCTAssertLessThan(peakTime, 0.35)
        XCTAssertLessThan(speeds[0], speeds[peakIndex] * 0.2)
    }

    func testTooStrongBallisticPhaseOvershootsAndSpringsBack() {
        var rng = HumanRNG(seed: 2)
        let start = Vec2(0, 0), target = Vec2(600, 0)
        var settings = FeedbackHand.Settings(duration: 0.45, gain: 1.35)
        settings.noise = 0
        let path = FeedbackHand.path(from: start, to: target, settings: settings, rng: &rng)
        XCTAssertGreaterThan(maxAlong(path, from: start, to: target), 600 + 15, "should overshoot")
        XCTAssertLessThan(path.end.distance(to: target), 2.5, "and come back")
    }

    func testDirectionErrorGivesOneGentleCurveThatIsCorrected() {
        var rng = HumanRNG(seed: 3)
        let start = Vec2(0, 0), target = Vec2(600, 0)
        var settings = FeedbackHand.Settings(duration: 0.45, rotation: 0.08)
        settings.noise = 0
        let path = FeedbackHand.path(from: start, to: target, settings: settings, rng: &rng)
        let across = maxAcross(path, from: start, to: target)
        XCTAssertGreaterThan(across, 10)
        XCTAssertLessThan(across, 80)
        XCTAssertLessThan(path.end.distance(to: target), 2.5)
    }

    func testHandIsStableForShortAndLongMoves() {
        var rng = HumanRNG(seed: 4)
        for (d, duration) in [(12.0, 0.15), (60, 0.25), (1600, 0.8)] {
            let target = Vec2(d, 0)
            let settings = FeedbackHand.settings(distance: d, width: 20, duration: duration, profile: .standard, rng: &rng)
            let path = FeedbackHand.path(from: .zero, to: target, settings: settings, rng: &rng)
            XCTAssertTrue(path.points.allSatisfy { $0.isFinite })
            XCTAssertLessThan(path.end.distance(to: target), 4, "distance \(d)")
        }
    }

    // MARK: Library

    /// Recorded-looking trials: generated with the parametric model at a 125 Hz rate.
    private func trials(count: Int, seed: UInt64) -> [Trial] {
        var rng = HumanRNG(seed: seed)
        let session = MotionSession(profile: .standard, seed: seed &+ 1)
        var out: [Trial] = []
        var position = Vec2(700, 450)
        for i in 0..<count {
            let target = Vec2(rng.uniform(60...1340), rng.uniform(60...840))
            let width = [16.0, 24, 40, 64][i % 4]
            let trial = ProfileFitter.simulate(Trial(samples: [], start: position, target: target, width: width),
                                               session: session)
            out.append(trial)
            position = trial.samples.last?.position ?? target
        }
        return out
    }

    func testTemplatesAreCutToTheMovement() throws {
        let trial = trials(count: 1, seed: 5)[0]
        let template = try XCTUnwrap(MotionTemplate(trial: trial, source: 0))
        XCTAssertEqual(template.shape[0], .zero)
        XCTAssertEqual(template.times[0], 0)
        XCTAssertEqual(template.shape.last!.x, 1, accuracy: 0.1)
        XCTAssertGreaterThan(template.duration, 0.1)
    }

    func testLibrarySynthesisLandsOnTheTarget() throws {
        var library = MotionLibrary(trials: trials(count: 40, seed: 6))
        XCTAssertTrue(library.isUsable)
        var rng = HumanRNG(seed: 7)
        var landed = 0
        var made = 0
        for _ in 0..<30 {
            let start = Vec2(rng.uniform(100...1300), rng.uniform(100...800))
            let target = Vec2(rng.uniform(100...1300), rng.uniform(100...800))
            guard start.distance(to: target) > 80 else { continue }
            guard let path = library.synthesize(from: start, to: target, width: 30, rng: &rng) else { continue }
            made += 1
            XCTAssertEqual(path.start, start)
            XCTAssertTrue(path.points.allSatisfy { $0.isFinite })
            XCTAssertGreaterThan(path.duration, 0.05)
            if path.end.distance(to: target) <= 30 * 0.6 + 0.5 { landed += 1 }
        }
        XCTAssertGreaterThan(made, 15)
        XCTAssertEqual(landed, made, "every movement ends within the target")
    }

    func testExcludedRecordingIsNeverUsed() {
        let one = Array(trials(count: 1, seed: 8))
        var library = MotionLibrary(trials: one)
        let template = library.templates[0]
        var rng = HumanRNG(seed: 9)
        let target = Vec2(100 + template.distance, 100)
        XCTAssertNotNil(library.synthesize(from: Vec2(100, 100), to: target, width: template.width, rng: &rng))
        library.excludedSource = 0
        XCTAssertNil(library.synthesize(from: Vec2(100, 100), to: target, width: template.width, rng: &rng))
    }

    func testSessionWithLibraryIsDeterministicAndArrives() {
        let library = MotionLibrary(trials: trials(count: 40, seed: 10))
        func run() -> [TrajectorySample] {
            let session = MotionSession(profile: .standard, seed: 11, library: library)
            var all: [TrajectorySample] = []
            var cursor = Vec2(200, 200)
            for target in [Vec2(900, 500), Vec2(250, 700), Vec2(1250, 150), Vec2(3000, 2000)] {
                let samples = session.move(from: cursor, to: target, targetWidth: 30)
                XCTAssertFalse(samples.isEmpty)
                XCTAssertLessThan(samples.last!.position.distance(to: target), 30, "target \(target)")
                cursor = samples.last!.position
                all += samples
            }
            return all
        }
        XCTAssertEqual(run(), run())
    }

    func testFitReportComparesWithLibrary() throws {
        let report = try ProfileFitter.fit(trials(count: 40, seed: 12))
        let library = try XCTUnwrap(report.library)
        XCTAssertGreaterThanOrEqual(library.templates, MotionLibrary.minimumTemplates)
        XCTAssertFalse(library.examplePairs.isEmpty)
        let shown = library.applied(to: report)
        let mt = Stats.mean(shown.realFeatures.map { $0.movementTime })
        let simMT = Stats.mean(shown.simulatedFeatures.map { $0.movementTime })
        XCTAssertEqual(simMT, mt, accuracy: mt * 0.3)
    }

    func testRecordingKeepsTrialsExactly() throws {
        let some = trials(count: 3, seed: 13)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hm-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try TrialRecording(source: "a", trials: some).save(to: url)
        let back = try TrialRecording.load(from: url)
        XCTAssertEqual(back.trials, some)
    }

    // MARK: Slow variation

    func testSlowVariationDriftsSlowlyAndStaysBounded() {
        var rng = HumanRNG(seed: 20)
        var v = SlowVariation(paceSD: 0)  // constant pace: checked separately below
        var tempos: [Double] = []
        var biggestJump = 0.0
        for _ in 0..<3000 {
            let before = v.tempo
            v.advance(by: 1, rng: &rng)
            biggestJump = max(biggestJump, abs(log(v.tempo / before)))
            tempos.append(v.tempo)
        }
        let logs = tempos.map { log($0) }
        XCTAssertEqual(Stats.mean(logs), 0, accuracy: 0.05)
        XCTAssertEqual(Stats.sd(logs), 0.12, accuracy: 0.04)
        XCTAssertLessThan(biggestJump, 0.15, "one second changes the tempo only a little")
        XCTAssertTrue(tempos.allSatisfy { $0 > 0.6 && $0 < 1.5 })
    }

    func testSessionAppliesSlowVariation() {
        let session = MotionSession(profile: .standard, seed: 21)
        session.enableSlowVariation(SlowVariation(tempoSD: 0.3, tempoTau: 5))
        var cursor = Vec2(100, 100)
        var durations: [Double] = []
        for i in 0..<40 {
            let target = i % 2 == 0 ? Vec2(900, 500) : Vec2(100, 100)
            let samples = session.move(from: cursor, to: target, targetWidth: 30)
            durations.append(samples.last!.t)
            cursor = samples.last!.position
            _ = session.hover(at: cursor, duration: 2)
        }
        XCTAssertGreaterThan(session.clock, 80)
        XCTAssertEqual(session.profile.speedFactor, 1, "the setting itself is not changed")
        // The same movement takes clearly different times as the tempo drifts.
        XCTAssertGreaterThan(durations.max()! / durations.min()!, 1.4)
    }

    func testPaceOfChangeVariesItself() {
        var rng = HumanRNG(seed: 22)
        var v = SlowVariation()
        var paces: [Double] = []
        for _ in 0..<4000 {
            v.advance(by: 1, rng: &rng)
            paces.append(v.tempoPace)
        }
        XCTAssertLessThan(paces.min()!, 0.6, "sometimes it changes slowly")
        XCTAssertGreaterThan(paces.max()!, 1.6, "and sometimes quickly")
        // The range of the tempo itself stays the same.
        XCTAssertTrue(v.tempo > 0.6 && v.tempo < 1.5)
    }

    func testTempoSpreadPerMovement() {
        func durations(_ sd: Double) -> [Double] {
            let session = MotionSession(profile: .standard, seed: 50)
            session.moveTempoSD = sd
            return (0..<40).map { _ in session.move(from: Vec2(100, 100), to: Vec2(800, 400), targetWidth: 30).last!.t }
        }
        let steady = durations(0), spread = durations(0.35)
        XCTAssertGreaterThan(Stats.sd(spread.map { log($0) }), Stats.sd(steady.map { log($0) }) * 1.4)
    }

    func testRecentlyUsedRecordingsAreAvoided() {
        // Several recordings fit the same move equally well: they should take turns.
        var library = MotionLibrary(trials: trials(count: 60, seed: 40))
        var rng = HumanRNG(seed: 41)
        var picks: [Int] = []
        for _ in 0..<12 {
            _ = library.synthesize(from: Vec2(200, 400), to: Vec2(900, 450), width: 30, rng: &rng)
            picks.append(library.recentlyUsed.last!)
        }
        var repeatsInARow = 0
        for i in 1..<picks.count where picks[i] == picks[i - 1] { repeatsInARow += 1 }
        XCTAssertLessThanOrEqual(repeatsInARow, 1)
        XCTAssertGreaterThanOrEqual(Set(picks).count, 4, "uses several recordings, not one")
    }
}
