import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AnalysisView: View {
    @EnvironmentObject var model: AppModel

    private let realColor = Color.accentColor
    private let simColor = Color.orange
    /// Compare with the movements built from your recordings (what "Mijn profiel" uses),
    /// or with the parametric model alone.
    @State private var compareWithModel = false

    var body: some View {
        Page {
            PageHeader(title: "Analyse",
                       subtitle: "Meet hoe jij beweegt, leer er een profiel van en vergelijk het met de nagebootste bewegingen.")

            sources

            if let report = model.report {
                results(shown(report), original: report)
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "chart.bar").font(.system(size: 28)).foregroundColor(.secondary)
                    Text("Nog geen analyse. Kalibreer (het nauwkeurigst), maak een vrije opname of importeer een opname.")
                        .foregroundColor(.secondary)
                }
                .padding(.top, 8)
            }
        }
    }

    // MARK: Data sources

    private var sources: some View {
        GroupBox(label: Label("Gegevens verzamelen", systemImage: "record.circle")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button(action: { model.section = .calibrate }) {
                        Label("Kalibreren", systemImage: "scope")
                    }
                    Text("Aanbevolen: bekende doelen, dus ook nauwkeurigheid en klikritme worden gemeten.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                Divider()
                HStack(spacing: 10) {
                    if model.isRecording {
                        Button(action: { model.finishFreeRecording() }) {
                            Label("Stop en analyseer", systemImage: "stop.circle")
                        }
                    } else {
                        Button(action: { model.startFreeRecording() }) {
                            Label("Vrije opname", systemImage: "record.circle")
                        }
                        .disabled(model.isAnalysing)
                        Stepper("\(Int(model.freeSeconds)) s", value: $model.freeSeconds, in: 30...600, step: 30)
                            .frame(width: 110)
                    }
                    Text("Neemt je bewegingen op terwijl je je Mac gewoon gebruikt.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Importeer…") { importFile() }
                        .disabled(model.isRecording || model.isAnalysing)
                }
            }
            .padding(8)
        }
    }

    // MARK: Results

    @State private var confirmClear = false

    /// What is saved for Mijn profiel, and a way to start over.
    private var savedSummary: some View {
        HStack(spacing: 6) {
            Image(systemName: "tray.full")
                .foregroundColor(.secondary)
            Text(model.savedMovementCount == 0
                 ? "Nog geen opgeslagen bewegingen. Opslaan bewaart deze bewegingen voor Mijn profiel."
                 : "Mijn profiel: \(model.savedMovementCount) opgeslagen bewegingen. Opslaan voegt deze erbij en leert opnieuw op alles samen.")
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            if model.savedMovementCount > 0 {
                Button("Begin opnieuw…") { confirmClear = true }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(model.isAnalysing)
            }
        }
        .alert("Mijn profiel wissen?", isPresented: $confirmClear) {
            Button("Wis", role: .destructive) { model.clearPersonal() }
            Button("Annuleer", role: .cancel) {}
        } message: {
            Text("Je \(model.savedMovementCount) opgeslagen bewegingen en het geleerde profiel worden verwijderd. Geëxporteerde bestanden blijven bewaard.")
        }
    }

    /// The limits of the parametric model only matter when comparing with that model:
    /// Mijn profiel is generated from your own movements.
    private func visibleNotes(_ report: FitReport) -> [FitNote] {
        guard report.library != nil, !compareWithModel else { return report.notes }
        return report.notes.filter { note in
            if case .parametersAtLimit = note { return false }
            return true
        }
    }

    private func shown(_ report: FitReport) -> FitReport {
        guard let library = report.library, !compareWithModel else { return report }
        return library.applied(to: report)
    }

    private func simulatedName(_ report: FitReport) -> String {
        report.library != nil && !compareWithModel ? "Nagebootst uit je eigen bewegingen" : "Nagebootst met het geleerde model"
    }

    @ViewBuilder
    private func results(_ report: FitReport, original: FitReport) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.reportSource).font(.headline)
                Text("\(report.measured.trials) bruikbare bewegingen")
                    .font(.caption)
                    .foregroundColor(.secondary)
                if let habits = model.lastHabits {
                    Label(habits.summary, systemImage: "computermouse")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
            Button("Exporteer opname…") { exportRecording() }
                .disabled(model.lastTrials.isEmpty)
                .help("Bewaart je ruwe bewegingen als JSON, om later opnieuw te analyseren of te delen")
            Button("Exporteer profiel…") { exportProfile() }
            Button("Opslaan als Mijn profiel") { model.savePersonal() }
                .buttonStyle(.borderedProminent)
                .disabled(model.isAnalysing)
                .help("Voegt deze bewegingen toe aan je opgeslagen bewegingen en leert Mijn profiel opnieuw op alles samen")
        }

        savedSummary

        ForEach(Array(visibleNotes(report).enumerated()), id: \.offset) { item in
            Label(dutch(item.element), systemImage: "info.circle")
                .font(.callout)
                .foregroundColor(.secondary)
        }

        if original.library != nil {
            HStack {
                Text("Vergelijk met")
                    .foregroundColor(.secondary)
                Picker("Vergelijk met", selection: $compareWithModel) {
                    Text("Je eigen bewegingen").tag(false)
                    Text("Alleen het model").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 320)
                Spacer()
            }
        }

        GroupBox(label: Label("Jij tegenover nagebootst", systemImage: "person.2")) {
            VStack(spacing: 0) {
                comparisonRow(label: "", real: "Jij", simulated: "Nagebootst", header: true, index: -1)
                let rows = LearnReportFormatter.rows(report)
                ForEach(Array(rows.enumerated()), id: \.offset) { item in
                    comparisonRow(label: dutchLabel(item.element.label), real: item.element.real,
                                  simulated: item.element.simulated, header: false, index: item.offset)
                }
            }
            .padding(8)
        }

        GroupBox(label: Label("Tempo volgens de wet van Fitts", systemImage: "speedometer")) {
            VStack(alignment: .leading, spacing: 8) {
                FittsChart(real: report.realFeatures, simulated: report.simulatedFeatures,
                           realColor: realColor, simulatedColor: simColor)
                    .frame(height: 240)
                HStack(spacing: 16) {
                    LegendItem(color: realColor, text: "Jij")
                    LegendItem(color: simColor, text: simulatedName(report))
                    Spacer()
                    Text("Moeilijkere doelen (ver en klein) kosten meer tijd. De lijnen horen gelijk op te lopen.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(8)
        }

        GroupBox(label: Label("Dezelfde bewegingen, naast elkaar", systemImage: "square.grid.3x2")) {
            VStack(alignment: .leading, spacing: 8) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(0..<report.examplePairs.count, id: \.self) { i in
                        let pair = report.examplePairs[i]
                        TrajectoryPlot(
                            series: [PlotSeries(samples: pair.simulated.samples, color: simColor),
                                     PlotSeries(samples: pair.real.samples, color: realColor)],
                            targetCenter: pair.real.target,
                            targetWidth: pair.real.width)
                            .frame(height: 150)
                    }
                }
                HStack(spacing: 16) {
                    LegendItem(color: realColor, text: "Jij")
                    LegendItem(color: simColor, text: simulatedName(report) + " (zelfde start en doel)")
                }
            }
            .padding(8)
        }

        GroupBox(label: Label("Geleerde parameters", systemImage: "slider.horizontal.3")) {
            VStack(spacing: 0) {
                let rows = parameterRows(report.profile)
                ForEach(Array(rows.enumerated()), id: \.offset) { item in
                    comparisonRow(label: item.element.0, real: item.element.1, simulated: "", header: false, index: item.offset)
                }
            }
            .padding(8)
        }
    }

    private func comparisonRow(label: String, real: String, simulated: String, header: Bool, index: Int) -> some View {
        HStack {
            Text(label).frame(maxWidth: .infinity, alignment: .leading)
            Text(real).monospacedDigit().frame(width: 130, alignment: .trailing)
            Text(simulated).monospacedDigit().frame(width: 130, alignment: .trailing)
        }
        .font(header ? .caption.bold() : .body)
        .foregroundColor(header ? .secondary : .primary)
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(index >= 0 && index % 2 == 0 ? Color.primary.opacity(0.04) : Color.clear)
    }

    private func parameterRows(_ p: HumanProfile) -> [(String, String)] {
        [
            ("Fitts: basistijd", String(format: "%.0f ms", p.fittsA * 1000)),
            ("Fitts: tijd per bit", String(format: "%.0f ms", p.fittsB * 1000)),
            ("Variatie in tempo", String(format: "%.2f", p.durationSigma)),
            ("1e slag te kort (gemiddeld)", String(format: "%.1f%%", -p.aimBiasAlong * 100)),
            ("Spreiding 1e slag (lengte / zijwaarts)", String(format: "%.1f%% / %.1f%%", p.aimErrorAlong * 100, p.aimErrorAcross * 100)),
            ("Natuurlijke boog / spreiding", String(format: "%.1f%% / %.1f%%", p.curvatureBias * 100, p.curvatureSD * 100)),
            ("Hand (−1 links … 1 rechts)", String(format: "%.2f", p.handedness)),
            ("Snelheidsprofiel (scheefheid)", String(format: "%.2f – %.2f", p.velocitySkew.lowerBound, p.velocitySkew.upperBound)),
            ("Cursorversnelling (γ)", String(format: "%.2f", p.accelerationExponent)),
            ("Bereik per veeg", p.strokeReach > 0 ? String(format: "%.0f pt", p.strokeReach) : "geen optillen"),
            ("Pauze bij optillen", p.strokeReach > 0 ? String(format: "%.0f ms", p.clutchPauseMedian * 1000) : "–"),
            ("Meetfrequentie", String(format: "%.0f Hz", p.pollingRate)),
            ("Pauze voor klik / klikduur", String(format: "%.0f ms / %.0f ms", p.preClickDwellMedian * 1000, p.clickHoldMedian * 1000)),
        ]
    }

    // MARK: Translations of library texts

    private func dutch(_ note: FitNote) -> String {
        switch note {
        case .littleVariety:
            return "Weinig variatie in afstand en doelgrootte: de tempo-schatting is onzeker."
        case let .weakFitts(r2):
            return String(format: "Je bewegingstijden volgen afstand en grootte nauwelijks (R² %.2f). Was je afgeleid?", r2)
        case .freeRecording:
            return "Vrije opname: doelen zijn geschat, dus nauwkeurigheid en klikritme zijn niet gemeten. Kalibreren is nauwkeuriger."
        case let .clutching(fraction):
            return String(format: "In %.0f%% van je bewegingen til je je vinger of muis op om opnieuw te vegen. Dat wordt nu nagebootst als losse vegen met stilstand ertussen.", fraction * 100)
        case let .library(templates):
            return "Mijn profiel bootst na uit \(templates) van je eigen bewegingen. In de vergelijking wordt elke beweging nagebootst zonder zijn eigen opname, dus het is een eerlijke test."
        case let .parametersAtLimit(names):
            return "Deze instellingen staan tegen de grens van wat het model aankan, dus dit aspect lijkt nog niet helemaal op jou: "
                + names.map(parameterName).joined(separator: ", ")
        }
    }

    private func parameterName(_ key: String) -> String {
        let map: [String: String] = [
            "fittsA": "basistijd",
            "fittsB": "tijd per bit",
            "durationSigma": "variatie in tempo",
            "aimBiasAlong": "te kort mikken",
            "aimErrorAlong": "spreiding (lengte)",
            "aimErrorAcross": "spreiding (zijwaarts)",
            "curvatureSD": "spreiding kromming",
            "curvatureBias": "natuurlijke boog",
            "accelerationExponent": "versnelling",
            "clutchPauseMedian": "pauze bij optillen",
            "velocitySkew": "snelheidsprofiel",
        ]
        return map[key] ?? key
    }

    private func dutchLabel(_ label: String) -> String {
        let map: [String: String] = [
            "Movements analysed": "Geanalyseerde bewegingen",
            "Mean movement time": "Gemiddelde bewegingstijd",
            "Fitts: time per bit": "Fitts: tijd per bit",
            "Fitts: base time": "Fitts: basistijd",
            "Timing variability": "Variatie in tempo",
            "Speed peak at (of 1st stroke)": "Topsnelheid op (van 1e slag)",
            "Straightness": "Rechtheid",
            "Strokes per movement": "Slagen per beweging",
            "1st stroke ends short by": "1e slag eindigt te kort met",
            "1st stroke spread (along)": "Spreiding 1e slag (lengte)",
            "1st stroke spread (sideways)": "Spreiding 1e slag (zijwaarts)",
            "Curvature spread": "Spreiding kromming",
            "Mouse report rate": "Meetfrequentie muis",
            "Peak / mean speed": "Topsnelheid / gemiddelde",
            "Lifts per movement": "Optillen per beweging",
            "Pause before click": "Pauze voor klik",
            "Click hold": "Klikduur",
        ]
        return map[label] ?? label
    }

    // MARK: Files

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .json]
        panel.allowsMultipleSelection = true
        panel.message = "Kies een of meer opnames (.json uit de app, of CSV van `humanmouse record`). Meerdere worden samen geanalyseerd."
        if panel.runModal() == .OK {
            model.importFiles(panel.urls)
        }
    }

    private func exportRecording() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "humanmouse-opname.json"
        if panel.runModal() == .OK, let url = panel.url {
            model.exportRecording(to: url)
        }
    }

    private func exportProfile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "humanmouse-profiel.json"
        if panel.runModal() == .OK, let url = panel.url {
            model.exportProfile(to: url)
        }
    }
}
