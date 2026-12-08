import Foundation
import XCTest
@testable import HumanMotion

final class WanderTests: XCTestCase {
    /// A laptop screen with a larger external display to its right, aligned at the top:
    /// below the laptop screen there is a dead zone that belongs to no display.
    private let displays = [CGRect(x: 0, y: 0, width: 1440, height: 900),
                            CGRect(x: 1440, y: 0, width: 2560, height: 1440)]

    private func run(_ options: WanderOptions, style: WanderPlanner.Style = .idle, steps: Int = 600,
                     seed: UInt64 = 1) -> (planner: WanderPlanner, actions: [(cursor: Vec2, action: WanderAction)]) {
        let planner = WanderPlanner(displays: displays, options: options, style: style)
        let session = MotionSession(profile: .standard, seed: seed)
        var cursor = Vec2(700, 450)
        var log: [(cursor: Vec2, action: WanderAction)] = []
        for _ in 0..<steps {
            for action in planner.nextStep(from: cursor, session: session) {
                log.append((cursor: cursor, action: action))
                switch action {
                case let .move(to: p, width: _), let .middleDrag(to: p, width: _): cursor = p
                default: break
                }
            }
        }
        return (planner, log)
    }

    private func target(_ a: WanderAction) -> Vec2? {
        switch a {
        case let .move(to: p, width: _), let .middleDrag(to: p, width: _): return p
        default: return nil
        }
    }

    func testTargetsUseEveryDisplayButNeverTheGapBetweenThem() {
        let (planner, log) = run(WanderOptions())
        let targets = log.compactMap { target($0.action) }
        XCTAssertTrue(targets.allSatisfy { planner.display(containing: $0) != nil }, "never in the dead zone")
        XCTAssertTrue(targets.contains { $0.x < 1440 }, "uses the laptop screen")
        XCTAssertTrue(targets.contains { $0.x >= 1440 }, "uses the external display")
        XCTAssertTrue(targets.contains { $0.y > 900 }, "uses the lower part of the larger display")
    }

    func testNoClicksOrExtrasUnlessEnabled() {
        let (_, log) = run(WanderOptions())
        for (_, action) in log {
            switch action {
            case .click, .middleDrag, .scroll: XCTFail("unexpected \(action)")
            default: break
            }
        }
    }

    func testClicksAreSafeAndRightClickMenusAreClosedFarAway() {
        let (planner, log) = run(WanderOptions(clicks: true), steps: 1500)
        var clicks = 0
        var rights = 0
        var cursor = Vec2(700, 450)
        var openMenu: Vec2?
        for (_, action) in log {
            switch action {
            case let .move(to: p, width: _): cursor = p
            case let .click(button):
                clicks += 1
                XCTAssertTrue(planner.isSafeToClick(cursor), "click near menu bar or Dock at \(cursor)")
                if let menu = openMenu {
                    XCTAssertEqual(button, .left, "a right-click is followed by a left click")
                    XCTAssertGreaterThanOrEqual(cursor.distance(to: menu), 450, "far from the open menu")
                    openMenu = nil
                }
                if button == .right {
                    rights += 1
                    openMenu = cursor
                }
            case .middleDrag, .scroll:
                XCTAssertNil(openMenu, "nothing else happens over an open menu")
            default: break
            }
        }
        XCTAssertGreaterThan(clicks, 100)
        XCTAssertGreaterThan(rights, 5)
        XCTAssertLessThan(Double(rights), Double(clicks) * 0.35, "mostly left clicks")
    }

    func testStayingInAnAreaGivesShorterPauses() {
        func medianPause(_ log: [(cursor: Vec2, action: WanderAction)]) -> Double {
            let pauses = log.compactMap { item -> Double? in
                if case let .pause(s) = item.action, s > 0.5 { return s } else { return nil }
            }
            return Stats.median(pauses) ?? 0
        }
        func medianStep(_ log: [(cursor: Vec2, action: WanderAction)]) -> Double {
            Stats.median(log.compactMap { item in target(item.action).map { $0.distance(to: item.cursor) } }) ?? 0
        }
        let free = run(WanderOptions()).actions
        let area = run(WanderOptions(stayInArea: true)).actions
        XCTAssertLessThan(medianPause(area), medianPause(free) * 0.6)
        XCTAssertLessThan(medianStep(area), 400)
    }

    func testMiddleDragAndScrollHappenWhenEnabled() {
        let (_, log) = run(WanderOptions(middleDrag: true, scroll: true))
        let drags = log.filter { if case .middleDrag = $0.action { return true } else { return false } }.count
        let scrolls = log.compactMap { item -> [ScrollTick]? in
            if case let .scroll(t) = item.action { return t } else { return nil }
        }
        XCTAssertGreaterThan(drags, 10)
        XCTAssertGreaterThan(scrolls.count, 10)
        for burst in scrolls {
            XCTAssertFalse(burst.isEmpty)
            XCTAssertTrue(burst.allSatisfy { abs($0.lines) == 1 && $0.delay > 0 && $0.delay < 1 })
        }
    }

    // MARK: Library coverage

    func testCoverageCountsByDistanceAndDirection() {
        let o = Vec2(500, 500)
        XCTAssertEqual(LibraryCoverage.cell(start: o, target: Vec2(800, 500))?.direction, 0, "right")
        XCTAssertEqual(LibraryCoverage.cell(start: o, target: Vec2(500, 800))?.direction, 2, "down (screen y grows downward)")
        XCTAssertEqual(LibraryCoverage.cell(start: o, target: Vec2(500, 200))?.direction, 6, "up")
        XCTAssertEqual(LibraryCoverage.cell(start: o, target: Vec2(200, 500))?.direction, 4, "left")
        XCTAssertEqual(LibraryCoverage.cell(start: o, target: Vec2(600, 500))?.band, 0)
        XCTAssertEqual(LibraryCoverage.cell(start: o, target: Vec2(1500, 500))?.band, 3)
        XCTAssertNil(LibraryCoverage.cell(start: o, target: Vec2(510, 500)), "too short to count")

        let trials = (0..<5).map { _ in Trial(samples: [], start: o, target: Vec2(800, 500), width: 20) }
        let coverage = LibraryCoverage(trials: trials)
        XCTAssertEqual(coverage.total, 5)
        XCTAssertEqual(coverage.count(start: o, target: Vec2(820, 510)), 5)
        XCTAssertLessThan(coverage.need(start: o, target: Vec2(200, 500), width: 20),
                          coverage.need(start: o, target: Vec2(800, 500), width: 20),
                          "an empty direction is needed more")
        XCTAssertLessThan(coverage.need(start: o, target: Vec2(800, 500), width: 60),
                          coverage.need(start: o, target: Vec2(800, 500), width: 20),
                          "an unused target size is needed more")
    }
}
