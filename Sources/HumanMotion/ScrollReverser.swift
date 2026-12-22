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
///
/// The tap runs on the main run loop, so all access happens on the main thread.
public final class ScrollReverser {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var running = false
    /// Logs the first handful of scroll events, so Console shows what the mouse actually sends.
    private var loggedEvents = 0

    public init() {}

    public var isRunning: Bool { running }

    /// Starts intercepting scroll events. Requires Accessibility permission. Returns whether the
    /// event tap was actually created, so a caller learns about a failure (e.g. not trusted)
    /// instead of a silent no-op. Call on the main thread.
    @discardableResult
    public func start() -> Bool {
        if running { return true }
        loggedEvents = 0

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
            return false
        }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        running = true
        NSLog("[ScrollReverser] tap actief (%@) op hoofd-runloop",
              location == .cgSessionEventTap ? "session" : "hid")
        return true
    }

    /// Stops intercepting. Call on the main thread.
    public func stop() {
        guard running else { return }
        running = false
        if let tap = tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap = tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
    }

    private static let ownPID = Int64(getpid())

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
            ScrollReverser.invert(event)
            let after = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            logSample(event, continuous: continuous, pid: pid, before: before, after: after, note: "omgekeerd")
            return Unmanaged.passUnretained(event)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS can disable a slow or busy tap; bring it straight back.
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
        guard loggedEvents < 12 else { return }
        loggedEvents += 1
        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        NSLog("[ScrollReverser] scroll #%lld %@ continuous=%lld phase=%lld momentum=%lld pid=%lld delta %.3f->%.3f (eigen pid=%lld)",
              Int64(loggedEvents), note, continuous, phase, momentum, pid, before, after, ScrollReverser.ownPID)
    }

    /// Negates every scroll axis so the wheel scrolls the other way, across the line, pixel and
    /// fixed-point representations apps may read.
    ///
    /// Read everything before writing anything, and write the line delta first: setting it makes
    /// macOS recompute the pixel and fixed-point deltas of that axis. Reading those afterwards
    /// yields already-negated values, and negating them again cancels the whole inversion.
    static func invert(_ event: CGEvent) {
        let axes: [(line: CGEventField, point: CGEventField, fixed: CGEventField)] = [
            (.scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1),
            (.scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2),
        ]
        for axis in axes {
            let line = event.getIntegerValueField(axis.line)
            let point = event.getIntegerValueField(axis.point)
            let fixed = event.getDoubleValueField(axis.fixed)
            event.setIntegerValueField(axis.line, value: -line)
            event.setIntegerValueField(axis.point, value: -point)
            event.setDoubleValueField(axis.fixed, value: -fixed)
        }
    }
}
#endif
