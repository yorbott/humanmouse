import SwiftUI

// Built with `make app` (plain swiftc, no SwiftPM). Targets macOS 12+.
@main
struct HumanMouseApp: App {
    @StateObject private var model: AppModel
    @StateObject private var calibration: CalibrationModel

    init() {
        let app = AppModel()
        _model = StateObject(wrappedValue: app)
        _calibration = StateObject(wrappedValue: CalibrationModel(app: app))
    }

    var body: some Scene {
        WindowGroup("HumanMouse") {
            ContentView()
                .environmentObject(model)
                .environmentObject(calibration)
                .frame(minWidth: 940, minHeight: 660)
        }
        .commands {
            SidebarCommands()
        }
    }
}
