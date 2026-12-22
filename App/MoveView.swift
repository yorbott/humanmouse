import SwiftUI

struct MoveView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("showRandomness") private var showRandomness = false
    @State private var confirmClicks = false

    var body: some View {
        Page("Bewegen", subtitle: "Beweeg de cursor zoals een mens") {
            if !model.trusted {
                PermissionBanner()
            }
            idleSection
            behaviourSection
            profileSection
            hero
            randomnessSection
            pointSection
        }
        .alert("Echt laten klikken?", isPresented: $confirmClicks) {
            Button("Zet aan") { withAnimation(.easeInOut(duration: 0.2)) { model.allowClicks = true } }
            Button("Annuleer", role: .cancel) {}
        } message: {
            Text("HumanMouse klikt dan echt op wat er toevallig onder de cursor staat, ook als je weg bent. Een klik kan iets openen, versturen of sluiten. De menubalk en het Dock worden overgeslagen.")
        }
        // The model redraws the preview itself when a setting changes (also from the menu bar).
        .onAppear {
            if model.preview.lines.isEmpty { model.regeneratePreview() }
        }
    }

    // MARK: Preview and demo

    private var hero: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                PreviewPlot(targetWidth: model.targetWidth)
                    .frame(height: 230)
                Button(action: { withAnimation(.easeInOut(duration: 0.25)) { model.regeneratePreview() } }) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Nieuw voorbeeld")
                .padding(10)
            }
            .padding(12)

            Divider()

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Voorbeeld: vijf keer dezelfde beweging")
                        .font(.callout.weight(.medium))
                    Text("Elke stip is één muismeting. Ver uit elkaar is snel, dicht op elkaar is langzaam.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Stepper("\(model.demoCount) bewegingen", value: $model.demoCount, in: 1...50)
                    .monospacedDigit()
                    .fixedSize()
                    .disabled(model.isRunning)
                Button(action: { model.isRunning ? model.stop() : model.runDemo() }) {
                    Label(model.isRunning ? "Stop" : "Start demo", systemImage: model.isRunning ? "stop.fill" : "play.fill")
                        .frame(minWidth: 96)
                }
                .buttonStyle(.borderedProminent)
                .tint(model.isRunning ? .red : .accentColor)
                .controlSize(.large)
                .disabled(!model.trusted && !model.isRunning)
            }
            .padding(Design.rowPadding)
            .padding(.vertical, 2)
        }
        .card()
    }

    // MARK: Profile

    private var profileSection: some View {
        SettingsSection("Profiel") {
            Group {
            SettingRow("Bewegingsstijl",
                       subtitle: model.choice == .mine && model.personal == nil
                           ? "Je hebt nog geen eigen profiel. Maak er een via Kalibreren."
                           : profileDescription,
                       subtitleColor: model.choice == .mine && model.personal == nil ? .orange : .secondary) {
                Picker("Bewegingsstijl", selection: $model.choice) {
                    ForEach(ProfileChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            RowDivider()
            SliderRow(title: "Tempo", value: $model.speed, range: 0.5...2, format: "%.2f×")
            RowDivider()
            SliderRow(title: "Doelgrootte", value: $model.targetWidth, range: 8...160, format: "%.0f pt")
            }
            RowDivider()
            ToggleRow("Linkshandig",
                      subtitle: model.choice == .mine ? "Komt uit je eigen profiel." : "Spiegelt de natuurlijke boog van de beweging.",
                      isOn: leftHandedBinding)
                .disabled(model.choice == .mine)
            RowDivider()
            ToggleRow("Eigen meetfrequentie", subtitle: "Hoe vaak de nagebootste muis zijn positie doorgeeft.",
                      isOn: $model.useCustomRate.animation(.easeInOut(duration: 0.2)))
            if model.useCustomRate {
                RowDivider()
                SliderRow(title: "Frequentie", value: $model.rate, range: 60...1000, format: "%.0f Hz")
            }
        }
    }

    /// With Mijn profiel the hand comes from your profile: show that, not the setting.
    private var leftHandedBinding: Binding<Bool> {
        Binding(
            get: { model.choice == .mine ? (model.personal?.handedness ?? 1) < 0 : model.leftHanded },
            set: { model.leftHanded = $0 })
    }

    // MARK: Randomness

    /// Folded away: few people need these, and the defaults are good.
    private var randomnessSection: some View {
        SettingsSection("Willekeur",
                        footer: showRandomness ? "Het voorbeeld hierboven toont vijf momenten met deze instellingen." : nil,
                        trailing: showRandomness ? AnyView(
                            Button("Standaard") { withAnimation { model.resetRandomness() } }
                                .disabled(model.randomnessIsDefault)
                                .help("Zet alle schuifregelaars voor willekeur terug")) : nil) {
            SettingRow("Hoeveel alles varieert",
                       subtitle: model.randomnessIsDefault && model.slowVariation ? "Staat op de standaardwaarden." : "Door jou aangepast.") {
                Button(showRandomness ? "Verberg" : "Pas aan") {
                    withAnimation(.easeInOut(duration: 0.2)) { showRandomness.toggle() }
                }
            }
            if showRandomness {
                RowDivider()
                randomnessRows
            }
        }
    }

    @ViewBuilder
    private var randomnessRows: some View {
        ToggleRow("Langzaam schommelen",
                  subtitle: "Tempo en nauwkeurigheid dwalen rond de ingestelde waarden, zoals aandacht en vermoeidheid wisselen.",
                  isOn: $model.slowVariation.animation(.easeInOut(duration: 0.2)))
        Group {
            RowDivider()
            SliderRow(title: "Tempo", value: $model.tempoDrift, range: 0...0.6,
                      display: MoveView.plusMinus,
                      help: "Hoe ver het tempo van de ingestelde waarde afdwaalt (typisch, soms tot drie keer zo ver)")
            RowDivider()
            SliderRow(title: "Doelgrootte", value: $model.sizeDrift, range: 0...1,
                      display: MoveView.plusMinus,
                      help: "Hoe ver de nauwkeurigheid afdwaalt: een groter doel betekent slordiger mikken")
            RowDivider()
            SliderRow(title: "Verandert over", value: $model.driftSeconds, range: 5...300,
                      display: { "\(Int($0.rounded())) s" },
                      help: "Hoe lang het duurt voor het tempo merkbaar anders is; de doelgrootte neemt twee keer zo lang")
            RowDivider()
            SliderRow(title: "Grilligheid", value: $model.driftRestless, range: 0...1.5,
                      display: { $0 < 0.01 ? "gelijkmatig" : String(format: "%.1f–%.1f×", exp(-$0), exp($0)) },
                      help: "Hoe sterk het tempo van die verandering zelf wisselt: rustige stukken en onrustige momenten")
        }
        .disabled(!model.slowVariation)
        .opacity(model.slowVariation ? 1 : 0.5)
        RowDivider()
        SliderRow(title: "Tempo per beweging", value: $model.moveTempoSpread, range: 0...0.5,
                  display: { $0 < 0.005 ? "uit" : MoveView.plusMinus($0) },
                  help: "Extra verschil in tempo van de ene beweging op de andere, bovenop het schommelen")
        RowDivider()
        SliderRow(title: "Spreiding doelgrootte", value: $model.widthSpread, range: 1...12,
                  display: { _ in "\(Int(model.wanderWidths.lowerBound))–\(Int(model.wanderWidths.upperBound)) pt" },
                  help: "Van het kleinste tot het grootste doel bij de demo en automatisch bewegen, rond de ingestelde doelgrootte")
    }

    /// A log-scale spread as a percentage, e.g. 0.12 → ±13%.
    static func plusMinus(_ sd: Double) -> String {
        sd < 0.005 ? "uit" : "±\(Int(((exp(sd) - 1) * 100).rounded()))%"
    }

    private var profileDescription: String {
        switch model.choice {
        case .standard: return "Een gemiddelde gebruiker met een gewone muis."
        case .relaxed: return "Rustig en ontspannen, rondere banen."
        case .precise: return "Zorgvuldig werk, meer kleine correcties."
        case .fast: return "Snel en zelfverzekerd, schiet vaker iets voorbij."
        case .trackpad: return "Ingebouwd trackpad, lange afstanden in meerdere vegen."
        case .mine: return "Nagebootst uit \(model.savedMovementCount) van je eigen bewegingen."
        }
    }

    // MARK: Automatic

    private var idleSection: some View {
        SettingsSection("Automatisch bewegen",
                        footer: "Beweegt af en toe zoals iemand achter de computer, over al je schermen. Stopt zodra je de muis of het toetsenbord aanraakt, en blijft werken als het venster dicht is.",
                        trailing: model.idleActive ? AnyView(StatusPill(text: "Nu actief", color: .green)) : nil) {
            SettingRow("Beweeg als ik niet actief ben",
                       subtitle: model.hotKeyAvailable ? "Aan of uit vanuit elke app met \(HotKey.Key.idle.display)." : nil) {
                Toggle("Beweeg als ik niet actief ben", isOn: $model.idleEnabled.animation(.easeInOut(duration: 0.2)))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            RowDivider()
            SettingRow("Wachttijd", subtitle: "Zonder muis of toetsenbord.") {
                Stepper("\(Int(model.idleMinutes)) min", value: $model.idleMinutes, in: 1...60, step: 1)
                    .monospacedDigit()
                    .fixedSize()
            }
            .disabled(!model.idleEnabled)
            RowDivider()
            ToggleRow("Scherm wakker houden",
                      subtitle: model.keepAwake
                          ? "Geen sluimer en geen schermbeveiliging, ook niet tijdens de wachttijd. Je Mac vergrendelt dan ook niet vanzelf."
                          : "Stopt met bewegen als je scherm zou gaan sluimeren, zodat dat gewoon kan gebeuren.",
                      isOn: $model.keepAwake)
                .disabled(!model.idleEnabled)
            RowDivider()
            ToggleRow("Niet tijdens video",
                      subtitle: "Wacht met bewegen zolang een andere app het scherm aanhoudt, zoals bij een film of een videogesprek.",
                      isOn: $model.pauseDuringVideo)
                .disabled(!model.idleEnabled)
        }
    }

    // MARK: Behaviour

    private var behaviourSection: some View {
        SettingsSection("Gedrag", footer: "Geldt voor de demo en voor automatisch bewegen. Klikken en scrollen leert HumanMouse van je vrije opname.") {
            ToggleRow("In één gebied blijven", subtitle: "Een tijdje rond één plek, met kortere pauzes.", isOn: $model.stayInArea)
            RowDivider()
            ToggleRow("Echt klikken",
                      subtitle: model.allowClicks
                          ? "Klikt echt op wat er onder de cursor staat. Nooit bij de menubalk of het Dock en nooit dubbel; een rechtermuismenu wordt ver weg weer gesloten."
                          : "Meestal links, soms rechts.",
                      subtitleColor: model.allowClicks ? .orange : .secondary,
                      isOn: allowClicksBinding)
            RowDivider()
            ToggleRow("Scrollwielknop vasthouden", subtitle: "Soms slepen met de middelste knop, zoals in een node graph.", isOn: $model.allowMiddleDrag)
            RowDivider()
            ToggleRow("Scrollen", subtitle: "Af en toe een paar tikken van het scrollwiel.", isOn: $model.allowScroll)
        }
    }

    /// Turning it on asks first; turning it off does not.
    private var allowClicksBinding: Binding<Bool> {
        Binding(
            get: { model.allowClicks },
            set: { on in
                if on { confirmClicks = true } else { withAnimation(.easeInOut(duration: 0.2)) { model.allowClicks = false } }
            })
    }

    // MARK: Move to a point

    private var pointSection: some View {
        SettingsSection("Naar een punt") {
            SettingRow("Positie", subtitle: "In schermpunten, linksboven is 0, 0.") {
                HStack(spacing: 6) {
                    TextField("X", value: $model.moveX, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 64)
                    TextField("Y", value: $model.moveY, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 64)
                    Button(action: { model.capturePosition() }) {
                        Image(systemName: "scope")
                    }
                    .disabled(model.isCapturingPosition)
                    .help("Aanwijzen: na 3 seconden wordt de positie van de cursor overgenomen")
                }
            }
            RowDivider()
            SettingRow("Beweeg erheen") {
                HStack(spacing: 8) {
                    Button("Beweeg") { model.moveToPoint(click: false) }
                    Button("Beweeg en klik") { model.moveToPoint(click: true) }
                }
            }
            .disabled(model.isRunning || !model.trusted)
            RowDivider()
            ToggleRow("Stop zodra ik zelf de muis beweeg", isOn: $model.guardEnabled)
        }
    }
}

/// The example movements: a view of its own, so new ones redraw only the plot.
private struct PreviewPlot: View {
    @EnvironmentObject var preview: PreviewModel
    var targetWidth: Double

    var body: some View {
        TrajectoryPlot(
            series: preview.lines.map { PlotSeries(samples: $0, color: .accentColor) },
            targetCenter: AppModel.previewTarget,
            targetWidth: targetWidth)
            .equatable()
    }
}
