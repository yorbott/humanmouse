#if os(macOS)
import Foundation
import XCTest
@testable import HumanMotion

final class ScreenWatchTests: XCTestCase {
    /// What macOS itself says is keeping the display awake on our behalf.
    private func ourAssertions() throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "assertions"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
            .filter { $0.contains(ScreenWatch.keepAwakeReason) }
    }

    func testKeepAwakeHoldsOffDisplaySleepUntilReleased() throws {
        XCTAssertEqual(try ourAssertions(), [])
        let token = ScreenWatch.keepAwake()
        let held = try ourAssertions()
        print("keep awake: \(held)")
        XCTAssertTrue(held.contains { $0.contains("DisplaySleep") }, "\(held)")
        ScreenWatch.allowRest(token)
        XCTAssertEqual(try ourAssertions(), [])
    }

    /// `caffeinate -d` asks for the same thing as a playing video.
    func testNoticesAnotherAppKeepingTheDisplayOn() throws {
        // Compared by process: something else may be keeping this Mac's display on already.
        let own = ScreenWatch.keepAwake()
        XCTAssertTrue(ScreenWatch.displayKeepers().contains(getpid()))
        ScreenWatch.allowRest(own)

        let video = Process()
        video.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        video.arguments = ["-d", "-t", "20"]
        try video.run()
        let pid = video.processIdentifier
        XCTAssertTrue(waitUntil { ScreenWatch.displayKeepers().contains(pid) })
        XCTAssertTrue(ScreenWatch.otherAppKeepsDisplayOn())
        print("display kept on by \(ScreenWatch.displayKeepers()), video is \(pid)")
        video.terminate()
        video.waitUntilExit()
        XCTAssertTrue(waitUntil { !ScreenWatch.displayKeepers().contains(pid) })
    }

    private func waitUntil(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if condition() { return true }
            usleep(50_000)
        }
        return condition()
    }

    /// The driver must recognise its own movements, or it would stop itself at once.
    func testOwnMovementsDoNotCountAsTheUser() throws {
        try XCTSkipUnless(MacMouseDriver.isTrusted(prompt: false), "needs Accessibility permission")
        let watch = try XCTUnwrap(HandWatch(grace: 0))
        let driver = MacMouseDriver()
        let start = driver.syncCursor()
        let session = MotionSession(profile: .standard, seed: 1)
        try driver.play(session.move(from: start, to: start + Vec2(120, 80)))
        try driver.play(session.hover(at: driver.cursor, duration: 0.5))
        print("own movements: pointer moved \(driver.cursor.distance(to: start)) pt")
        XCTAssertFalse(watch.handIsBack)
    }
}
#endif
