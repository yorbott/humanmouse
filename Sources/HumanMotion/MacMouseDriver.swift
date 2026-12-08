#if os(macOS)
import ApplicationServices
import CoreGraphics
import Foundation

public enum DriverError: Error, CustomStringConvertible {
    case notTrusted
    case userTookOver
    case cancelled
    case eventCreationFailed

    public var description: String {
        switch self {
        case .notTrusted:
            return """
            this program is not allowed to control the mouse.
              Open System Settings → Privacy & Security → Accessibility and enable your terminal
              (or the humanmouse binary), then run again. 'humanmouse check' opens the prompt.
            """
        case .userTookOver:
            return "stopped: you moved the mouse yourself (use --no-guard to disable this check)"
        case .cancelled:
            return "stopped"
        case .eventCreationFailed:
            return "could not create a CGEvent"
        }
    }
}

/// Button currently held by the driver, so a Ctrl-C never leaves a button stuck down.
private var heldButtonForSignal: CGMouseButton? = nil

public func installInterruptHandler() {
    signal(SIGINT) { _ in
        if let button = heldButtonForSignal {
            let location = CGEvent(source: nil)?.location ?? .zero
            let type: CGEventType
            switch button {
            case .left: type = .leftMouseUp
            case .right: type = .rightMouseUp
            default: type = .otherMouseUp
            }
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: button)?
                .post(tap: .cghidEventTap)
        }
        exit(130)
    }
}

/// Posts trajectories as real HID-level mouse events with precise timing.
public final class MacMouseDriver {
    private let source: CGEventSource?
    private let backingScale: Double
    private let desktop: CGRect
    public private(set) var lastPosted: CGPoint
    private var heldButton: CGMouseButton? = nil {
        didSet { heldButtonForSignal = heldButton }
    }
    private var deltaRemainder = CGPoint.zero
    private var guardStrikes = 0
    public var guardEnabled = true
    /// Polled before every event; return true to stop playback (throws DriverError.cancelled).
    public var shouldStop: (() -> Bool)? = nil

    public init() {
        // Share button/modifier state with the real HID input, so clicks and drags
        // combine correctly with whatever the user is holding.
        source = CGEventSource(stateID: .hidSystemState)
        backingScale = MacMouseDriver.mainBackingScale()
        desktop = MacMouseDriver.desktopBounds()
        lastPosted = MacMouseDriver.currentLocation()
    }

    // MARK: System queries

    public static func isTrusted(prompt: Bool) -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func currentLocation() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    public static func mainBackingScale() -> Double {
        guard let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()), mode.width > 0 else { return 1 }
        return max(1, Double(mode.pixelWidth) / Double(mode.width))
    }

    public static func mainDisplayBounds() -> CGRect {
        CGDisplayBounds(CGMainDisplayID())
    }

    public static func desktopBounds() -> CGRect {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return mainDisplayBounds() }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return mainDisplayBounds() }
        return ids.prefix(Int(count)).reduce(CGRect.null) { $0.union(CGDisplayBounds($1)) }
    }

    // MARK: Playback

    /// Re-reads the real cursor position before a new action.
    @discardableResult
    public func syncCursor() -> Vec2 {
        lastPosted = MacMouseDriver.currentLocation()
        deltaRemainder = .zero
        guardStrikes = 0
        return Vec2(Double(lastPosted.x), Double(lastPosted.y))
    }

    public var cursor: Vec2 { Vec2(Double(lastPosted.x), Double(lastPosted.y)) }

    public func play(_ samples: [TrajectorySample]) throws {
        let start = DispatchTime.now().uptimeNanoseconds
        for sample in samples {
            sleep(until: start + UInt64(max(0, sample.t) * 1e9))
            if let stop = shouldStop, stop() { throw DriverError.cancelled }
            // Checked on every sample, also while the cursor rests, so a returning user
            // is noticed during pauses too.
            try checkForUserInput()
            let p = snap(sample.position)
            if p == lastPosted { continue }
            try postMove(to: p)
        }
    }

    public func press(_ button: CGMouseButton, clickState: Int64 = 1) throws {
        let type: CGEventType
        switch button {
        case .left: type = .leftMouseDown
        case .right: type = .rightMouseDown
        default: type = .otherMouseDown
        }
        try postButton(type, button, clickState: clickState)
        heldButton = button
    }

    public func release(_ button: CGMouseButton, clickState: Int64 = 1) throws {
        let type: CGEventType
        switch button {
        case .left: type = .leftMouseUp
        case .right: type = .rightMouseUp
        default: type = .otherMouseUp
        }
        try postButton(type, button, clickState: clickState)
        heldButton = nil
    }

    /// Releases a button left down by an aborted action.
    public func releaseHeldButton() {
        if let b = heldButton { try? release(b) }
    }

    // MARK: Internals

    /// Snap to the physical pixel grid and keep the cursor on the desktop.
    private func snap(_ v: Vec2) -> CGPoint {
        var x = (v.x * backingScale).rounded() / backingScale
        var y = (v.y * backingScale).rounded() / backingScale
        if !desktop.isNull {
            x = min(max(x, Double(desktop.minX)), Double(desktop.maxX) - 1)
            y = min(max(y, Double(desktop.minY)), Double(desktop.maxY) - 1)
        }
        return CGPoint(x: x, y: y)
    }

    private func checkForUserInput() throws {
        guard guardEnabled else { return }
        let actual = MacMouseDriver.currentLocation()
        let gap = hypot(Double(actual.x - lastPosted.x), Double(actual.y - lastPosted.y))
        if gap > 6 {
            guardStrikes += 1
            if guardStrikes >= 2 { throw DriverError.userTookOver }
        } else {
            guardStrikes = 0
        }
    }

    private func postMove(to p: CGPoint) throws {
        let type: CGEventType
        let button: CGMouseButton
        switch heldButton {
        case .some(.left): type = .leftMouseDragged; button = .left
        case .some(.right): type = .rightMouseDragged; button = .right
        case .some(let other): type = .otherMouseDragged; button = other
        case .none: type = .mouseMoved; button = .left
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button) else {
            throw DriverError.eventCreationFailed
        }
        // Real devices report integer deltas; carry the fractional part forward.
        let dx = p.x - lastPosted.x + deltaRemainder.x
        let dy = p.y - lastPosted.y + deltaRemainder.y
        let ix = dx.rounded()
        let iy = dy.rounded()
        deltaRemainder = CGPoint(x: dx - ix, y: dy - iy)
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(ix))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(iy))
        event.post(tap: .cghidEventTap)
        lastPosted = p
    }

    private func postButton(_ type: CGEventType, _ button: CGMouseButton, clickState: Int64) throws {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: lastPosted, mouseButton: button) else {
            throw DriverError.eventCreationFailed
        }
        event.setIntegerValueField(.mouseEventClickState, value: clickState)
        event.post(tap: .cghidEventTap)
    }

    /// Sleeps coarsely, then spins for the last ~1.5 ms for sub-millisecond accuracy.
    private func sleep(until deadline: UInt64) {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadline { return }
            let remaining = deadline - now
            if remaining > 2_000_000 {
                usleep(UInt32((remaining - 1_500_000) / 1000))
            }
        }
    }
}
/// How long the user has been away from keyboard and mouse.
public enum UserActivity {
    private static func secondsSince(_ types: [CGEventType]) -> Double {
        types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }

