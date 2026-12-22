import SwiftUI

/// HumanMouse › Instellingen… (⌘,): app-wide choices that are not about one movement.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var dimmer: ScreenDimmer
    @EnvironmentObject var updater: Updater

    // Tabs, because all of it on one page is taller than a laptop screen.
    var body: some View {
        TabView(selection: $model.settingsTab) {
            page { general }
                .tabItem { Label("Algemeen", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            page { mouseAndScreen }
                .tabItem { Label("Muis en scherm", systemImage: "computermouse") }
                .tag(SettingsTab.mouseAndScreen)
            page { updatesSection }
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
                .tag(SettingsTab.updates)
            page { advanced }
                .tabItem { Label("Geavanceerd", systemImage: "slider.horizontal.3") }
                .tag(SettingsTab.advanced)
        }
        .frame(width: 500)
        .onAppear { model.refreshTrust() }
    }

    private func page<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 20) { content() }
            .padding(20)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var updatesSection: some View {
        SettingsSection("Updates",
                        footer: updater.signedAdHoc && updater.canUpdate
                            ? "Na een update kan macOS opnieuw om toestemming voor Toegankelijkheid vragen, omdat de app zonder vaste ondertekening wordt gebouwd."
                            : nil) {
            if updater.canUpdate {
                SettingRow("Versie", subtitle: "Gebouwd uit commit \(updater.currentCommit)\(checkedText)") {
                    Button("Zoek naar updates") { updater.check() }
                        .disabled(updater.isBusy)
                }
                RowDivider()
                UpdateCard(compact: false)
                    .padding(Design.rowPadding)
            } else {
                SettingRow("Bijwerken vanuit de app",
                           subtitle: "Bouw de app één keer opnieuw met make app in de map van HumanMouse; daarna kan hij zichzelf bijwerken.") {
                    EmptyView()
                }
            }
        }
    }

    private var checkedText: String {
        guard let date = updater.lastChecked else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "nl_NL")
        f.dateStyle = .none
        f.timeStyle = .short
        return " · gecontroleerd om \(f.string(from: date))"
    }

    @ViewBuilder
    private var general: some View {
        SettingsSection("Opstarten") {
            ToggleRow("Start bij inloggen",
                      subtitle: "Opent HumanMouse zonder venster als je inlogt; het staat dan in de menubalk.",
                      isOn: $model.startAtLogin)
        }

        SettingsSection("Toestemming") {
            SettingRow("Toegankelijkheid",
                       subtitle: model.trusted ? "HumanMouse mag de muis bewegen en je muiswiel omkeren."
                           : "Nodig om de muis te bewegen en je muiswiel om te keren.") {
                if model.trusted {
                    StatusPill(text: "Toegestaan", color: .green)
                } else {
                    Button("Open instellingen") {
                        model.refreshTrust(prompt: true)
                        model.openAccessibilitySettings()
                    }
                }
            }
        }

        SettingsSection("Sneltoetsen", footer: "De eerste twee werken vanuit elke app, de andere als HumanMouse voor je staat.") {
            shortcutRow("Automatisch bewegen aan of uit", key: .idle, available: model.hotKeyAvailable)
            RowDivider()
            shortcutRow("Scherm extra dimmen aan of uit", key: .dim, available: model.dimHotKeyAvailable)
            RowDivider()
            SettingRow("Start demo") { KeyCaps(keys: "⌘R") }
            RowDivider()
            SettingRow("Stop", subtitle: "Zelf de muis bewegen stopt ook.") { KeyCaps(keys: "⎋") }
        }
    }

    private func shortcutRow(_ title: String, key: HotKey.Key, available: Bool) -> some View {
        SettingRow(title, subtitle: available ? nil : "Deze sneltoets is al in gebruik door een andere app.",
                   subtitleColor: .orange) {
            KeyCaps(keys: key.display)
        }
    }

    @ViewBuilder
    private var mouseAndScreen: some View {
        SettingsSection("Muis",
                        footer: "Handig als macOS op ‘natuurlijk’ scrollen staat: je trackpad blijft zoals hij is, en een extern muiswiel scrollt de gewone kant op. Vereist Toegankelijkheid.") {
            ToggleRow("Extern muiswiel omkeren", isOn: $model.reverseMouseScroll)
        }

        SettingsSection("Scherm",
                        footer: "Maakt het beeld zelf donkerder, veel verder dan de dimste stand van je laptop. Werkt ook bij video op volledig scherm, maar niet samen met Night Shift."
                            + (model.dimHotKeyAvailable ? " Te donker om iets te zien? \(HotKey.Key.dim.display) zet het uit." : "")) {
            ToggleRow("Scherm extra dimmen", isOn: $dimmer.enabled)
            RowDivider()
            SettingRow("Hoe donker") {
                HStack(spacing: 8) {
                    Slider(value: $dimmer.level, in: 0...ScreenDimmer.maxLevel)
                        .frame(width: 160)
                    Text("\(dimmer.percent)%")
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
                .disabled(!dimmer.enabled)
            }
        }
    }

    private var advanced: some View {
        SettingsSection("Experimenteel",
                        footer: "Neemt eerst jou op, laat daarna de bot dezelfde bewegingen maken en vergelijkt de twee. De bot beweegt dan echt de muis. Vereist python3.") {
            ToggleRow("Vergelijk mens en bot",
                      subtitle: "Zet een blok ‘Vergelijk mens en bot’ onderaan Analyse.",
                      isOn: $model.compareEnabled)
        }
    }
}
