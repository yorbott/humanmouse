import SwiftUI

/// HumanMouse › Instellingen… (⌘,): app-wide choices that are not about one movement.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var dimmer: ScreenDimmer

    var body: some View {
        TabView {
            general
                .tabItem { Label("Algemeen", systemImage: "gearshape") }
        }
        .frame(width: 500)
    }

    @EnvironmentObject var updater: Updater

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

    private var general: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsSection("Opstarten") {
                ToggleRow("Start bij inloggen",
                          subtitle: "Opent HumanMouse zonder venster als je inlogt; het staat dan in de menubalk.",
                          isOn: $model.startAtLogin)
            }

            SettingsSection("Muis",
                            footer: "Keert alleen een extern muiswiel om; je trackpad houdt de ‘natuurlijke’ richting van macOS. Zet macOS-scrollen op natuurlijk en zet dit aan voor normaal muiswiel-scrollen. Vereist Toegankelijkheid.") {
                ToggleRow("Extern muiswiel omkeren",
                          subtitle: "Muiswiel scrollt ‘normaal’, trackpad blijft ‘natuurlijk’.",
                          isOn: $model.reverseMouseScroll)
            }

            SettingsSection("Scherm",
                            footer: "Maakt het beeld zelf donkerder, veel verder dan de dimste helderheid van je laptop — voor ’s nachts. Werkt ook bij video op volledig scherm, maar niet samen met Night Shift.") {
                ToggleRow("Extra dimmen",
                          subtitle: "Donkerder dan de dimste stand van je laptop.",
                          isOn: $dimmer.enabled)
                RowDivider()
                SettingRow("Hoe donker", subtitle: "Sleep naar rechts voor donkerder.") {
                    HStack(spacing: 8) {
                        Slider(value: $dimmer.level, in: 0...ScreenDimmer.maxLevel)
                            .frame(width: 160)
                        Text("\(Int(dimmer.level / ScreenDimmer.maxLevel * 100))%")
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                    .disabled(!dimmer.enabled)
                }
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

            updatesSection

            SettingsSection("Experimenteel",
                            footer: "Vergelijkt je eigen muis met de bot: neemt eerst jou op, dan de bot, en draait het analysescript detect_tells.py op beide. De bot beweegt dan echt de muis en er wordt python3 aangeroepen.") {
                ToggleRow("Vergelijk mens en bot",
                          subtitle: "Zet een knop ‘Start vergelijking’ op het Analyse-scherm.",
                          isOn: $model.compareEnabled)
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
