import Foundation

/// Optional behaviours while wandering (demo and idle mode). All off by default.
public struct WanderOptions: Sendable, Equatable {
    /// Stay in one area of the screen for a while; within it, pause less between moves.
    public var stayInArea = false
    /// Really click: mostly left, sometimes right.
    public var clicks = false
    /// Now and then hold the middle button (scroll wheel) while moving, as when panning a node graph.
    public var middleDrag = false
    /// Now and then turn the scroll wheel.
    public var scroll = false

    public init(stayInArea: Bool = false, clicks: Bool = false, middleDrag: Bool = false, scroll: Bool = false) {
        self.stayInArea = stayInArea
        self.clicks = clicks
        self.middleDrag = middleDrag
        self.scroll = scroll
    }
}

public enum WanderButton: Sendable, Equatable {
    case left, right
}

/// One notch of the scroll wheel: wait `delay` seconds, then scroll `lines` (negative = down).
public struct ScrollTick: Sendable, Equatable {
    public var delay: Double
    public var lines: Int
}

public enum WanderAction: Sendable, Equatable {
    case pause(Double)
    case move(to: Vec2, width: Double)
    case click(WanderButton)
    /// Press the middle button where the cursor is, drag to the point, release.
    case middleDrag(to: Vec2, width: Double)
    case scroll([ScrollTick])
}

/// Decides where a wandering "person" goes next and what they do there, over all the
/// displays that are connected. Portable (no AppKit), so it is tested on any platform.
public final class WanderPlanner {
    public enum Style: Sendable {
        /// Idle at the desk: pauses of seconds, mostly small repositioning.
        case idle
        /// A demonstration: short pauses, mostly moves across the screen.
        case demo
    }

    /// Every display (global points, y down). Targets are only chosen inside these, so
    /// gaps between displays of different sizes are never used.
    public let displays: [CGRect]
    public var options: WanderOptions
    public let style: Style
    public var widthRange: ClosedRange<Double>

    /// Where a right-click opened a context menu that has not been dismissed yet.
    public private(set) var openMenuAt: Vec2?
    private var area: (center: Vec2, radius: Double, display: CGRect, movesLeft: Int)?

    /// Margins in which no click is made: menu bar (and notch) at the top, Dock at the
    /// bottom or the sides.
    static let clickMarginTop = 60.0
    static let clickMarginBottom = 100.0
    static let clickMarginSide = 100.0
    /// After a right-click, the next click is a left click at least this far away, which
    /// closes the context menu without choosing anything in it.
    static let menuClearance = 500.0

    public init(displays: [CGRect], options: WanderOptions = WanderOptions(), style: Style,
                widthRange: ClosedRange<Double> = 16...80) {
        let usable = displays.filter { $0.width > 200 && $0.height > 200 }
        self.displays = usable.isEmpty ? [CGRect(x: 0, y: 0, width: 1440, height: 900)] : usable
        self.options = options
        self.style = style
        self.widthRange = widthRange
    }

    // MARK: Geometry

    func display(containing p: Vec2) -> CGRect? {
        displays.first { $0.contains(CGPoint(x: p.x, y: p.y)) }
    }

    private func nearestDisplay(to p: Vec2) -> CGRect {
        displays.min { distance(p, $0) < distance(p, $1) }!
    }

    private func distance(_ p: Vec2, _ r: CGRect) -> Double {
        let dx = max(Double(r.minX) - p.x, 0, p.x - Double(r.maxX))
        let dy = max(Double(r.minY) - p.y, 0, p.y - Double(r.maxY))
        return (dx * dx + dy * dy).squareRoot()
    }

    private func inset(_ r: CGRect, _ by: Double) -> CGRect {
        let d = min(by, Double(min(r.width, r.height)) / 4)
        return r.insetBy(dx: d, dy: d)
    }

