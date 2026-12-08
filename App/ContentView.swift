import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationView {
            List {
                NavigationLink(destination: MoveView(), tag: SidebarSection.move, selection: $model.section) {
                    Label("Bewegen", systemImage: "cursorarrow.motionlines")
                }
                NavigationLink(destination: CalibrationView(), tag: SidebarSection.calibrate, selection: $model.section) {
                    Label("Kalibreren", systemImage: "scope")
                }
                NavigationLink(destination: AnalysisView(), tag: SidebarSection.analyse, selection: $model.section) {
                    Label("Analyse", systemImage: "waveform.path.ecg")
                }
                NavigationLink(destination: BlindTestView(), tag: SidebarSection.blindTest, selection: $model.section) {
                    Label("Echt of nep", systemImage: "questionmark.square.dashed")
                }
            }
            .listStyle(.sidebar)
            .frame(minWidth: 180)

            MoveView()
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: toggleSidebar) {
                    Image(systemName: "sidebar.left")
                }
                .help("Zijbalk tonen/verbergen")
            }
        }
        .background(WindowAccessor { window in model.attach(window: window) })
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshTrust()
        }
    }

    private func toggleSidebar() {
        NSApp.keyWindow?.firstResponder?.tryToPerform(#selector(NSSplitViewController.toggleSidebar(_:)), with: nil)
    }
}

/// Wraps a page: scrollable content with the status bar pinned to the bottom.
struct Page<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    content
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            StatusBar()
        }
    }
}
