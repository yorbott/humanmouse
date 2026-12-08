import SwiftUI

struct MoveView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Page("Bewegen", subtitle: "Beweeg de cursor zoals een mens") {
            if !model.trusted {
                PermissionBanner()
            }
            hero
            profileSection
            idleSection
            behaviourSection
            pointSection
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: { model.isRunning ? model.stop() : model.runDemo() }) {
                    Label(model.isRunning ? "Stop" : "Start demo", systemImage: model.isRunning ? "stop.fill" : "play.fill")
                }
                .help(model.isRunning ? "Stop (Esc)" : "Start een demo met \(model.demoCount) bewegingen (⌘R)")
                .disabled(!model.trusted && !model.isRunning)
            }
        }
        .onAppear {
            if model.preview.isEmpty { model.regeneratePreview() }
        }
        .onChange(of: model.choice) { _ in model.regeneratePreview() }
        .onChange(of: model.speed) { _ in model.regeneratePreview() }
        .onChange(of: model.targetWidth) { _ in model.regeneratePreview() }
        .onChange(of: model.rate) { _ in model.regeneratePreview() }
        .onChange(of: model.useCustomRate) { _ in model.regeneratePreview() }
        .onChange(of: model.leftHanded) { _ in model.regeneratePreview() }
    }

    // MARK: Preview and demo

    private var hero: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                TrajectoryPlot(
                    series: model.preview.map { PlotSeries(samples: $0, color: .accentColor) },
                    targetCenter: AppModel.previewTarget,
                    targetWidth: model.targetWidth)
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
            ToggleRow("Natuurlijke variatie",
                      subtitle: "Tempo en nauwkeurigheid dwalen langzaam rond de ingestelde waarden, zoals aandacht en vermoeidheid wisselen.",
                      isOn: $model.slowVariation)
            RowDivider()
            ToggleRow("Linkshandig",
                      subtitle: model.choice == .mine ? "Komt uit je eigen profiel." : "Spiegelt de natuurlijke boog van de beweging.",
                      isOn: $model.leftHanded)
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
                       subtitle: model.hotKeyAvailable ? "Aan of uit vanuit elke app met \(HotKey.display)." : nil) {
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
            ToggleRow("Doorgaan tijdens sluimer",
                      subtitle: model.keepAwake
                          ? "Blijft bewegen, waardoor je scherm wakker blijft."
                          : "Stopt als je scherm zou gaan sluimeren, zodat dat gewoon kan gebeuren.",
                      isOn: $model.keepAwake)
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
                      isOn: $model.allowClicks.animation(.easeInOut(duration: 0.2)))
            RowDivider()
            ToggleRow("Scrollwielknop vasthouden", subtitle: "Soms slepen met de middelste knop, zoals in een node graph.", isOn: $model.allowMiddleDrag)
            RowDivider()
            ToggleRow("Scrollen", subtitle: "Af en toe een paar tikken van het scrollwiel.", isOn: $model.allowScroll)
        }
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
