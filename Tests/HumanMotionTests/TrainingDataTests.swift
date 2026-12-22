import Foundation
import XCTest
@testable import HumanMotion

final class TrainingDataTests: XCTestCase {
    private var root: URL!
    private var folder: URL { root.appendingPathComponent("training") }
    private var saved: URL { root.appendingPathComponent("movements.json") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("humanmouse-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func trial(_ x: Double) -> Trial {
        Trial(samples: [TrajectorySample(t: 0, position: Vec2(x, 0)), TrajectorySample(t: 0.1, position: Vec2(x + 0.1, 1.0 / 3))],
              start: Vec2(x, 0), target: Vec2(x + 100, 0), width: 24)
    }

    private func write(_ range: ClosedRange<Int>, to url: URL, created: Double = 0, habits: InputHabits? = nil) throws {
        try TrialRecording(source: "test", trials: range.map { trial(Double($0)) }, habits: habits,
                           created: Date(timeIntervalSince1970: created)).save(to: url)
    }

    private func collect(limit: Int = TrainingData.limit) -> TrainingData {
        TrainingData.collect(folder: folder, saved: saved, limit: limit)
    }

    private func starts(_ data: TrainingData) -> [Int] { data.trials.map { Int($0.start.x) }.sorted() }

    func testWithoutFilesOnlyTheSavedMovementsCount() throws {
        XCTAssertTrue(collect().trials.isEmpty)
        XCTAssertEqual(TrainingData.fingerprint(of: folder), "")
        try write(1...3, to: saved)
        try FileManager.default.removeItem(at: folder)
        XCTAssertEqual(starts(collect()), [1, 2, 3])
        XCTAssertEqual(TrainingData.fingerprint(of: folder), "")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func testFilesAndSavedMovementsAddUpWithoutDuplicates() throws {
        var habits = InputHabits()
        habits.movements = 10
        try write(1...4, to: folder.appendingPathComponent("a.json"), habits: habits)
        try write(3...6, to: folder.appendingPathComponent("b.JSON"))
        try write(1...7, to: saved)
        try write(1...4, to: folder.appendingPathComponent("copy of a.json"), habits: habits)
        let data = collect()
        XCTAssertEqual(starts(data), [1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(data.files.map { $0.movements }, [4, 4, 4])
        XCTAssertEqual(data.savedCount, 7)
        XCTAssertEqual(data.habits?.movements, 10, "the copy must not count its clicks again")
        XCTAssertEqual(data.leftOut, 0)
    }

    func testAboveTheLimitTheFolderAndTheNewestFilesGoFirst() throws {
        try write(1...4, to: folder.appendingPathComponent("z-old.json"), created: 100)
        try write(11...14, to: folder.appendingPathComponent("a-new.json"), created: 200)
        try write(21...24, to: saved, created: 300)
        XCTAssertEqual(starts(collect(limit: 10)), [1, 2, 3, 4, 11, 12, 13, 14, 23, 24])
        XCTAssertEqual(collect(limit: 10).leftOut, 2)
        XCTAssertEqual(starts(collect(limit: 6)), [3, 4, 11, 12, 13, 14])
    }

    func testProblemsAreReportedAndNothingIsChanged() throws {
        let broken = Data("{ not json".utf8)
        try broken.write(to: folder.appendingPathComponent("broken.json"))
        try broken.write(to: saved)
        try ProfileStore.save(.standard, to: folder.appendingPathComponent("profile.json"))
        try Data("hello".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        try write(1...2, to: folder.appendingPathComponent("ok.json"))
        let data = collect()
        XCTAssertEqual(starts(data), [1, 2])
        XCTAssertEqual(data.files.map { $0.name }, ["broken.json", "ok.json", "profile.json"])
        XCTAssertEqual(data.files.map { $0.problem }, [.unreadable, nil, .isProfile])
        XCTAssertTrue(data.savedUnreadable)
        XCTAssertEqual(try Data(contentsOf: saved), broken)
    }

    func testFingerprintFollowsTheFolder() throws {
        let a = folder.appendingPathComponent("a.json")
        try write(1...2, to: a)
        let one = TrainingData.fingerprint(of: folder)
        XCTAssertEqual(one, TrainingData.fingerprint(of: folder))
        try write(1...3, to: a)
        let changed = TrainingData.fingerprint(of: folder)
        XCTAssertNotEqual(one, changed)
        try write(5...6, to: folder.appendingPathComponent("b.json"))
        XCTAssertNotEqual(changed, TrainingData.fingerprint(of: folder))
    }
}
