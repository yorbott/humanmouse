import SwiftUI

// Built with `make app` (plain swiftc, no SwiftPM). Targets macOS 12+.
@main
struct HumanMouseApp: App {
    @StateObject private var model: AppModel
    @StateObject private var calibration: CalibrationModel
    @StateObject private var blindTest = BlindTestModel()

    init() {
        let app = AppModel()
        _model = StateObject(wrappedValue: app)
        _calibration = StateObject(wrappedValue: CalibrationModel(app: app))
        // After launch: the menu bar icon, which keeps working when the window is closed.
        DispatchQueue.main.async { app.installStatusItem() }
    }

    var body: some Scene {
        WindowGroup("HumanMouse") {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.statusLine)
                .environmentObject(model.preview)
                .environmentObject(calibration)
                .environmentObject(blindTest)
                .environmentObject(model.updater)
                .frame(minWidth: 900, minHeight: 640)
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            SidebarCommands()
            CommandGroup(after: .appInfo) {
                Button("Zoek naar updates…") {
                    model.settingsTab = .updates
                    model.updater.check()
                    model.openSettings()
                }
                .disabled(!model.updater.canUpdate)
            }
            // One main window: the menu bar brings it back after closing.
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .sidebar) {
                Divider()
                Button("Bewegen") { model.section = .move }
                    .keyboardShortcut("1")
                Button("Kalibreren") { model.section = .calibrate }
                    .keyboardShortcut("2")
                Button("Analyse") { model.section = .analyse }
                    .keyboardShortcut("3")
                Button("Echt of nep") { model.section = .blindTest }
                    .keyboardShortcut("4")
                Divider()
            }
            CommandMenu("Bewegen") {
                Button("Start demo") { model.runDemo() }
                    .keyboardShortcut("r")
                    .disabled(model.isRunning || !model.trusted)
                Button("Stop") { model.stop() }
                    .keyboardShortcut(".")
                    .disabled(!model.isRunning)
                Divider()
                Button(model.idleEnabled ? "Zet automatisch bewegen uit" : "Zet automatisch bewegen aan") {
                    model.idleEnabled.toggle()
                }
            }
        }

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(model.screenDimmer)
                .environmentObject(model.updater)
        }
    }
}
