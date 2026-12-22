#if os(macOS)
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit.pwr_mgt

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
    /// Every display with its own pixel density (a Retina laptop next to a 1× monitor).
    private let displays: [(bounds: CGRect, scale: Double)]
    public private(set) var lastPosted: CGPoint
    private var heldButton: CGMouseButton? = nil {
        didSet { heldButtonForSignal = heldButton }
    }
    private var deltaRemainder = CGPoint.zero
    private var guardStrikes = 0
    /// When this driver last clicked or scrolled itself, to tell its own clicks from the user's.
    private var lastOwnButtonOrScroll: UInt64 = 0
    public var guardEnabled = true
    private var handWatch: HandWatch?
    /// How often to look for a returning user: often enough to feel immediate, but far less
    /// work than asking macOS before every single movement.
    private static let checkInterval: UInt64 = 20_000_000
    private var nextCheck: UInt64 = 0
    /// When set, the cursor is also warped to each posted point. Used while the mouse is
    /// disassociated (locked): a posted event alone may not move the cursor then, so this
    /// guarantees it is placed. Harmless otherwise — the warp target equals the posted point.
    public var forceWarp = false
    /// Polled before every event; return true to stop playback (throws DriverError.cancelled).
    public var shouldStop: (() -> Bool)? = nil

    public init() {
        // Share button/modifier state with the real HID input, so clicks and drags
        // combine correctly with whatever the user is holding.
        source = CGEventSource(stateID: .hidSystemState)
        displays = MacMouseDriver.displaysWithScale()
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

    /// Bounds and backing scale (pixels per point) of every active display.
    public static func displaysWithScale() -> [(bounds: CGRect, scale: Double)] {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success, count > 0 else {
            return [(mainDisplayBounds(), mainBackingScale())]
        }
        return ids.prefix(Int(count)).map { id in
            var scale = 1.0
            if let mode = CGDisplayCopyDisplayMode(id), mode.width > 0 {
                scale = max(1, Double(mode.pixelWidth) / Double(mode.width))
            }
            return (CGDisplayBounds(id), scale)
        }
    }

    public static func mainDisplayBounds() -> CGRect {
        CGDisplayBounds(CGMainDisplayID())
    }

    /// The bounds of every active display (global points).
    public static func displayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [mainDisplayBounds()] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [mainDisplayBounds()] }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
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
        nextCheck = 0
        handWatch?.reset()
        return Vec2(Double(lastPosted.x), Double(lastPosted.y))
    }

    public var cursor: Vec2 { Vec2(Double(lastPosted.x), Double(lastPosted.y)) }

    // MARK: Capturing what is posted (for the mens-vs-bot comparison)

    private var capturing = false
    private var captureStart: UInt64 = 0
    private var captured: [TrajectorySample] = []

    /// Starts logging every posted cursor position with a continuous clock, so the bot's
    /// own movement can be saved exactly as any observer would see it.
    public func startCapture() {
        capturing = true
        captureStart = DispatchTime.now().uptimeNanoseconds
        captured = []
    }

    public func finishCapture() -> [TrajectorySample] {
        capturing = false
        let c = captured
        captured = []
        return c
    }

    public func play(_ samples: [TrajectorySample]) throws {
        let start = DispatchTime.now().uptimeNanoseconds
        if guardEnabled && handWatch == nil { handWatch = HandWatch() }
        for sample in samples {
            let due = start + UInt64(max(0, sample.t) * 1e9)
            let p = onScreen(sample.position)
            guard isVisibleStep(from: cursor, to: Vec2(Double(p.x), Double(p.y)), scale: scale(at: p)) else {
                // At rest there is nothing to send and no need to be precise: only keep an
                // eye on the user, and leave the processor alone.
                if due >= nextCheck {
                    rest(until: due)
                    try check()
                }
                continue
            }
            sleep(until: due)
            try check()
            try postMove(to: p)
            if capturing {
                let t = Double(DispatchTime.now().uptimeNanoseconds - captureStart) / 1e9
                captured.append(TrajectorySample(t: t, position: Vec2(Double(p.x), Double(p.y))))
            }
        }
        if let last = samples.last { rest(until: start + UInt64(max(0, last.t) * 1e9)) }
    }

    /// Throws when playback has to stop. Does the real work at most every `checkInterval`.
    private func check() throws {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now >= nextCheck else { return }
        nextCheck = now + MacMouseDriver.checkInterval
        if let stop = shouldStop, stop() { throw DriverError.cancelled }
        try checkForUserInput()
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

    /// Turns the scroll wheel by `lines` notches (negative = down), at the cursor.
    public func scroll(lines: Int) throws {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1,
                                  wheel1: Int32(lines), wheel2: 0, wheel3: 0) else {
            throw DriverError.eventCreationFailed
        }
        event.location = lastPosted
        lastOwnButtonOrScroll = DispatchTime.now().uptimeNanoseconds
        event.post(tap: .cghidEventTap)
    }

    /// Plays scroll notches with their timing; stops like `play` when the user takes over.
    public func play(scroll ticks: [ScrollTick]) throws {
        for tick in ticks {
            let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, tick.delay) * 1e9)
            sleep(until: deadline)
            nextCheck = 0
            try check()
            try scroll(lines: tick.lines)
        }
    }

    /// True when the user typed, or clicked or scrolled after this driver last did so itself.
    public func userIsBack(within seconds: Double = 1) -> Bool {
        if UserActivity.secondsSinceKeyboard() < seconds { return true }
        let sinceInput = UserActivity.secondsSinceClickOrScroll()
        guard sinceInput < seconds else { return false }
        guard lastOwnButtonOrScroll > 0 else { return true }
        let sinceOwn = Double(DispatchTime.now().uptimeNanoseconds - lastOwnButtonOrScroll) / 1e9
        // Our own event shows up in the system's "last click" time too; only a click or
        // scroll clearly after ours is the user's.
        return sinceInput < sinceOwn - 0.15
    }

    /// Releases a button left down by an aborted action.
    public func releaseHeldButton() {
        if let b = heldButton { try? release(b) }
    }

    // MARK: Internals

    /// Keeps the cursor on a display (never in the gap between displays of different sizes).
    /// Deliberately does NOT round to the pixel grid: a real pointer, with acceleration
    /// applied by the OS, lands on sub-pixel coordinates, so snapping every posted point to a
    /// whole pixel was a dead giveaway — the fraction of samples sitting exactly on an integer
    /// pixel went from almost none for a human to most of them for the bot. The position is
    /// clamped to the nearest display's bounds only; its fractional part is kept as-is.
    private func onScreen(_ v: Vec2) -> CGPoint {
        guard !displays.isEmpty else { return CGPoint(x: v.x, y: v.y) }
        func distance(_ r: CGRect) -> Double {
            let dx = max(Double(r.minX) - v.x, 0, v.x - Double(r.maxX))
            let dy = max(Double(r.minY) - v.y, 0, v.y - Double(r.maxY))
            return hypot(dx, dy)
        }
        let display = displays.min { distance($0.bounds) < distance($1.bounds) }!
        let r = display.bounds
        let x = min(max(v.x, Double(r.minX)), Double(r.maxX) - 1)
        let y = min(max(v.y, Double(r.minY)), Double(r.maxY) - 1)
        return CGPoint(x: x, y: y)
    }

    private func scale(at p: CGPoint) -> Double {
        displays.first { $0.bounds.contains(p) }?.scale ?? 1
    }

    private func checkForUserInput() throws {
        guard guardEnabled else { return }
        if handWatch?.handIsBack == true { throw DriverError.userTookOver }
        // Also catches the pointer being put elsewhere without a mouse, by another program.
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
        event.setIntegerValueField(.eventSourceUserData, value: HandWatch.ownMark)
        event.post(tap: .cghidEventTap)
        // While the mouse is locked (disassociated), a posted event may not move the cursor,
        // so place it explicitly. Same target as the event, so it is a no-op when posting
        // already moved it.
        if forceWarp { _ = CGWarpMouseCursorPosition(p) }
        lastPosted = p
    }

    private func postButton(_ type: CGEventType, _ button: CGMouseButton, clickState: Int64) throws {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: lastPosted, mouseButton: button) else {
            throw DriverError.eventCreationFailed
        }
        event.setIntegerValueField(.mouseEventClickState, value: clickState)
        lastOwnButtonOrScroll = DispatchTime.now().uptimeNanoseconds
        event.post(tap: .cghidEventTap)
    }

    /// Sleeps without spinning: a millisecond late does not matter while nothing moves.
    private func rest(until deadline: UInt64) {
        let now = DispatchTime.now().uptimeNanoseconds
        if deadline > now { usleep(UInt32((deadline - now) / 1000)) }
    }

    /// Sleeps until just before the deadline, then spins for sub-millisecond accuracy.
    private func sleep(until deadline: UInt64) {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadline { return }
            let remaining = deadline - now
            if remaining > 700_000 {
                usleep(UInt32((remaining - 500_000) / 1000))
            }
        }
    }
}
/// How long the user has been away from keyboard and mouse.
public enum UserActivity {
    private static func secondsSince(_ types: [CGEventType]) -> Double {
        types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }

