import AppKit
import Combine
import CoreGraphics

/// Dims every display far below the hardware's dimmest backlight by lowering the display's
/// colour-output (gamma) ramp in software — for working at night without keeping someone awake.
/// The backlight cannot go below its own floor, so this darkens the output on top of it.
///
/// This works at the GPU output stage, so it dims *everything* the screen shows: every desktop
/// (Space), the menu bar, and full-screen video. A translucent overlay window cannot do that —
/// a window from a menu-bar app never joins another app's full-screen Space — which is why the
/// dim used to vanish over full-screen video. A cap keeps the output from going fully black, so
/// the control to turn it back up always stays visible.
///
/// Because it drives the same display gamma that Night Shift / f.lux use, it does not combine
/// with those: whichever ran last wins.
///
/// It publishes its own settings instead of going through AppModel: every step of the slider
/// would otherwise refresh the whole main window as well.
final class ScreenDimmer: ObservableObject {
    @Published var enabled = UserDefaults.standard.bool(forKey: "screenDimEnabled") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "screenDimEnabled")
            apply()
        }
    }
    /// How far to dim, 0…maxLevel. Defaults to a strong dim.
    @Published var level: Double = {
        min(max(UserDefaults.standard.object(forKey: "screenDimLevel") as? Double ?? 0.6, 0), ScreenDimmer.maxLevel)
    }() {
        didSet {
            UserDefaults.standard.set(level, forKey: "screenDimLevel")
            apply()
        }
    }

    /// A display's own calibrated colour curves, as they were before dimming.
    private struct Curves {
        var red: [CGGammaValue]
        var green: [CGGammaValue]
        var blue: [CGGammaValue]
    }

    private var dimming = false
    private var curves: [CGDirectDisplayID: Curves] = [:]
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    /// Darkest allowed dim (never fully black, so the screen stays just visible enough to
    /// turn it off again).
    static let maxLevel = 0.92

    /// The level as shown everywhere: a percentage of the darkest allowed dim.
    var percent: Int { Int((level / ScreenDimmer.maxLevel * 100).rounded()) }

    /// Scales every display's output down by `level` when enabled, and restores it when not.
    /// Runs by itself when a setting changes; call it once at launch to resume.
    func apply() {
        guard enabled, level > 0.001 else { restore(); return }
        applyGamma()
        installObservers()
    }

    /// Scales each display's own colour curves by `1 - level`, so everything comes out dimmer in
    /// the same colours — across all Spaces and full-screen apps.
    private func applyGamma() {
        let scale = CGGammaValue(1.0 - level)
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &displays, &count) == .success else { return }
        for display in displays.prefix(Int(count)) {
            // Read once, before this display is first dimmed: later it would be our own dim.
            if curves[display] == nil { curves[display] = ScreenDimmer.readCurves(display) }
            if let c = curves[display] {
                CGSetDisplayTransferByTable(display, UInt32(c.red.count), c.red.map { $0 * scale },
                                            c.green.map { $0 * scale }, c.blue.map { $0 * scale })
            } else {
                CGSetDisplayTransferByFormula(display, 0, scale, 1, 0, scale, 1, 0, scale, 1)
            }
        }
        dimming = true
    }

    private static func readCurves(_ display: CGDirectDisplayID) -> Curves? {
        let capacity = CGDisplayGammaTableCapacity(display)
        guard capacity > 1 else { return nil }
        var c = Curves(red: [CGGammaValue](repeating: 0, count: Int(capacity)),
                       green: [CGGammaValue](repeating: 0, count: Int(capacity)),
                       blue: [CGGammaValue](repeating: 0, count: Int(capacity)))
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(display, capacity, &c.red, &c.green, &c.blue, &count) == .success,
              count > 1, (c.red[Int(count) - 1] > 0.5) else { return nil }
        c.red.removeLast(Int(capacity - count))
        c.green.removeLast(Int(capacity - count))
        c.blue.removeLast(Int(capacity - count))
        return c
    }

    /// Puts the displays back to their calibrated gamma.
    private func restore() {
        if dimming {
            CGDisplayRestoreColorSyncSettings()
            dimming = false
        }
        curves = [:]
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers = []
    }

    private func installObservers() {
        guard observers.isEmpty else { return }
        func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping (ScreenDimmer) -> Void) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                if let self = self { action(self) }
            }
            observers.append((center, token))
        }
        // macOS puts the normal curves back when a display is added or changed, when the screen
        // wakes up and when you switch back to this user — often a moment after saying so.
        let workspace = NSWorkspace.shared.notificationCenter
        observe(.default, NSApplication.didChangeScreenParametersNotification) { $0.reapply() }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.reapply() }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.reapply() }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.reapply() }
        // Gamma is a global display setting; guarantee it is restored when the app quits.
        observe(.default, NSApplication.willTerminateNotification) { $0.restore() }
    }

    private func reapply() {
        for delay in [0, 1, 3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay)) { [weak self] in
                guard let self = self, self.dimming else { return }
                self.applyGamma()
            }
        }
    }

    deinit {
        if dimming { CGDisplayRestoreColorSyncSettings() }
    }
}
