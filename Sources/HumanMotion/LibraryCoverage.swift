import Foundation

/// How well your saved movements cover the possible moves: counted per distance band and
/// direction, plus per target size. Used to show where the library is thin, and to place
/// calibration targets where examples are missing.
public struct LibraryCoverage: Sendable, Equatable {
    /// Distance bands in points: short, medium, long, very long.
    public static let bands: [(label: String, range: Range<Double>)] = [
        ("kort", 25..<200), ("middel", 200..<450), ("lang", 450..<800), ("heel lang", 800..<100_000),
    ]
    /// Eight directions, starting to the right and turning clockwise on screen (y down).
    public static let directionCount = 8
    public static let directionSymbols = ["→", "↘", "↓", "↙", "←", "↖", "↑", "↗"]
    /// The target sizes used by calibration.
    public static let widths: [Double] = [14, 20, 28, 40, 60]

    /// counts[band][direction]
    public private(set) var counts: [[Int]]
    public private(set) var widthCounts: [Int]

    public init(trials: [Trial] = []) {
        counts = Array(repeating: Array(repeating: 0, count: LibraryCoverage.directionCount),
                       count: LibraryCoverage.bands.count)
        widthCounts = Array(repeating: 0, count: LibraryCoverage.widths.count)
        for trial in trials { add(start: trial.start, target: trial.target, width: trial.width) }
    }

    public var total: Int { counts.reduce(0) { $0 + $1.reduce(0, +) } }

    public static func cell(start: Vec2, target: Vec2) -> (band: Int, direction: Int)? {
        let d = start.distance(to: target)
        guard let band = bands.firstIndex(where: { $0.range.contains(d) }) else { return nil }
        let step = 2 * Double.pi / Double(directionCount)
        var index = Int(((target - start).angle / step).rounded()) % directionCount
        if index < 0 { index += directionCount }
        return (band, index)
    }

    static func widthIndex(_ width: Double) -> Int {
        var best = 0
        for (i, w) in widths.enumerated() where abs(log(width / w)) < abs(log(width / widths[best])) { best = i }
        return best
    }

    public mutating func add(start: Vec2, target: Vec2, width: Double) {
        guard let c = LibraryCoverage.cell(start: start, target: target) else { return }
        counts[c.band][c.direction] += 1
        widthCounts[LibraryCoverage.widthIndex(width)] += 1
    }

    public func count(start: Vec2, target: Vec2) -> Int {
        guard let c = LibraryCoverage.cell(start: start, target: target) else { return Int.max }
        return counts[c.band][c.direction]
    }

    /// Lower is more needed: few examples for this move and this target size.
    public func need(start: Vec2, target: Vec2, width: Double) -> Double {
        guard let c = LibraryCoverage.cell(start: start, target: target) else { return Double.infinity }
        let cellCount = Double(counts[c.band][c.direction])
        let widthCount = Double(widthCounts[LibraryCoverage.widthIndex(width)])
        let meanWidthCount = Double(widthCounts.reduce(0, +)) / Double(widthCounts.count)
        return cellCount + 0.5 * (widthCount - meanWidthCount) / Double(LibraryCoverage.directionCount)
    }
}
