import Foundation
import XCTest
@testable import HumanMotion

final class WanderTests: XCTestCase {
    /// A laptop screen with a larger external display to its right, aligned at the top:
    /// below the laptop screen there is a dead zone that belongs to no display.
    private let displays = [CGRect(x: 0, y: 0, width: 1440, height: 900),
                            CGRect(x: 1440, y: 0, width: 2560, height: 1440)]

    private func run(_ options: WanderOptions, style: WanderPlanner.Style = .idle, steps: Int = 600,
                     seed: UInt64 = 1, profile: HumanProfile = .standard)
        -> (planner: WanderPlanner, actions: [(cursor: Vec2, action: WanderAction)]) {
        let planner = WanderPlanner(displays: displays, options: options, style: style)
        let session = MotionSession(profile: profile, seed: seed)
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

    func testMiddleDragStaysAwayFromMenuBarAndDock() {
        let (planner, log) = run(WanderOptions(middleDrag: true))
        var drags = 0
        for item in log {
            guard case let .middleDrag(to: p, width: _) = item.action else { continue }
            drags += 1
            XCTAssertTrue(planner.isSafeToClick(item.cursor), "pressed near menu bar or Dock at \(item.cursor)")
            XCTAssertTrue(planner.isSafeToClick(p), "released near menu bar or Dock at \(p)")
        }
        XCTAssertGreaterThan(drags, 10)
    }

    // MARK: Learned click and scroll habits

    func testHabitsAreCountedFromEvents() {
        var events: [InputEvent] = []
        var t = 0.0
        // 10 left clicks and 2 right clicks.
        for i in 0..<12 {
            events.append(InputEvent(t: t, kind: .down, button: i < 10 ? 0 : 1))
            events.append(InputEvent(t: t + 0.09, kind: .up, button: i < 10 ? 0 : 1))
            t += 3
        }
        // 4 bursts: each 3 notches down 0.04 s apart; the second also has a second flick
        // and the third ends with one notch back.
        for b in 0..<4 {
            t += 10
            for _ in 0..<3 { events.append(InputEvent(t: t, kind: .scroll, lines: -1)); t += 0.04 }
            if b == 1 {
                t += 0.6
                for _ in 0..<3 { events.append(InputEvent(t: t, kind: .scroll, lines: -1)); t += 0.04 }
            }
            if b == 2 { t += 0.5; events.append(InputEvent(t: t, kind: .scroll, lines: 1)) }
        }
        let habits = InputHabits.learn(events: events, movements: 40)
        XCTAssertEqual(habits.leftClicks, 10)
        XCTAssertEqual(habits.rightClicks, 2)
        XCTAssertEqual(habits.bursts, 4)
        XCTAssertEqual(habits.flicks, 6)
        XCTAssertEqual(habits.secondFlickBursts, 1)
        XCTAssertEqual(habits.backBursts, 1)
        XCTAssertEqual(habits.tickGapSum / Double(habits.tickGaps), 0.04, accuracy: 0.001)

        var profile = HumanProfile.standard
        habits.apply(to: &profile)
        XCTAssertEqual(profile.wanderClickChance, 0.3, accuracy: 1e-9)
        XCTAssertEqual(profile.wanderRightShare, 2.0 / 12, accuracy: 1e-9)
        XCTAssertEqual(profile.wanderScrollChance, 0.1, accuracy: 1e-9)
        XCTAssertEqual(profile.scrollDownShare, 5.0 / 6, accuracy: 1e-9)
        XCTAssertEqual(profile.scrollTickGap, 0.04, accuracy: 0.001)

        // Counts add up over recordings; too little data changes nothing.
        XCTAssertEqual((habits + habits).leftClicks, 20)
        var untouched = HumanProfile.standard
        InputHabits.learn(events: Array(events.prefix(4)), movements: 5).apply(to: &untouched)
        XCTAssertEqual(untouched, .standard)
    }

    func testPlannerFollowsLearnedHabits() {
        var never = HumanProfile.standard
        never.wanderClickChance = 0
        let quiet = run(WanderOptions(clicks: true), profile: never).actions
        XCTAssertFalse(quiet.contains { if case .click = $0.action { return true } else { return false } })

        var upward = HumanProfile.standard
        upward.wanderScrollChance = 0.5
        upward.scrollDownShare = 0
        upward.scrollBack = 0
        upward.scrollTicksPerFlick = 3
        let log = run(WanderOptions(scroll: true), profile: upward).actions
        let bursts = log.compactMap { item -> [ScrollTick]? in
            if case let .scroll(t) = item.action { return t } else { return nil }
        }
        XCTAssertGreaterThan(bursts.count, 150)
        XCTAssertTrue(bursts.allSatisfy { $0.allSatisfy { $0.lines == 1 } }, "only upwards")
        XCTAssertLessThan(Stats.median(bursts.map { Double($0.count) }) ?? 99, 6)
    }

    func testOlderRecordingsWithoutHabitsStillLoad() throws {
        let json = """
        {"format":"humanmouse-recording","version":1,"created":"2026-01-01T00:00:00Z","source":"oud","trials":[]}
        """
        let recording = try TrialRecording.decode(Data(json.utf8))
        XCTAssertNil(recording.habits)
        var habits = InputHabits()
        habits.leftClicks = 3
        let back = try TrialRecording.decode(TrialRecording(source: "nieuw", trials: [], habits: habits).encoded())
        XCTAssertEqual(back.habits, habits)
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
