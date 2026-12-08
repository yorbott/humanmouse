import AppKit
import Combine
import SwiftUI

/// Icon in the menu bar (top right, next to Control Center) with quick actions.
/// Third-party apps cannot add modules to Control Center itself before macOS 26,
/// so this is the place for quick access.
final class StatusBarController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private weak var model: AppModel?
    private var cancellables = Set<AnyCancellable>()

    init(model: AppModel) {
        self.model = model
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        updateIcon()
        model.objectWillChange
            .sink { [weak self] _ in
                // objectWillChange fires before the change: read the new state afterwards.
                DispatchQueue.main.async { self?.updateIcon() }
            }
            .store(in: &cancellables)
    }

    private func updateIcon() {
        guard let model = model, let button = item.button else { return }
        let name = model.isRunning ? "cursorarrow.motionlines.click" : "cursorarrow.motionlines"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "HumanMouse")
        image?.isTemplate = true
        button.image = image
        button.appearsDisabled = !model.isRunning && !model.idleEnabled
        button.toolTip = model.isRunning ? "HumanMouse: \(model.status)"
            : model.idleEnabled ? "HumanMouse: wacht op inactiviteit (\(Int(model.idleMinutes)) min)"
            : "HumanMouse"
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let model = model else { return }

        let header = NSMenuItem(title: model.isRunning ? model.status : "HumanMouse", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        if model.isRunning {
            add(to: menu, "Stop", #selector(stop))
        } else {
            add(to: menu, "Start demo (\(model.demoCount) bewegingen)", #selector(demo))
        }

        let idle = add(to: menu, "Automatisch bij inactiviteit", #selector(toggleIdle))
        idle.state = model.idleEnabled ? .on : .off

        let delays = NSMenu()
        for minutes in [1, 2, 5, 10, 15, 30] {
            let option = add(to: delays, "\(minutes) min", #selector(setDelay(_:)))
            option.tag = minutes
            option.state = Int(model.idleMinutes) == minutes ? .on : .off
        }
        let delayItem = NSMenuItem(title: "Wachttijd: \(Int(model.idleMinutes)) min", action: nil, keyEquivalent: "")
        delayItem.submenu = delays
        menu.addItem(delayItem)

        let profiles = NSMenu()
        for choice in ProfileChoice.allCases {
            let option = add(to: profiles, choice.title, #selector(setProfile(_:)))
            option.representedObject = choice.rawValue
            option.state = model.choice == choice ? .on : .off
            if choice == .mine && model.personal == nil { option.isEnabled = false }
        }
        let profileItem = NSMenuItem(title: "Profiel: \(model.choice.title)", action: nil, keyEquivalent: "")
        profileItem.submenu = profiles
        menu.addItem(profileItem)

        menu.addItem(.separator())
        add(to: menu, "Open HumanMouse…", #selector(openWindow))
        add(to: menu, "Stop HumanMouse", #selector(quit), key: "q")
    }

    @discardableResult
    private func add(to menu: NSMenu, _ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.target = self
        menu.addItem(menuItem)
        return menuItem
    }

    @objc private func stop() { model?.stop() }
    @objc private func demo() { model?.runDemo() }
    @objc private func toggleIdle() { model?.idleEnabled.toggle() }
    @objc private func setDelay(_ sender: NSMenuItem) { model?.idleMinutes = Double(sender.tag) }

    @objc private func setProfile(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let choice = ProfileChoice(rawValue: raw) {
            model?.choice = choice
        }
    }

    @objc private func openWindow() { model?.showMainWindow() }
    @objc private func quit() { NSApp.terminate(nil) }
}

/// Hands the SwiftUI window to the model, so the menu bar can bring it back after closing.
struct WindowAccessor: NSViewRepresentable {
    var onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window { onWindow(window) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