    /// Seconds since the last keyboard, click, scroll, pointer movement or trackpad gesture.
    public static func secondsIdle() -> Double {
        // 29 is NSEvent.EventType.gesture: swipes and pinches on the trackpad (for example
        // switching desktops with three fingers) count as activity too.
        var types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                    .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
                                    .keyDown, .flagsChanged]
        if let gesture = CGEventType(rawValue: 29) { types.append(gesture) }
        return secondsSince(types)
    }

    /// Seconds since input that idle mode never produces itself (keys, clicks, scrolling),
    /// so it can tell the user is back even while it is moving the pointer.
    public static func secondsSinceKeyboardOrClick() -> Double {
        secondsSince([.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel])
    }

    public static func secondsSinceKeyboard() -> Double {
        secondsSince([.keyDown, .flagsChanged])
    }

    public static func secondsSinceClickOrScroll() -> Double {
        secondsSince([.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel])
    }
}

/// The state of the screen, for idle mode: locked, or resting (asleep or showing the
/// screen saver), and after how long of inactivity macOS would let it rest.
public final class ScreenWatch {
    public static let shared = ScreenWatch()
    private let lock = NSLock()
    private var checkedAt: UInt64 = 0
    private var cachedLocked = false
    private var cachedAsleep = false
    private var saver = false

