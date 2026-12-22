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
    /// Diagnostic only: a listen-only tap behind ours, showing what other apps really receive.
    private var arrivalTap: CFMachPort?
    private var arrivalSource: CFRunLoopSource?
    private var loggedWheel = 0
    private var loggedContinuous = 0
    private var loggedArrivals = 0

    public init() {}

    public var isRunning: Bool { running }

    /// Starts intercepting scroll events. Requires Accessibility permission. Returns whether the
    /// event tap was actually created, so a caller learns about a failure (e.g. not trusted)
    /// instead of a silent no-op. Call on the main thread.
    @discardableResult
    public func start() -> Bool {
        if running { return true }
        loggedWheel = 0
        loggedContinuous = 0
        loggedArrivals = 0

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
            ScrollReverser.log("kon geen event-tap maken")
            return false
        }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        running = true
        ScrollReverser.log("tap actief (\(location == .cgSessionEventTap ? "session" : "hid"))")
        startArrivalTap(mask: mask)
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
        if let source = arrivalSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap = arrivalTap { CFMachPortInvalidate(tap) }
        arrivalTap = nil
        arrivalSource = nil
        ScrollReverser.log("gestopt")
    }

    private static let ownPID = Int64(getpid())

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent> {
        switch type {
        case .scrollWheel:
            // Leave the trackpad / Magic Mouse (continuous) untouched; only flip a notched wheel.
            guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else {
                if loggedContinuous < 4 {
                    loggedContinuous += 1
                    ScrollReverser.log("trackpad, ongemoeid: \(ScrollReverser.describe(event))")
                }
                return Unmanaged.passUnretained(event)
            }
            // Never flip the app's own posted scrolls (the motion engine) — only real hardware.
            guard event.getIntegerValueField(.eventSourceUnixProcessID) != ScrollReverser.ownPID else {
                return Unmanaged.passUnretained(event)
            }
            let before = ScrollReverser.describe(event)
            ScrollReverser.invert(event)
            if loggedWheel < 12 {
                loggedWheel += 1
                ScrollReverser.log("muiswiel: \(before) -> \(ScrollReverser.describe(event))")
            }
            return Unmanaged.passUnretained(event)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS can disable a slow or busy tap; bring it straight back.
            ScrollReverser.log("tap door macOS uitgezet, weer aangezet")
            if let tap = tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    // MARK: Diagnostics

    private func startArrivalTap(mask: CGEventMask) {
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            if type == .scrollWheel, let refcon = refcon {
                Unmanaged<ScrollReverser>.fromOpaque(refcon).takeUnretainedValue().logArrival(event)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap,
                                          options: .listenOnly, eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            ScrollReverser.log("geen meeluister-tap")
            return
        }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        arrivalTap = tap
        arrivalSource = source
    }

    private func logArrival(_ event: CGEvent) {
        guard loggedArrivals < 12, event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return }
        loggedArrivals += 1
        ScrollReverser.log("   komt aan bij apps: \(ScrollReverser.describe(event))")
    }

    private static func describe(_ event: CGEvent) -> String {
        let line = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let point = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        return "regel=\(line) pixel=\(point) fixed=\(String(format: "%.3f", fixed))"
    }

    /// Where the diagnostics go; rewritten on every launch.
    public static let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/HumanMouse-scroll.log")
    private static var logText = ""

    /// Appends a line to the diagnostics file. Call on the main thread.
    public static func log(_ message: String) {
        logText += "\(Date()) \(message)\n"
        try? logText.write(to: logURL, atomically: true, encoding: .utf8)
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