    private func clamp(_ p: Vec2, into r: CGRect) -> Vec2 {
        Vec2(min(max(p.x, Double(r.minX)), Double(r.maxX) - 1), min(max(p.y, Double(r.minY)), Double(r.maxY) - 1))
    }

    private func randomPoint(in r: CGRect, _ session: MotionSession) -> Vec2 {
        Vec2(session.uniform(Double(r.minX)...Double(r.maxX)), session.uniform(Double(r.minY)...Double(r.maxY)))
    }

    /// A display chosen with a chance proportional to its area.
    private func randomDisplay(_ session: MotionSession) -> CGRect {
        let areas = displays.map { Double($0.width * $0.height) }
        var r = session.uniform(0...areas.reduce(0, +))
        for (i, a) in areas.enumerated() {
            r -= a
            if r <= 0 { return displays[i] }
        }
        return displays[displays.count - 1]
    }

    /// Whether a click here is safe: inside a display and away from menu bar and Dock.
    public func isSafeToClick(_ p: Vec2) -> Bool {
        guard let d = display(containing: p) else { return false }
        return p.x >= Double(d.minX) + WanderPlanner.clickMarginSide
            && p.x <= Double(d.maxX) - WanderPlanner.clickMarginSide
            && p.y >= Double(d.minY) + WanderPlanner.clickMarginTop
            && p.y <= Double(d.maxY) - WanderPlanner.clickMarginBottom
    }

    private func safeClickRect(_ d: CGRect) -> CGRect {
        CGRect(x: Double(d.minX) + WanderPlanner.clickMarginSide,
               y: Double(d.minY) + WanderPlanner.clickMarginTop,
               width: max(1, Double(d.width) - 2 * WanderPlanner.clickMarginSide),
               height: max(1, Double(d.height) - WanderPlanner.clickMarginTop - WanderPlanner.clickMarginBottom))
    }

    // MARK: Planning

    /// The next few actions: a pause, a movement, and maybe a click, drag or scroll.
    public func nextStep(from cursor: Vec2, session: MotionSession) -> [WanderAction] {
        // A context menu is open: first move well away and left-click, which closes it.
        if let menu = openMenuAt {
            let target = farPoint(from: menu, session)
            openMenuAt = nil
            area = nil
            return [.pause(shortPause(session)), .move(to: target, width: width(session)), .pause(session.preClickDwell()), .click(.left)]
        }

        var actions: [WanderAction] = []
        let inArea = options.stayInArea && area != nil && area!.movesLeft > 0
        actions.append(.pause(inArea ? areaPause(session) : pause(session)))

        let target = chooseTarget(from: cursor, session)
        let w = width(session)

        let habits = session.profile
        // Like a click, a middle press only happens away from the menu bar and the Dock: it
        // presses where the cursor is and releases at the target, so both must be safe (a
        // middle click on the Dock or a browser tab has real effects).
        if options.middleDrag && isSafeToClick(cursor) && isSafeToClick(target)
            && session.uniform(0...1) < habits.wanderMiddleChance {
            actions.append(.middleDrag(to: target, width: w))
            return actions
        }
        actions.append(.move(to: target, width: w))

        if options.clicks && isSafeToClick(target) && session.uniform(0...1) < habits.wanderClickChance {
            let button: WanderButton = session.uniform(0...1) < habits.wanderRightShare ? .right : .left
            actions.append(.pause(session.preClickDwell()))
            actions.append(.click(button))
            if button == .right { openMenuAt = target }
        }
        if options.scroll && openMenuAt == nil && session.uniform(0...1) < habits.wanderScrollChance {
            actions.append(.pause(session.uniform(0.15...0.6)))
            actions.append(.scroll(scrollBurst(session)))
        }
        return actions
    }

    private func width(_ session: MotionSession) -> Double {
        session.uniform(widthRange)
    }

    private func pause(_ session: MotionSession) -> Double {
        switch style {
        case .idle: return session.idlePause()
        case .demo: return session.thinkingPause()
        }
    }