    /// Set from the screen saver's start/stop notifications (DistributedNotificationCenter).
    public var screensaverRunning: Bool {
        get { lock.lock(); defer { lock.unlock() }; return saver }
        set { lock.lock(); saver = newValue; checkedAt = 0; lock.unlock() }
    }

    private func refresh() {
        let now = DispatchTime.now().uptimeNanoseconds
        // Checked at most twice a second, so it is cheap to call on every sample.
        if checkedAt == 0 || now - checkedAt > 500_000_000 {
            checkedAt = now
            cachedAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
            cachedLocked = false
            if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
               let locked = session["CGSSessionScreenIsLocked"] as? Bool {
                cachedLocked = locked
            }
        }
    }

    /// The screen is locked: idle mode never moves then.
    public func screenLocked() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        refresh()
        return cachedLocked
    }

    /// The display sleeps or the screen saver runs.
    public func screenResting() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        refresh()
        return cachedAsleep || saver
    }

    /// Asks macOS to keep the screen on: no display sleep and no screen saver, and the Mac
    /// itself stays awake too. Lasts until the returned token is passed to `allowRest`.
    ///
    /// Moving the pointer is not enough for that. Posted movements do not reliably count as
    /// activity, and nothing moves yet during the waiting time before idle mode starts: a
    /// screen saver that starts then often locks the screen, and idle mode never moves behind
    /// a lock.
    public static func keepAwake() -> NSObjectProtocol {
        ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled],
                                              reason: keepAwakeReason)
    }

    public static func allowRest(_ token: NSObjectProtocol) {
        ProcessInfo.processInfo.endActivity(token)
    }

    /// Shown by `pmset -g assertions`.
    static let keepAwakeReason = "HumanMouse: scherm wakker houden"

    /// Another app keeps the display on, as video players, browsers and video calls do while
    /// something plays.
    public static func otherAppKeepsDisplayOn() -> Bool {
        !displayKeepers().subtracting([getpid()]).isEmpty
    }

    /// The processes that asked macOS to keep the display on.
    static func displayKeepers() -> Set<Int32> {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let byProcess = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        let keepers = byProcess.filter { _, assertions in
            assertions.contains { assertion in
                let type = assertion["AssertType"] as? String
                let level = (assertion["AssertLevel"] as? NSNumber)?.intValue ?? 0
                return level > 0 && (type == "PreventUserIdleDisplaySleep" || type == "NoDisplaySleepAssertion")
            }
        }
        return Set(keepers.keys.map { $0.int32Value })
    }

    /// Seconds of inactivity after which macOS turns the display off or starts the screen
    /// saver, whichever comes first; nil when neither is set.
    public static func restTimeout() -> Double? {
        var timeouts: [Double] = []
        // "displaysleep 10" in the active power settings (minutes, 0 = never).
        if let text = run("/usr/bin/pmset", ["-g"]) {
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                if parts.count >= 2, parts[0] == "displaysleep", let minutes = Double(parts[1]), minutes > 0 {
                    timeouts.append(minutes * 60)
                }
            }
        }
        // The screen saver's idle time (seconds, 0 = never).
        if let text = run("/usr/bin/defaults", ["-currentHost", "read", "com.apple.screensaver", "idleTime"]),
           let seconds = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), seconds > 0 {
            timeouts.append(seconds)
        }
        return timeouts.min()
    }

    private static func run(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
    }
}

