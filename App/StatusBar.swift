import AppKit
import Combine
import SwiftUI

/// Icon in the menu bar (top right, next to Control Center). A click opens a small panel
/// with the quick actions. Third-party apps cannot add modules to Control Center itself
/// before macOS 26, so this is the place for quick access.
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private weak var model: AppModel?
    private var cancellables = Set<AnyCancellable>()
    private var iconName = ""

    /// When the panel last appeared and went away, on the clock of NSEvent.timestamp.
    private var shownAt: TimeInterval = 0
    private var closedAt: TimeInterval = 0
    private var isAppearing = false
    private var holdsMenuBar = false
    /// How long a fresh panel ignores requests to close: a second, impatient click must not
    /// close what the first one just opened.
    private static let settleTime: TimeInterval = 0.2
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(model: AppModel) {
        self.model = model
        super.init()

        let panel = MenuBarPanel(close: { [weak self] in self?.popover.performClose(nil) })
            .environmentObject(model)
            .environmentObject(model.statusLine)
            .environmentObject(model.updater)
            .environmentObject(model.screenDimmer)
        popover.contentViewController = NSHostingController(rootView: panel)
        popover.behavior = .transient  // closes when you click elsewhere
        popover.animates = true
        popover.delegate = self

        if let button = item.button {
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: .leftMouseDown)  // on the press, not on the release
        }
        updateIcon()
        model.objectWillChange.merge(with: model.statusLine.objectWillChange)
            .sink { [weak self] _ in
                // objectWillChange fires before the change: read the new state afterwards.
                DispatchQueue.main.async { self?.updateIcon() }
            }
            .store(in: &cancellables)
        model.screenDimmer.$enabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateIcon() }
            .store(in: &cancellables)
        // These add or remove rows, so an open panel has to change size with them.
        Publishers.Merge3(model.$trusted.removeDuplicates().map { _ in () },
                          model.$isRunning.removeDuplicates().map { _ in () },
                          model.updater.$state.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                if let self = self, self.popover.isShown { self.sizePanel() }
            }
            .store(in: &cancellables)
        // Quitting from the panel does not close it first: never leave the menu bar held.
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.holdMenuBar(false) }
            .store(in: &cancellables)
        // Build the panel now, so the first click does not have to wait for it.
        DispatchQueue.main.async { [weak self] in self?.sizePanel() }
    }

    @objc private func togglePanel(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        // A click outside the panel closes it, and the icon counts as outside: do not let the
        // very click that closed the panel open it again.
        let clickedAt = NSApp.currentEvent?.timestamp ?? StatusBarController.now
        guard clickedAt > closedAt else { return }

        sizePanel()
        isAppearing = true
        shownAt = StatusBarController.now
        holdMenuBar(true)
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    /// The panel is fully on screen. Only now take the keyboard focus and check the permission:
    /// losing the focus makes macOS redraw the whole main window when that is open, which would
    /// otherwise hold up the panel and its animation.
    func popoverDidShow(_ notification: Notification) {
        isAppearing = false
        shownAt = StatusBarController.now
        popover.contentViewController?.view.window?.makeKey()
        model?.refreshTrust()
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        // The 2 s is a safety net, so the panel can never get stuck open.
        StatusBarController.now > shownAt + (isAppearing ? 2 : StatusBarController.settleTime)
    }

    func popoverWillClose(_ notification: Notification) {
        closedAt = StatusBarController.now
        holdMenuBar(false)
    }

    /// Keeps the menu bar in view while the panel is open. In full screen macOS slides it away
    /// as soon as the cursor leaves it, except while a menu is open, and it does not count a
    /// popover as one. These are the notifications a real menu sends.
    private func holdMenuBar(_ hold: Bool) {
        guard hold != holdsMenuBar else { return }
        holdsMenuBar = hold
        let name = hold ? "beginMenuTrackingNotification" : "endMenuTrackingNotification"
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.apple.HIToolbox." + name), object: nil, userInfo: nil, deliverImmediately: true)
    }

    private func sizePanel() {
        guard let view = popover.contentViewController?.view else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        if popover.contentSize != size { popover.contentSize = size }
    }

    private func updateIcon() {
        guard let model = model, let button = item.button else { return }
        let name = model.isRunning ? "cursorarrow.motionlines.click" : "cursorarrow.motionlines"
        if name != iconName {
            iconName = name
            let image = NSImage(systemSymbolName: name, accessibilityDescription: "HumanMouse")
            image?.isTemplate = true
            button.image = image
        }
        let active = model.activeFeatures
        button.appearsDisabled = !model.isRunning && active.isEmpty
        button.toolTip = "HumanMouse: " + (model.isRunning ? model.status
            : active.isEmpty ? "alles staat uit" : active.joined(separator: ", "))
    }
}

