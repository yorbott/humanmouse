import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("welcomeShown") private var welcomeShown = false
    @State private var showWelcome = false

    var body: some View {
        NavigationView {
            Sidebar()
            MoveView()
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: toggleSidebar) {
                    Image(systemName: "sidebar.left")
                }
                .help("Zijbalk tonen of verbergen")
            }
        }
        .background(WindowAccessor { window in model.attach(window: window) })
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshTrust()
            model.refreshTraining()
        }
        .onAppear {
            if !welcomeShown && !LoginItem.launchedAtLogin { showWelcome = true }
        }
        .sheet(isPresented: $showWelcome, onDismiss: { welcomeShown = true }) {
            WelcomeView { showWelcome = false }
                .environmentObject(model)
        }
    }

    private func toggleSidebar() {
        NSApp.keyWindow?.firstResponder?.tryToPerform(#selector(NSSplitViewController.toggleSidebar(_:)), with: nil)
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var updater: Updater

    var body: some View {
        List {
            Section(header: Text("Gebruiken")) {
                NavigationLink(destination: MoveView(), tag: SidebarSection.move, selection: $model.section) {
                    Label("Bewegen", systemImage: "cursorarrow.motionlines")
                }
            }
            Section(header: Text("Jouw stijl")) {
                NavigationLink(destination: CalibrationView(), tag: SidebarSection.calibrate, selection: $model.section) {
                    Label("Kalibreren", systemImage: "scope")
                }
                NavigationLink(destination: AnalysisView(), tag: SidebarSection.analyse, selection: $model.section) {
                    Label("Analyse", systemImage: "chart.xyaxis.line")
                }
                NavigationLink(destination: BlindTestView(), tag: SidebarSection.blindTest, selection: $model.section) {
                    Label("Echt of nep", systemImage: "eye.square")
                }
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 200)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if updater.needsAttention {
                    UpdateCard(compact: true)
                        .padding(.horizontal, 10)
                        .padding(.top, 10)
                }
                idleFooter
            }
        }
    }

    /// Automatic movement at a glance, always in view.
    private var idleFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Automatisch").font(.callout.weight(.medium))
                Spacer()
                Toggle("Automatisch bewegen", isOn: $model.idleEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            HStack(spacing: 5) {
                Circle().fill(stateColor).frame(width: 6, height: 6)
                Text(stateText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            if model.hotKeyAvailable {
                KeyCaps(keys: HotKey.display)
                    .help("Zet automatisch bewegen aan of uit, vanuit elke app")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.05)))
        .padding(10)
    }

    private var stateColor: Color {
        if model.isRunning { return .green }
        return model.idleEnabled ? .indigo : .secondary
    }

    private var stateText: String {
        if model.isRunning { return model.idleActive ? "Beweegt nu" : "Demo loopt" }
        return model.idleEnabled ? "Na \(Int(model.idleMinutes)) min inactiviteit" : "Uit"
    }
}

/// Wraps a page: a scrollable column of readable width, the title in the toolbar and the
/// status strip at the bottom.
struct Page<Content: View>: View {
    var title: String
    var subtitle: String
    let content: Content

    init(_ title: String, subtitle: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                // Lazy: sections below the edge are built when you scroll to them, so opening
                // a page and redrawing the window only cost what is in view.
                LazyVStack(alignment: .leading, spacing: 24) {
                    content
                }
                .frame(maxWidth: Design.contentWidth, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            StatusBar()
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
    }
}

/// Shown once, on first launch: what the app does and the one permission it needs.
struct WelcomeView: View {
    @EnvironmentObject var model: AppModel
    var done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 84, height: 84)
                    .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
                Text("Welkom bij HumanMouse")
                    .font(.system(size: 26, weight: .bold))
                Text("Muisbewegingen die niet van echt te onderscheiden zijn.")
                    .foregroundColor(.secondary)
            }
            .padding(.top, 34)
            .padding(.bottom, 26)

            VStack(alignment: .leading, spacing: 18) {
                feature("cursorarrow.motionlines", .blue, "Beweegt als een mens",
                        "Snelheid, kleine correcties, trilling en de meetfrequentie van een echte muis.")
                feature("scope", .pink, "Leert jouw stijl",
                        "Kalibreer een paar minuten, dan bootst Mijn profiel jouw eigen bewegingen na.")
                feature("moon.zzz.fill", .indigo, "Automatisch als je weg bent",
                        "Na een paar minuten zonder muis of toetsenbord. Stopt zodra jij iets doet.")
                feature("menubar.rectangle", .teal, "Altijd bij de hand",
                        "Via het icoon in de menubalk, of met \(HotKey.display) vanuit elke app.")
            }
            .padding(.horizontal, 44)

            if !model.trusted {
                Callout(symbol: "hand.raised.fill", color: .orange,
                        text: "Om de muis te mogen bewegen heeft HumanMouse toestemming nodig onder Toegankelijkheid.")
                    .padding(.horizontal, 40)
                    .padding(.top, 22)
            }

            Spacer(minLength: 24)

            HStack {
                if !model.trusted {
                    Button("Geef toestemming…") {
                        model.refreshTrust(prompt: true)
                        model.openAccessibilitySettings()
                    }
                    .controlSize(.large)
                }
                Spacer()
                Button(action: done) {
                    Text("Aan de slag").frame(minWidth: 110)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 520, height: model.trusted ? 540 : 610)
    }

    private func feature(_ symbol: String, _ color: Color, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(color)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
