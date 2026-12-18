import AppKit

/// Dims the screen far below the hardware's dimmest backlight by laying a translucent black
/// window over every display — for working at night without keeping someone awake. The backlight
/// cannot go below its own floor, so this darkens on top of it in software.
///
/// Each overlay sits above everything (menu bar included) but lets clicks, keys and the cursor
/// pass straight through, so you keep using the Mac normally. A cap keeps the screen from going
/// fully black, so you can always find the control to turn it back up.
final class ScreenDimmer {
    private var windows: [NSWindow] = []
    private var observer: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var active = false
    private var level = 0.0

    /// Darkest allowed overlay (never fully black, so the screen stays just visible enough to
    /// turn it off again).
    static let maxLevel = 0.92

    /// Applies the dim: a black overlay at `level` (0…maxLevel) on every screen when `active`.
    func set(active: Bool, level: Double) {
        self.active = active
        self.level = min(max(level, 0), ScreenDimmer.maxLevel)
        apply()
    }

    private func apply() {
        guard active, level > 0.001 else { teardown(); return }
        // Only rebuild when the set of screens changed; a level change just restyles the overlays,
        // so dragging the slider does not thrash windows.
        if windows.count != NSScreen.screens.count {
            rebuildWindows()
        }
        for window in windows { window.alphaValue = level }
        if observer == nil {
            // Rebuild when displays are added, removed or rearranged, or resolution changes.
            observer = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil, queue: .main) { [weak self] _ in self?.apply() }
        }
        if spaceObserver == nil {
            // .canJoinAllSpaces carries the overlay to other desktops, but above a native-fullscreen
            // app (its own Space) the overlay must re-assert itself to the front after each switch.
            spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil, queue: .main) { [weak self] _ in self?.reassertFront() }
        }
    }

    /// Re-orders the overlays to the front without rebuilding them, so they stay on top after a
    /// Space switch or when a fullscreen app takes over its own Space.
    private func reassertFront() {
        guard active, level > 0.001 else { return }
        for window in windows { window.orderFrontRegardless() }
    }

    private func rebuildWindows() {
        teardownWindows()
        for screen in NSScreen.screens {
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless,
                                  backing: .buffered, defer: false, screen: screen)
            window.isReleasedWhenClosed = false
            window.backgroundColor = .black
            window.isOpaque = false
            window.hasShadow = false
            window.ignoresMouseEvents = true          // clicks and the cursor pass through
            window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))  // above the menu bar
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            windows.append(window)
        }
    }

    private func teardownWindows() {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
    }

    private func teardown() {
        teardownWindows()
        if let observer = observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        if let spaceObserver = spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
    }
}
