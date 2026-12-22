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
/// macOS holds every scroll, the trackpad's included, until an active tap answers. The tap
/// therefore has a high-priority thread of its own, so a busy main thread never makes scrolling
/// stutter, and an activity token keeps App Nap from slowing it down while no window is open.
///
/// Call start() and stop() on the main thread.
public final class ScrollReverser {
    /// What the tap thread needs. The thread keeps it alive until its run loop ends.
    private final class Tap {
        var port: CFMachPort?
        var runLoop: CFRunLoop?
    }

    private var tap: Tap?
    private var activity: NSObjectProtocol?

    public init() {}

    deinit { stop() }

    public var isRunning: Bool { tap != nil }

    /// Starts intercepting scroll events. Requires Accessibility permission. Returns whether the
    /// event tap was actually created, so a caller learns about a failure (e.g. not trusted)
    /// instead of a silent no-op.
    @discardableResult
    public func start() -> Bool {
        if isRunning { return true }
        let tap = Tap()
        let mask = CGEventMask(1) << CGEventMask(CGEventType.scrollWheel.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: mask,
                                           callback: { _, type, event, refcon in
            if let refcon = refcon {
                let tap = Unmanaged<Tap>.fromOpaque(refcon).takeUnretainedValue()
                ScrollReverser.handle(type, event, port: tap.port)
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(tap).toOpaque()) else { return false }
        tap.port = port

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            tap.runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            ready.signal()
            withExtendedLifetime(tap) { CFRunLoopRun() }
        }
        thread.name = "ScrollReverser"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()

        self.tap = tap
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Scrollrichting van de muis omkeren")
        return true
    }

    public func stop() {
        guard let tap = tap else { return }
        self.tap = nil
        // Invalidating the port also removes its source, so the run loop has nothing left to run.
        if let port = tap.port { CFMachPortInvalidate(port) }
        if let runLoop = tap.runLoop { CFRunLoopStop(runLoop) }
        if let activity = activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private static let ownPID = Int64(getpid())

    /// Runs on the tap thread for every scroll on the Mac: keep it short.
    private static func handle(_ type: CGEventType, _ event: CGEvent, port: CFMachPort?) {
        switch type {
        case .scrollWheel:
            // Leave the trackpad / Magic Mouse (continuous) untouched, and never flip the app's
            // own posted scrolls (the motion engine).
            guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0,
                  event.getIntegerValueField(.eventSourceUnixProcessID) != ownPID else { return }
            invert(event)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS can disable a slow or busy tap; bring it straight back.
            if let port = port { CGEvent.tapEnable(tap: port, enable: true) }
        default:
            break
        }
    }

    /// Negates every scroll axis so the wheel scrolls the other way, across the line, pixel and
    /// fixed-point representations apps may read.
    ///
    /// Read everything before writing anything, and write the line delta first: setting it makes
    /// macOS recompute the pixel and fixed-point deltas of that axis. Reading those afterwards
    /// yields already-negated values, and negating them again cancels the whole inversion.
    static func invert(_ event: CGEvent) {
        invert(event, line: .scrollWheelEventDeltaAxis1, point: .scrollWheelEventPointDeltaAxis1,
               fixed: .scrollWheelEventFixedPtDeltaAxis1)
        invert(event, line: .scrollWheelEventDeltaAxis2, point: .scrollWheelEventPointDeltaAxis2,
               fixed: .scrollWheelEventFixedPtDeltaAxis2)
    }

    private static func invert(_ event: CGEvent, line: CGEventField, point: CGEventField, fixed: CGEventField) {
        let lineDelta = event.getIntegerValueField(line)
        let pointDelta = event.getIntegerValueField(point)
        let fixedDelta = event.getDoubleValueField(fixed)
        event.setIntegerValueField(line, value: -lineDelta)
        event.setIntegerValueField(point, value: -pointDelta)
        event.setDoubleValueField(fixed, value: -fixedDelta)
    }
}
#endif
