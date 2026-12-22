#if os(macOS)
import CoreGraphics
import Foundation

/// Flips the scroll direction of a notched mouse wheel while leaving the trackpad and Magic Mouse
/// alone, so macOS "natural" scrolling can stay on for the trackpad while an external mouse
/// scrolls the traditional way. A standalone utility — it does not touch the motion engine.
///
/// It installs an active event tap on scroll-wheel events. A trackpad scrolls continuously
/// (IsContinuous = 1); a wheel scrolls in notches (0), so only the notched events are inverted.
/// The app's own posted scrolls (from the motion engine) are matched by source PID and left as is.
public final class ScrollReverser {
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var tapRunLoop: CFRunLoop?
    private var running = false
    /// Logs the first handful of scroll events, so Console shows what the mouse actually sends.
    private var loggedEvents = 0

    public init() {}

    public var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Starts intercepting scroll events. Requires Accessibility permission. Returns whether the
    /// event tap was actually created — it waits for the background thread to report back, so a
    /// caller learns about a failure (e.g. not trusted) instead of a silent no-op.
    @discardableResult
    public func start() -> Bool {
        lock.lock()
        if running { lock.unlock(); return true }
        running = true
        loggedEvents = 0
        lock.unlock()

        let ready = DispatchSemaphore(value: 0)
        var created = false
        let thread = Thread { [weak self] in
            self?.tapLoop(report: { ok in created = ok; ready.signal() })
        }
        thread.name = "ScrollReverser"
        thread.start()
        // Tap creation is near-instant; wait briefly so start() reflects the real outcome.
        _ = ready.wait(timeout: .now() + 2)
        if !created {
            lock.lock(); running = false; lock.unlock()
        }
        return created
    }

    public func stop() {
        lock.lock()
        running = false
        let runLoop = tapRunLoop
        tapRunLoop = nil
        lock.unlock()
        if let runLoop = runLoop { CFRunLoopStop(runLoop) }
    }

    private static let ownPID = Int64(getpid())

    private func tapLoop(report: (Bool) -> Void) {
        let mask = CGEventMask(1) << CGEventMask(CGEventType.scrollWheel.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
            return Unmanaged<ScrollReverser>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
        }
        // The session tap is the usual place; fall back to the HID tap if that one is refused.
        var location: CGEventTapLocation = .cgSessionEventTap
        var madeTap = CGEvent.tapCreate(tap: location, place: .headInsertEventTap,
                                        options: .defaultTap, eventsOfInterest: mask,
                                        callback: callback, userInfo: refcon)
        if madeTap == nil {
            location = .cghidEventTap
            madeTap = CGEvent.tapCreate(tap: location, place: .headInsertEventTap,
                                        options: .defaultTap, eventsOfInterest: mask,
                                        callback: callback, userInfo: refcon)
        }
        guard let tap = madeTap else {
            NSLog("[ScrollReverser] kon geen event-tap maken — Toegankelijkheid ontbreekt?")
            lock.lock(); running = false; lock.unlock()
            report(false)
            return
        }
        NSLog("[ScrollReverser] tap actief (%@)",
              location == .cgSessionEventTap ? "session" : "hid")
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
        report(true)
        if keepGoing { CFRunLoopRun() }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        CFMachPortInvalidate(tap)
        lock.lock()
        self.tap = nil
        lock.unlock()
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent> {
        switch type {
        case .scrollWheel:
            let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
            let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
            let before = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            // Leave the trackpad / Magic Mouse (continuous) untouched; only flip a notched wheel.
            guard continuous == 0 else {
                logSample(event, continuous: continuous, pid: pid, before: before, after: before, note: "overgeslagen: continu")
                return Unmanaged.passUnretained(event)
            }
            // Never flip the app's own posted scrolls (the motion engine) — only real hardware.
            guard pid != ScrollReverser.ownPID else {
                logSample(event, continuous: continuous, pid: pid, before: before, after: before, note: "overgeslagen: eigen")
                return Unmanaged.passUnretained(event)
            }
            invert(event)
            let after = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            logSample(event, continuous: continuous, pid: pid, before: before, after: after, note: "omgekeerd")
            return Unmanaged.passUnretained(event)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS can disable a slow or busy tap; bring it straight back.
            lock.lock()
            let tap = self.tap
            lock.unlock()
            if let tap = tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// Logs the first handful of scroll events, so Console shows whether the mouse is seen as
    /// continuous (and would be skipped), what scroll/momentum phase it carries (a trackpad has
    /// phases, a wheel does not), whether it is our own, and the delta before and after we flip it
    /// — so we can see the inversion really lands in the event. Decisive for debugging.
    private func logSample(_ event: CGEvent, continuous: Int64, pid: Int64,
                           before: Double, after: Double, note: String) {
        lock.lock()
        let n = loggedEvents
        if n < 12 { loggedEvents = n + 1 }
        lock.unlock()
        guard n < 12 else { return }
        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        NSLog("[ScrollReverser] scroll #%lld %@ continuous=%lld phase=%lld momentum=%lld pid=%lld delta %.3f->%.3f (eigen pid=%lld)",
              Int64(n + 1), note, continuous, phase, momentum, pid, before, after, ScrollReverser.ownPID)
    }

    /// Negates every scroll axis so the wheel scrolls the other way, across the line, pixel and
    /// fixed-point representations apps may read.
    private func invert(_ event: CGEvent) {
        let intAxes: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
                                       .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2]
        for field in intAxes {
            let v = event.getIntegerValueField(field)
            if v != 0 { event.setIntegerValueField(field, value: -v) }
        }
        let fixedAxes: [CGEventField] = [.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2]
        for field in fixedAxes {
            let v = event.getDoubleValueField(field)
            if v != 0 { event.setDoubleValueField(field, value: -v) }
        }
    }
}
#endif
