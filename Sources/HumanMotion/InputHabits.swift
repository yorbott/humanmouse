import Foundation

/// A button or wheel event seen during a free recording.
public struct InputEvent: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case down, up, scroll }

    public var t: Double
    public var kind: Kind
    /// 0 left, 1 right, 2 middle (for down/up).
    public var button: Int
    /// +1 or -1 per wheel notch (for scroll).
    public var lines: Int

    public init(t: Double, kind: Kind, button: Int = 0, lines: Int = 0) {
        self.t = t
        self.kind = kind
        self.button = button
        self.lines = lines
    }
}

/// How you click and scroll in normal use, counted from free recordings. Plain counts, so
/// several recordings add up; `apply(to:)` turns them into the profile's wander habits once
/// there is enough to go on.
public struct InputHabits: Codable, Sendable, Equatable {
    public var movements = 0
    public var leftClicks = 0
    public var rightClicks = 0
    public var middlePresses = 0
    public var bursts = 0
    public var flicks = 0
    public var ticks = 0
    public var downFlicks = 0
    public var secondFlickBursts = 0
    public var backBursts = 0
    public var tickGapSum = 0.0
    public var tickGaps = 0

    public init() {}

    /// Notches closer together than this belong to one flick.
    static let flickGap = 0.25
    /// Flicks closer together than this belong to one burst.
    static let burstGap = 1.5

    public static func learn(events: [InputEvent], movements: Int) -> InputHabits {
        var h = InputHabits()
        h.movements = movements
        for e in events where e.kind == .down {
            switch e.button {
            case 0: h.leftClicks += 1
            case 1: h.rightClicks += 1
            case 2: h.middlePresses += 1
            default: break
            }
        }

        // Flicks: notches in one direction, close together.
        struct Flick { var start: Double; var end: Double; var direction: Int; var ticks: Int }
        var flicks: [Flick] = []
        let scrolls = events.filter { $0.kind == .scroll && $0.lines != 0 }.sorted { $0.t < $1.t }
        for e in scrolls {
            let direction = e.lines > 0 ? 1 : -1
            if var last = flicks.last, last.direction == direction, e.t - last.end <= flickGap {
                h.tickGapSum += e.t - last.end
                h.tickGaps += 1
                last.end = e.t
                last.ticks += 1
                flicks[flicks.count - 1] = last
            } else {
                flicks.append(Flick(start: e.t, end: e.t, direction: direction, ticks: 1))
            }
        }

        // Bursts: flicks close together.
        var i = 0
        while i < flicks.count {
            var j = i
            while j + 1 < flicks.count && flicks[j + 1].start - flicks[j].end <= burstGap { j += 1 }
            let burst = flicks[i...j]
            let main = burst.first!.direction
            h.bursts += 1
            if burst.filter({ $0.direction == main }).count >= 2 { h.secondFlickBursts += 1 }
            if burst.count >= 2, let last = burst.last, last.direction != main, last.ticks <= 2 { h.backBursts += 1 }
            i = j + 1
        }
        h.flicks = flicks.count
        h.ticks = flicks.reduce(0) { $0 + $1.ticks }
        h.downFlicks = flicks.filter { $0.direction < 0 }.count
        return h
    }

    public static func + (a: InputHabits, b: InputHabits) -> InputHabits {
        var r = a
        r.movements += b.movements
        r.leftClicks += b.leftClicks
        r.rightClicks += b.rightClicks
        r.middlePresses += b.middlePresses
        r.bursts += b.bursts
        r.flicks += b.flicks
        r.ticks += b.ticks
        r.downFlicks += b.downFlicks
        r.secondFlickBursts += b.secondFlickBursts
        r.backBursts += b.backBursts
        r.tickGapSum += b.tickGapSum
        r.tickGaps += b.tickGaps
        return r
    }

    public static func merge(_ a: InputHabits?, _ b: InputHabits?) -> InputHabits? {
        switch (a, b) {
        case let (a?, b?): return a + b
        case let (a?, nil): return a
        case let (nil, b?): return b
        default: return nil
        }
    }

    public var clicks: Int { leftClicks + rightClicks }

    /// Whether there was enough to learn clicking, scrolling at all.
    public var learnsClicks: Bool { movements >= 20 && clicks >= 5 }
    public var learnsScrolling: Bool { movements >= 20 && bursts >= 3 }

    /// Sets the wander habits that these counts support; the rest keep their values.
    /// Kept within bounds that stay sensible for unattended use.
    public func apply(to p: inout HumanProfile) {
        func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(max(x, lo), hi) }
        let m = Double(max(movements, 1))
        if learnsClicks {
            p.wanderClickChance = clamp(Double(clicks) / m, 0.05, 0.6)
            if clicks >= 8 { p.wanderRightShare = clamp(Double(rightClicks) / Double(clicks), 0.02, 0.4) }
        }
        if movements >= 20 {
            p.wanderMiddleChance = clamp(Double(middlePresses) / m, 0.01, 0.25)
            p.wanderScrollChance = clamp(Double(bursts) / m, 0.02, 0.4)
        }
        if learnsScrolling {
            p.scrollTicksPerFlick = clamp(Double(ticks) / Double(max(flicks, 1)), 1.5, 20)
            if tickGaps >= 5 { p.scrollTickGap = clamp(tickGapSum / Double(tickGaps), 0.02, 0.2) }
            p.scrollDownShare = clamp(Double(downFlicks) / Double(max(flicks, 1)), 0.1, 0.9)
            p.scrollSecondFlick = clamp(Double(secondFlickBursts) / Double(bursts), 0, 0.7)
            p.scrollBack = clamp(Double(backBursts) / Double(bursts), 0, 0.5)
        }
    }

    /// One line for the analysis page, in Dutch.
    public var summary: String {
        var parts: [String] = []
        if clicks + middlePresses > 0 {
            parts.append("\(clicks) klikken (\(rightClicks) rechts)" + (middlePresses > 0 ? ", \(middlePresses)× middelste knop" : ""))
        }
        if bursts > 0 { parts.append("\(bursts)× gescrold, \(ticks) wieltikken") }
        if parts.isEmpty { return "Geen klikken of scrollen gezien" }
        let learned = learnsClicks || learnsScrolling
        return parts.joined(separator: "; ") + (learned ? ". Automatisch bewegen klikt en scrolt nu zoals jij." : ". Nog te weinig om van te leren.")
    }
}
