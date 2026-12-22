import XCTest
@testable import HumanMotion

final class PointerRulesTests: XCTestCase {
    /// How many of the samples would really be sent, as MacMouseDriver.play does it.
    private func sent(_ samples: [TrajectorySample], from start: Vec2, scale: Double) -> (count: Int, end: Vec2) {
        var last = start
        var count = 0
        for s in samples where isVisibleStep(from: last, to: s.position, scale: scale) {
            last = s.position
            count += 1
        }
        return (count, last)
    }

    func testARestingHandSendsNothing() {
        let session = MotionSession(profile: .standard, seed: 3)
        let start = Vec2(500.5, 400.5)  // right on a pixel edge
        for scale in [1.0, 2.0] {
            let rest = session.hover(at: start, duration: 60)
            XCTAssertGreaterThan(rest.count, 6000)
            XCTAssertLessThan(sent(rest, from: start, scale: scale).count, 20)
        }
    }

    func testAMovementStillArrives() {
        let session = MotionSession(profile: .standard, seed: 4)
        let start = Vec2(100, 100)
        let samples = session.move(from: start, to: Vec2(900, 500), targetWidth: 24)
        let result = sent(samples, from: start, scale: 1)
        XCTAssertGreaterThan(result.count, samples.count / 3)
        XCTAssertLessThan(result.end.distance(to: samples.last!.position), 0.75)
    }

    func testASlowHandIsNoticedButATwitchIsNot() {
        var slow = HandDetector()
        for i in 0..<10 { slow.moved(by: 1, at: Double(i) * 0.02) }
        XCTAssertTrue(slow.isBack)
        var twitch = HandDetector()
        for i in 0..<10 { twitch.moved(by: 1, at: Double(i) * 0.6) }
        XCTAssertFalse(twitch.isBack)
    }
}
