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

    public init() {}

    public var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Starts intercepting scroll events. Requires Accessibility permission; returns false if the
    /// tap could not be created (e.g. not yet trusted), leaving the reverser off.
    @discardableResult
    public func start() -> Bool {
        lock.lock()
        if running { lock.unlock(); return true }
        running = true
        lock.unlock()
        let thread = Thread { [weak self] in self?.tapLoop() }
        thread.name = "ScrollReverser"
        thread.start()
        return true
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

    private func tapLoop() {
        let mask = CGEventMask(1) << CGEventMask(CGEventType.scrollWheel.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: { _, type, event, refcon in
            guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
            return Unmanaged<ScrollReverser>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
        }, userInfo: refcon) else {
            lock.lock(); running = false; lock.unlock()
            return
        }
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

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent> {
        switch type {
        case .scrollWheel:
            // Leave the trackpad / Magic Mouse (continuous) untouched; only flip a notched wheel.
            guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else {
                return Unmanaged.passUnretained(event)
            }
            // Never flip the app's own posted scrolls (the motion engine) — only real hardware.
            guard event.getIntegerValueField(.eventSourceUnixProcessID) != ScrollReverser.ownPID else {
                return Unmanaged.passUnretained(event)
            }
            invert(event)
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
