#if os(macOS)
import CoreGraphics
import XCTest
@testable import HumanMotion

final class ScrollReverserTests: XCTestCase {
    private struct Deltas: Equatable {
        var line: Int64
        var point: Int64
        var fixed: Double

        init(_ event: CGEvent) {
            line = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            point = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
            fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        }
    }

    private func wheelEvent(lines: Int32) throws -> CGEvent {
        try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                              wheel1: lines, wheel2: 0, wheel3: 0))
    }

    private func assertInverts(_ event: CGEvent, line: UInt = #line) {
        let before = Deltas(event)
        ScrollReverser.invert(event)
        let after = Deltas(event)
        print("invert: \(before) -> \(after)")
        XCTAssertNotEqual(before.fixed, 0, line: line)
        XCTAssertEqual(after.line, -before.line, line: line)
        XCTAssertEqual(after.point, -before.point, line: line)
        XCTAssertEqual(after.fixed, -before.fixed, accuracy: 0.001, line: line)
    }

    func testInvertFlipsEveryRepresentation() throws {
        assertInverts(try wheelEvent(lines: 3))
        assertInverts(try wheelEvent(lines: -3))
    }

    /// A real wheel accelerates: one slow notch is a whole line but a small fixed-point delta.
    func testInvertKeepsAcceleratedMagnitude() throws {
        let event = try wheelEvent(lines: 1)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 1)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0.1)
        assertInverts(event)
    }

    /// Every scroll on the Mac waits for this, so it must stay far below one frame (8 ms at 120 Hz).
    func testInvertIsFast() throws {
        let event = try wheelEvent(lines: 1)
        let rounds = 10_000
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<rounds { ScrollReverser.invert(event) }
        let microseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(rounds) / 1000
        print("invert: \(microseconds) microseconds per event")
        XCTAssertLessThan(microseconds, 100)
    }

    /// Why invert() reads all fields first: writing the line delta rewrites the other two.
    func testSettingLineDeltaRewritesTheOtherDeltas() throws {
        let event = try wheelEvent(lines: 3)
        let before = Deltas(event)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -3)
        let after = Deltas(event)
        print("line delta only: \(before) -> \(after)")
        XCTAssertLessThan(after.point, 0)
        XCTAssertLessThan(after.fixed, 0)
    }
}
#endif