    /// Within an area you are busy with something: much shorter pauses.
    private func areaPause(_ session: MotionSession) -> Double {
        switch style {
        case .idle: return max(0.2, session.idlePause() * 0.2)
        case .demo: return session.thinkingPause() * 0.6
        }
    }

    private func shortPause(_ session: MotionSession) -> Double {
        session.thinkingPause(median: 0.35)
    }

    private func chooseTarget(from cursor: Vec2, _ session: MotionSession) -> Vec2 {
        if options.stayInArea {
            if area == nil || area!.movesLeft <= 0 {
                // A new area somewhere on one of the displays; this move goes there.
                let d = randomDisplay(session)
                let radius = session.uniform(120...320)
                let center = randomPoint(in: inset(d, radius * 0.7), session)
                let moves = Int(session.logNormal(median: 7, sigma: 0.5).rounded())
                area = (center, radius, d, min(max(moves, 3), 25))
                return clamp(center, into: inset(d, 40))
            }
            area!.movesLeft -= 1
            let a = area!
            let angle = session.uniform(0...(2 * Double.pi))
            let r = a.radius * session.uniform(0...1).squareRoot()
            return clamp(a.center + Vec2(cos(angle), sin(angle)) * r, into: inset(a.display, 40))
        }

        let hopShare = style == .idle ? 0.7 : 0.3
        if session.uniform(0...1) < hopShare {
            // A short repositioning from where the cursor is; it may cross onto a neighbouring display.
            for _ in 0..<6 {
                let angle = session.uniform(0...(2 * Double.pi))
                let p = cursor + Vec2(cos(angle), sin(angle)) * session.uniform(40...280)
                if let d = display(containing: p), inset(d, 60).contains(CGPoint(x: p.x, y: p.y)) { return p }
            }
            let d = display(containing: cursor) ?? nearestDisplay(to: cursor)
            return clamp(cursor, into: inset(d, 60))
        }
        return randomPoint(in: inset(randomDisplay(session), 60), session)
    }

    /// A safe click point at least `menuClearance` from `p` (or as far as possible).
    private func farPoint(from p: Vec2, _ session: MotionSession) -> Vec2 {
        var best = randomPoint(in: safeClickRect(randomDisplay(session)), session)
        for _ in 0..<30 {
            let candidate = randomPoint(in: safeClickRect(randomDisplay(session)), session)
            if candidate.distance(to: p) >= WanderPlanner.menuClearance { return candidate }
            if candidate.distance(to: p) > best.distance(to: p) { best = candidate }
        }
        return best
    }

    /// A flick of the wheel: a few notches that speed up and slow down, mostly downwards,
    /// sometimes a second flick or a small correction back.
    private func scrollBurst(_ session: MotionSession) -> [ScrollTick] {
        let p = session.profile
        var ticks: [ScrollTick] = []
        let direction = session.uniform(0...1) < p.scrollDownShare ? -1 : 1
        let flicks = session.uniform(0...1) < p.scrollSecondFlick ? 2 : 1
        for flick in 0..<flicks {
            let n = min(max(Int(session.logNormal(median: p.scrollTicksPerFlick, sigma: 0.45).rounded()), 1), 25)
            for i in 0..<n {
                // Gaps shorten towards the middle of the flick and lengthen at the end.
                let phase = Double(i) / Double(max(n - 1, 1))
                let gap = min(p.scrollTickGap * (0.7 + 1.2 * abs(phase - 0.4)) * session.uniform(0.85...1.25), 0.5)
                let first = i == 0 && flick > 0
                ticks.append(ScrollTick(delay: first ? session.uniform(0.3...0.8) : gap, lines: direction))
            }
        }
        if session.uniform(0...1) < p.scrollBack {
            ticks.append(ScrollTick(delay: session.uniform(0.25...0.6), lines: -direction))
        }
        return ticks
    }
}