/// Wandering over all connected displays (idle mode and demo), with the optional
/// behaviours of `WanderOptions`. Stops when the user touches the mouse or keyboard.
public enum IdleWander {
    /// Runs until stopped, or for `steps` steps. Throws DriverError.userTookOver when the
    /// user moves the mouse, or DriverError.cancelled when `driver.shouldStop` says so.
    public static func run(driver: MacMouseDriver, session: MotionSession,
                           options: WanderOptions = WanderOptions(), style: WanderPlanner.Style = .idle,
                           widthRange: ClosedRange<Double> = 16...80, steps: Int? = nil,
                           progress: ((Int) -> Void)? = nil) throws {
        let planner = WanderPlanner(displays: MacMouseDriver.displayBounds(), options: options,
                                    style: style, widthRange: widthRange)
        driver.syncCursor()
        var step = 0
        while steps == nil || step < steps! {
            step += 1
            progress?(step)
            for action in planner.nextStep(from: driver.cursor, session: session) {
                try perform(action, driver: driver, session: session)
            }
        }
    }

    private static func perform(_ action: WanderAction, driver: MacMouseDriver, session: MotionSession) throws {
        switch action {
        case let .pause(seconds):
            try driver.play(session.hover(at: driver.cursor, duration: seconds))
        case let .move(to: target, width: width):
            try driver.play(session.move(from: driver.cursor, to: target, targetWidth: width))
        case let .click(button):
            let b: CGMouseButton = button == .left ? .left : .right
            try driver.press(b)
            // The hand keeps its tremor while the button is down; usually 0 pixels.
            try driver.play(session.hover(at: driver.cursor, duration: session.clickHold()))
            try driver.release(b)
        case let .middleDrag(to: target, width: width):
            try driver.press(.center)
            defer { driver.releaseHeldButton() }
            try driver.play(session.hover(at: driver.cursor, duration: session.uniform(0.08...0.2)))
            let normal = session.profile.speedFactor
            session.profile.speedFactor = normal * session.profile.dragSpeedFactor
            defer { session.profile.speedFactor = normal }
            try driver.play(session.move(from: driver.cursor, to: target, targetWidth: width))
            try driver.play(session.hover(at: driver.cursor, duration: session.uniform(0.05...0.25)))
            try driver.release(.center)
        case let .scroll(ticks):
            try driver.play(scroll: ticks)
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
    private let recordsInput: Bool
    private var events: [InputEvent] = []
    private var tap: CFMachPort?
    private var tapRunLoop: CFRunLoop?

    /// With `recordsInput`, clicks and wheel notches are recorded too (listen only: nothing
    /// is changed or blocked), to learn how you click and scroll.
    public init(recordsInput: Bool = false) {
        self.recordsInput = recordsInput
    }

    /// Button and wheel events seen so far (only with `recordsInput`).
    public var inputEvents: [InputEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }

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
        if recordsInput {
            let tapThread = Thread { [weak self] in self?.tapLoop() }
            tapThread.qualityOfService = .userInteractive
            tapThread.start()
        }
    }

    public func stop() {
        lock.lock()
        running = false
        let runLoop = tapRunLoop
        tapRunLoop = nil
        lock.unlock()
        if let runLoop = runLoop { CFRunLoopStop(runLoop) }
    }

    private func tapLoop() {
        let types: [CGEventType] = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                    .otherMouseDown, .otherMouseUp, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: { _, type, event, refcon in
            if let refcon = refcon {
                Unmanaged<MouseRecorder>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: refcon) else { return }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        let runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        lock.lock()
        let keepGoing = running
        if keepGoing {
            self.tap = tap
            tapRunLoop = runLoop
        }
        lock.unlock()
        if keepGoing { CFRunLoopRun() }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        CFMachPortInvalidate(tap)
        lock.lock()
        self.tap = nil
        lock.unlock()
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        let t = now
        let e: InputEvent
        switch type {
        case .leftMouseDown: e = InputEvent(t: t, kind: .down, button: 0)
        case .leftMouseUp: e = InputEvent(t: t, kind: .up, button: 0)
        case .rightMouseDown: e = InputEvent(t: t, kind: .down, button: 1)
        case .rightMouseUp: e = InputEvent(t: t, kind: .up, button: 1)
        case .otherMouseDown, .otherMouseUp:
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            e = InputEvent(t: t, kind: type == .otherMouseDown ? .down : .up, button: button)
        case .scrollWheel:
            // Only a notched wheel: trackpad and Magic Mouse scrolling is continuous.
            guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return }
            let delta = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            guard delta != 0 else { return }
            e = InputEvent(t: t, kind: .scroll, lines: delta > 0 ? 1 : -1)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            lock.lock()
            let tap = self.tap
            lock.unlock()
            if let tap = tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        default:
            return
        }
        lock.lock()
        events.append(e)
        lock.unlock()
    }

    public var samples: [TrajectorySample] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    /// Samples with start <= t <= end. Samples are stored in time order, so the range is
    /// found by binary search, without copying the whole recording (calibration asks for
    /// this on every click, while the recording keeps growing).
    public func samples(from startTime: Double, to endTime: Double) -> [TrajectorySample] {
        lock.lock()
        defer { lock.unlock() }
        func firstIndex(where isPast: (TrajectorySample) -> Bool) -> Int {
            var low = 0, high = storage.count
            while low < high {
                let mid = (low + high) / 2
                if isPast(storage[mid]) { high = mid } else { low = mid + 1 }
            }
            return low
        }
        let from = firstIndex { $0.t >= startTime }
        let to = firstIndex { $0.t > endTime }
        return from < to ? Array(storage[from..<to]) : []
    }

    public func reset() {
        lock.lock()
        storage.removeAll()
        events.removeAll()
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
