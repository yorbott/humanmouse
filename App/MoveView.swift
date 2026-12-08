import SwiftUI

struct MoveView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Page {
            PageHeader(title: "Bewegen", subtitle: "Laat de cursor bewegen zoals een mens dat doet.")

            if !model.trusted {
                PermissionBanner()
            }

            GroupBox(label: Label("Profiel", systemImage: "person.crop.circle")) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Profiel", selection: $model.choice) {
                        ForEach(ProfileChoice.allCases) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if model.choice == .mine && model.personal == nil {
                        Text("Je hebt nog geen eigen profiel. Maak er een via Kalibreren of Analyse.")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    SliderRow(title: "Tempo", value: $model.speed, range: 0.5...2, format: "%.2f×")
                    SliderRow(title: "Doelgrootte", value: $model.targetWidth, range: 8...160, format: "%.0f pt")
                    Toggle("Tempo en doelgrootte langzaam laten variëren", isOn: $model.slowVariation)
                        .help("De sliders zijn dan het gemiddelde. Het echte tempo en de nauwkeurigheid dwalen er in de loop van tientallen seconden omheen, zoals bij een mens wiens aandacht en vermoeidheid wisselen.")
                    HStack {
                        Toggle("Eigen meetfrequentie", isOn: $model.useCustomRate)
                        Spacer()
                        Toggle("Linkshandig", isOn: $model.leftHanded)
                            .disabled(model.choice == .mine)
                            .help(model.choice == .mine ? "Komt uit je eigen profiel" : "Spiegelt de natuurlijke boog van de beweging")
                    }
                    if model.useCustomRate {
                        SliderRow(title: "Frequentie", value: $model.rate, range: 60...1000, format: "%.0f Hz")
                    }
                }
                .padding(8)
            }

            GroupBox(label: Label("Voorbeeld", systemImage: "eye")) {
                VStack(alignment: .leading, spacing: 8) {
                    TrajectoryPlot(
                        series: model.preview.map { PlotSeries(samples: $0, color: .accentColor) },
                        targetCenter: AppModel.previewTarget,
                        targetWidth: model.targetWidth)
                        .frame(height: 220)
                    HStack {
                        Text("Vijf keer dezelfde beweging. Elke stip is één muismeting: ver uit elkaar is snel, dicht op elkaar is langzaam.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("Nieuw voorbeeld") { model.regeneratePreview() }
                    }
                }
                .padding(8)
            }

            GroupBox(label: Label("Automatisch bij inactiviteit", systemImage: "moon.zzz")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Toggle("Beweeg automatisch als ik niet actief ben", isOn: $model.idleEnabled)
                        if model.hotKeyAvailable {
                            Text(HotKey.display)
                                .font(.caption.monospaced())
                                .foregroundColor(.secondary)
                                .help("Sneltoets: zet automatisch bewegen aan of uit, vanuit elke app")
                        }
                        Spacer()
                        if model.idleActive {
                            Label("Nu actief", systemImage: "circle.fill")
                                .foregroundColor(.green)
                                .font(.caption)
                        }
                    }
                    Stepper("Na \(Int(model.idleMinutes)) min zonder muis of toetsenbord",
                            value: $model.idleMinutes, in: 1...60, step: 1)
                        .disabled(!model.idleEnabled)
                    Toggle("Doorgaan tijdens sluimer (houdt het scherm wakker)", isOn: $model.keepAwake)
                        .disabled(!model.idleEnabled)
                        .help("Uit: stopt zodra je scherm volgens je instellingen zou gaan sluimeren of de schermbeveiliging zou starten, zodat dat gewoon kan gebeuren. Aan: blijft bewegen, waardoor het scherm wakker blijft. Bij een vergrendeld scherm stopt het altijd.")
                    Toggle("Start bij inloggen (verborgen, in de menubalk)", isOn: $model.startAtLogin)
                        .help("Opent HumanMouse als je inlogt, zonder venster. Het venster open je via het icoon in de menubalk.")
                    Text("Beweegt af en toe zoals iemand die achter de computer zit, over al je schermen, met het gekozen profiel en het gedrag hieronder. Stopt zodra je de muis of het toetsenbord aanraakt. Blijft werken als het venster dicht is; je bedient het dan via het icoon in de menubalk.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
            }

            GroupBox(label: Label("Gedrag bij demo en automatisch bewegen", systemImage: "hand.point.up.left")) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Een tijdje in één gebied blijven, met kortere pauzes", isOn: $model.stayInArea)
                    Toggle("Echt klikken (meestal links, soms rechts)", isOn: $model.allowClicks)
                    if model.allowClicks {
                        Text("Klikt echt op wat er onder de cursor staat. Nooit bij de menubalk of het Dock, nooit dubbel. Na een rechtermuisklik gaat de cursor eerst ver weg en sluit hij het menu met een linkerklik, zodat er niets uit gekozen wordt.")
                            .font(.caption)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Toggle("Soms de scrollwielknop ingedrukt houden tijdens het bewegen", isOn: $model.allowMiddleDrag)
                    Toggle("Af en toe scrollen", isOn: $model.allowScroll)
                }
                .padding(8)
            }

            GroupBox(label: Label("Uitvoeren", systemImage: "play.circle")) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Stepper("Demo met \(model.demoCount) bewegingen", value: $model.demoCount, in: 1...50)
                        Spacer()
                        Button("Start demo") { model.runDemo() }
                            .buttonStyle(.borderedProminent)
                    }
                    Divider()
                    HStack(spacing: 8) {
                        Text("Naar punt")
                        TextField("X", value: $model.moveX, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 70)
                        TextField("Y", value: $model.moveY, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 70)
                        Button("Aanwijzen…") { model.capturePosition() }
                            .help("Na 3 seconden wordt de positie van de cursor overgenomen")
                        Spacer()
                        Button("Beweeg") { model.moveToPoint(click: false) }
                        Button("Beweeg en klik") { model.moveToPoint(click: true) }
                    }
                    Toggle("Stop zodra ik zelf de muis beweeg", isOn: $model.guardEnabled)
                }
                .disabled(model.isRunning)
                .padding(8)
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
}
