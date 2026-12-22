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

    private var dimming = false
    private var screenObserver: NSObjectProtocol?
    private var quitObserver: NSObjectProtocol?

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

    /// Lowers each display's white point to `1 - level`, so white comes out dimmer while black
    /// stays black — a straight dim of the whole output, across all Spaces and full-screen apps.
    private func applyGamma() {
        let scale = CGGammaValue(1.0 - level)
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &displays, &count) == .success else { return }
        for i in 0..<Int(count) {
            CGSetDisplayTransferByFormula(
                displays[i],
                0, scale, 1.0,   // red:   black point, white point, gamma
                0, scale, 1.0,   // green
                0, scale, 1.0)   // blue
        }
        dimming = true
    }

    /// Puts the displays back to their calibrated gamma.
    private func restore() {
        if dimming {
            CGDisplayRestoreColorSyncSettings()
            dimming = false
        }
        if let screenObserver = screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }

    private func installObservers() {
        if screenObserver == nil {
            // Adding, removing or rebuilding a display resets its gamma ramp — re-apply the dim.
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil, queue: .main) { [weak self] _ in
                    guard let self = self, self.enabled, self.level > 0.001 else { return }
                    self.applyGamma()
                }
        }
        if quitObserver == nil {
            // Gamma is a global display setting; guarantee it is restored when the app quits.
            quitObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil, queue: .main) { [weak self] _ in
                    if self?.dimming == true { CGDisplayRestoreColorSyncSettings() }
                }
        }
    }

    deinit {
        if dimming { CGDisplayRestoreColorSyncSettings() }
    }
}
