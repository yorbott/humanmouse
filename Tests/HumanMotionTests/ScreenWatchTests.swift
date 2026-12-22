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
}
#endif