    /// Seconds since the last keyboard, click, scroll or pointer movement.
    public static func secondsIdle() -> Double {
        secondsSince([.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                      .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown, .flagsChanged])
    }

    /// Seconds since input that idle mode never produces itself (keys, clicks, scrolling),
    /// so it can tell the user is back even while it is moving the pointer.
    public static func secondsSinceKeyboardOrClick() -> Double {
        secondsSince([.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel])
    }
}

/// Idle mode: moves the pointer now and then the way a person at the desk does
/// (mostly short repositioning, sometimes a longer move, pauses of a few seconds),
/// never clicks, and stops as soon as the user touches the mouse or keyboard.
public enum IdleWander {
    /// Runs until stopped. Throws DriverError.userTookOver when the user moves the mouse,
    /// or DriverError.cancelled when `driver.shouldStop` says so.
    public static func run(driver: MacMouseDriver, session: MotionSession, bounds: CGRect) throws {
        let area = bounds.insetBy(dx: 60, dy: 60)
        guard area.width > 10, area.height > 10 else { return }
        driver.guardEnabled = true
        driver.syncCursor()
        while true {
            try driver.play(session.hover(at: driver.cursor, duration: session.idlePause()))
            let here = driver.cursor
            var target: Vec2
            if session.uniform(0...1) < 0.7 {
                let angle = session.uniform(0...(2 * Double.pi))
                let distance = session.uniform(40...280)
                target = here + Vec2(cos(angle), sin(angle)) * distance
            } else {
                target = Vec2(session.uniform(Double(area.minX)...Double(area.maxX)),
                              session.uniform(Double(area.minY)...Double(area.maxY)))
            }
            target.x = min(max(target.x, Double(area.minX)), Double(area.maxX))
            target.y = min(max(target.y, Double(area.minY)), Double(area.maxY))
            try driver.play(session.move(from: here, to: target, targetWidth: session.uniform(16...80)))
        }
    }
}

/// Records the real cursor by polling at ~1 kHz on a background thread.
/// Only changes are stored, so a still mouse produces no samples (like real HID reports).
public final class MouseRecorder {
    private let lock = NSLock()
    private var storage: [TrajectorySample] = []
    private var thread: Thread?
    private var running = false
    private let start = DispatchTime.now().uptimeNanoseconds

    public init() {}

    /// Seconds since this recorder was created (the clock of all samples).
    public var now: Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
    }

    public func begin() {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }
        running = true
        let t = Thread { [weak self] in self?.loop() }
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
    }

    public func stop() {
        lock.lock()
        running = false
        lock.unlock()
    }

    public var samples: [TrajectorySample] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    /// Samples with start <= t <= end.
    public func samples(from startTime: Double, to endTime: Double) -> [TrajectorySample] {
        samples.filter { $0.t >= startTime && $0.t <= endTime }
    }

    public func reset() {
        lock.lock()
        storage.removeAll()
        lock.unlock()
    }

    private func loop() {
        var last = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        while true {
            lock.lock()
            let keepGoing = running
            lock.unlock()
            if !keepGoing { return }
            let p = MacMouseDriver.currentLocation()
            if p != last {
                let sample = TrajectorySample(t: now, position: Vec2(Double(p.x), Double(p.y)))
                lock.lock()
                storage.append(sample)
                lock.unlock()
                last = p
            }
            usleep(1000)
        }
    }
}
#endif
