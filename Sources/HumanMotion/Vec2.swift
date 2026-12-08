import Foundation

/// A 2D vector in screen points (macOS global coordinates: origin top-left, y grows downward).
public struct Vec2: Equatable, Hashable, Sendable, Codable, CustomStringConvertible {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = Vec2(0, 0)

    public var length: Double { (x * x + y * y).squareRoot() }

    public var normalized: Vec2 {
        let l = length
        return l > 0 ? Vec2(x / l, y / l) : .zero
    }

    /// Rotated 90° (in screen coordinates: clockwise).
    public var perpendicular: Vec2 { Vec2(-y, x) }

    public var angle: Double { atan2(y, x) }

    public func dot(_ o: Vec2) -> Double { x * o.x + y * o.y }

    public func distance(to o: Vec2) -> Double { (self - o).length }

    public var isFinite: Bool { x.isFinite && y.isFinite }

    public var description: String { String(format: "(%.2f, %.2f)", x, y) }

    public static func + (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x + b.x, a.y + b.y) }
    public static func - (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x - b.x, a.y - b.y) }
    public static prefix func - (a: Vec2) -> Vec2 { Vec2(-a.x, -a.y) }
    public static func * (a: Vec2, s: Double) -> Vec2 { Vec2(a.x * s, a.y * s) }
    public static func * (s: Double, a: Vec2) -> Vec2 { Vec2(a.x * s, a.y * s) }
    public static func / (a: Vec2, s: Double) -> Vec2 { Vec2(a.x / s, a.y / s) }
    public static func += (a: inout Vec2, b: Vec2) { a = a + b }
    public static func -= (a: inout Vec2, b: Vec2) { a = a - b }
}