/// The panel that opens from the menu bar icon.
struct MenuBarPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var statusLine: StatusLine
    @EnvironmentObject var dimmer: ScreenDimmer
    var close: () -> Void

    private static let delays = [1, 2, 5, 10, 15, 30]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if !model.trusted {
                permissionNotice
            }

            if model.isRunning {
                stopButton
            }

            idleCard

            utilitiesCard

            UpdateCard(compact: true)

            HStack {
                Text("Profiel")
                    .foregroundColor(.secondary)
                Spacer()
                Picker("Profiel", selection: $model.choice) {
                    ForEach(ProfileChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(model.isRunning)
            }

            Divider()

            HStack(spacing: 14) {
                Button(action: { close(); model.showMainWindow() }) {
                    Label("Open venster", systemImage: "macwindow")
                }
                Button(action: { close(); model.openSettings() }) {
                    Label("Instellingen…", systemImage: "gearshape")
                }
                Spacer()
                Button(action: { NSApp.terminate(nil) }) {
                    Image(systemName: "power")
                }
                .help("Stop HumanMouse")
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .padding(16)
        .frame(width: 300)
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("HumanMouse")
                    .font(.headline)
                HStack(spacing: 5) {
                    Circle()
                        .fill(stateColor)
                        .frame(width: 7, height: 7)
                    Text(stateText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var permissionNotice: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text("Nog geen toestemming voor de muis.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Geef toestemming") { model.refreshTrust(prompt: true); model.openAccessibilitySettings() }
                .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
    }

    private var stopButton: some View {
        Button(action: { model.stop() }) {
            Label("Stop", systemImage: "stop.fill")
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(.red)
        .keyboardShortcut(.defaultAction)
    }

    private var idleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Automatisch bewegen").font(.body.weight(.medium))
                    HStack(spacing: 6) {
                        Text("Bij inactiviteit")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if model.hotKeyAvailable { KeyCaps(keys: HotKey.Key.idle.display) }
                    }
                }
                Spacer()
                Toggle("Automatisch bewegen", isOn: $model.idleEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Na hoeveel minuten")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Picker("Na hoeveel minuten", selection: delayBinding) {
                    ForEach(delayChoices, id: \.self) { minutes in
                        Text("\(minutes)").tag(minutes)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                HStack {
                    Text("Scherm wakker houden").font(.callout)
                    Spacer()
                    Toggle("Scherm wakker houden", isOn: $model.keepAwake)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(.top, 6)
                .help("Geen sluimer en geen schermbeveiliging zolang automatisch bewegen aanstaat")
            }
            .disabled(!model.idleEnabled)
            .opacity(model.idleEnabled ? 1 : 0.45)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private var utilitiesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Extern muiswiel omkeren").font(.body.weight(.medium))
                    Text("Trackpad blijft natuurlijk")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Toggle("Extern muiswiel omkeren", isOn: $model.reverseMouseScroll)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            Divider()

            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scherm extra dimmen").font(.body.weight(.medium))
                    if model.dimHotKeyAvailable {
                        KeyCaps(keys: HotKey.Key.dim.display)
                    } else {
                        Text("Donkerder dan de dimste stand")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                Toggle("Scherm extra dimmen", isOn: $dimmer.enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            HStack(spacing: 10) {
                Image(systemName: "sun.min")
                    .foregroundColor(.secondary)
                Slider(value: $dimmer.level, in: 0...ScreenDimmer.maxLevel)
                Text("\(dimmer.percent)%")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
                    .frame(width: 38, alignment: .trailing)
            }
            .disabled(!dimmer.enabled)
            .opacity(dimmer.enabled ? 1 : 0.45)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    // MARK: State

    /// The usual choices, plus the current wait when it was set to something else in the
    /// window (e.g. 3 or 20 min), so the picker always shows the real value.
    private var delayChoices: [Int] {
        let current = Int(model.idleMinutes)
        return MenuBarPanel.delays.contains(current) ? MenuBarPanel.delays : (MenuBarPanel.delays + [current]).sorted()
    }

    private var delayBinding: Binding<Int> {
        Binding(
            get: { Int(model.idleMinutes) },
            set: { model.idleMinutes = Double($0) })
    }

    private var stateColor: Color {
        if model.isRunning { return .green }
        if model.idleEnabled { return .indigo }
        return model.activeFeatures.isEmpty ? .secondary : .accentColor
    }

    private var stateText: String {
        if model.isRunning { return model.idleActive ? "Beweegt automatisch" : statusLine.text }
        let active = model.activeFeatures.joined(separator: " · ")
        return active.isEmpty ? "Alles staat uit" : active.prefix(1).uppercased() + String(active.dropFirst())
    }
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
