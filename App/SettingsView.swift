import SwiftUI

/// HumanMouse › Instellingen… (⌘,): app-wide choices that are not about one movement.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView {
            general
                .tabItem { Label("Algemeen", systemImage: "gearshape") }
        }
        .frame(width: 500)
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsSection("Opstarten") {
                ToggleRow("Start bij inloggen",
                          subtitle: "Opent HumanMouse zonder venster als je inlogt; het staat dan in de menubalk.",
                          isOn: $model.startAtLogin)
            }

            SettingsSection("Bediening") {
                SettingRow("Automatisch bewegen aan of uit",
                           subtitle: model.hotKeyAvailable ? "Werkt vanuit elke app." : "Deze sneltoets is al in gebruik door een andere app.",
                           subtitleColor: model.hotKeyAvailable ? .secondary : .orange) {
                    KeyCaps(keys: HotKey.display)
                }
                RowDivider()
                SettingRow("Start demo") { KeyCaps(keys: "⌘R") }
                RowDivider()
                SettingRow("Stop", subtitle: "Zelf de muis bewegen stopt ook.") { KeyCaps(keys: "⎋") }
            }

            SettingsSection("Toestemming") {
                SettingRow("Toegankelijkheid",
                           subtitle: model.trusted ? "HumanMouse mag de muis bewegen." : "Nodig om de muis te mogen bewegen.") {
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
        }
        .padding(20)
        .onAppear { model.refreshTrust() }
    }
}
