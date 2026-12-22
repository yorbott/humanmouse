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
/// macOS holds every scroll, the trackpad's included, until an active tap answers. EventTap
/// therefore gives it a high-priority thread, so a busy main thread never makes scrolling
/// stutter, and an activity token keeps App Nap from slowing it down while no window is open.
///
/// Call start() and stop() on the main thread.
public final class ScrollReverser {
    private var tap: EventTap?
    private var activity: NSObjectProtocol?

    public init() {}

    deinit { stop() }

    public var isRunning: Bool { tap?.isEnabled == true }

    /// Starts intercepting scroll events. Requires Accessibility permission. Returns whether the
    /// event tap was actually created, so a caller learns about a failure (e.g. not trusted)
    /// instead of a silent no-op.
    @discardableResult
    public func start() -> Bool {
        if isRunning { return true }
        stop()  // a tap that macOS switched off does not come back by itself
        tap = EventTap([.scrollWheel], place: .headInsertEventTap, options: .defaultTap, name: "ScrollReverser") { _, event in
            ScrollReverser.handle(event)
        }
        guard tap != nil else { return false }
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Scrollrichting van de muis omkeren")
        return true
    }

    public func stop() {
        tap = nil
        if let activity = activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private static let ownPID = Int64(getpid())

    /// Runs on the tap thread for every scroll on the Mac: keep it short.
    private static func handle(_ event: CGEvent) {
        // Leave the trackpad / Magic Mouse (continuous) untouched, and never flip the app's own
        // posted scrolls (the motion engine).
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0,
              event.getIntegerValueField(.eventSourceUnixProcessID) != ownPID else { return }
        invert(event)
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
