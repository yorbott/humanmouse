#if os(macOS)
import CoreGraphics
import Foundation

/// A CGEventTap on a high-priority thread of its own. macOS holds every event of an active
/// tap until the handler returns, so it must never wait for a busy main thread.
final class EventTap {
    /// What the tap thread needs. The thread keeps it alive until its run loop ends.
    private final class Context {
        let handler: (CGEventType, CGEvent) -> Void
        var port: CFMachPort?
        var runLoop: CFRunLoop?

        init(handler: @escaping (CGEventType, CGEvent) -> Void) { self.handler = handler }
    }

    private let context: Context

    /// nil when macOS refuses the tap (no Accessibility permission). The handler runs on the
    /// tap's thread; with `options: .defaultTap` it may change the event.
    init?(_ types: [CGEventType], place: CGEventTapPlacement, options: CGEventTapOptions, name: String,
          handler: @escaping (CGEventType, CGEvent) -> Void) {
        let context = Context(handler: handler)
        self.context = context
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: place, options: options,
                                           eventsOfInterest: mask, callback: { _, type, event, refcon in
            if let refcon = refcon {
                let context = Unmanaged<Context>.fromOpaque(refcon).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    // macOS can disable a slow or busy tap; bring it straight back.
                    if let port = context.port { CGEvent.tapEnable(tap: port, enable: true) }
                } else {
                    context.handler(type, event)
                }
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(context).toOpaque()) else { return nil }
        context.port = port

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            context.runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            ready.signal()
            withExtendedLifetime(context) { CFRunLoopRun() }
        }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    /// False once macOS switched the tap off for good, e.g. after the permission was withdrawn.
    var isEnabled: Bool { context.port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    deinit {
        // Invalidating the port also removes its source, so the run loop has nothing left to run.
        if let port = context.port { CFMachPortInvalidate(port) }
        if let runLoop = context.runLoop { CFRunLoopStop(runLoop) }
    }
}

/// Notices when a real mouse or trackpad moves the pointer, also slowly and also while this
/// program is moving it. Comparing the pointer with where we put it cannot do that: every
/// movement we post puts it back, which hides anything but a quick flick.
final class HandWatch {
    /// Marks our own events, on top of the process id they carry.
    static let ownMark: Int64 = 0x484D_4F55  // "HMOU"

    private let lock = NSLock()
    private var detector = HandDetector()
    private var tap: EventTap?
    private let armedAt: UInt64

    /// `grace`: seconds in which the hand may still come to rest. You often start a movement by
    /// clicking a button, and the mouse is then still in your moving hand.
    init?(grace: Double = 1) {
        armedAt = DispatchTime.now().uptimeNanoseconds + UInt64(grace * 1e9)
        let own = Int64(getpid())
        tap = EventTap([.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged],
                       place: .tailAppendEventTap, options: .listenOnly, name: "HandWatch") { [weak self] _, event in
            guard event.getIntegerValueField(.eventSourceUnixProcessID) != own,
                  event.getIntegerValueField(.eventSourceUserData) != HandWatch.ownMark else { return }
            self?.moved(by: abs(event.getIntegerValueField(.mouseEventDeltaX)) + abs(event.getIntegerValueField(.mouseEventDeltaY)))
        }
        if tap == nil { return nil }
    }

    private func moved(by distance: Int64) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now >= armedAt else { return }
        lock.lock()
        detector.moved(by: Double(distance), at: Double(now) / 1e9)
        lock.unlock()
    }

    var handIsBack: Bool { lock.lock(); defer { lock.unlock() }; return detector.isBack }

    func reset() { lock.lock(); detector = HandDetector(); lock.unlock() }
}
#endif
