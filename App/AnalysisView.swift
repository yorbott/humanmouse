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

    @State private var confirmClear = false
    @State private var showParameters = false
    @State private var showTrainingFiles = false

    var body: some View {
        Page("Analyse", subtitle: "Hoe jij beweegt, en hoe goed dat wordt nagebootst") {
            if model.isRecording {
                recordingBanner
            }
            if model.savedMovementCount > 0 || !model.trainingFiles.isEmpty || model.report != nil {
                profileSection
            }
            if let report = model.report {
                results(shown(report), original: report)
            } else if !model.isRecording, model.savedMovementsLoaded, model.savedMovementCount == 0 {
                emptyState
                if model.trainingFiles.isEmpty { profileSection }
            }
            if model.compareEnabled {
                ComparisonCard()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                recordMenu
                Button(action: importFile) {
                    Label("Importeer", systemImage: "square.and.arrow.down")
                }
                .help("Importeer een of meer opnames (.json of .csv)")
                .disabled(model.isRecording || model.isAnalysing)
                Menu {
                    Button("Opname (bewegingen)…") { exportRecording() }
                        .disabled(model.lastTrials.isEmpty)
                    Button("Profiel…") { exportProfile() }
                } label: {
                    Label("Exporteer", systemImage: "square.and.arrow.up")
                }
                .help("Exporteer de opname of het geleerde profiel")
                .disabled(model.report == nil)
            }
        }
        .alert("Mijn profiel wissen?", isPresented: $confirmClear) {
            Button("Wis", role: .destructive) { model.clearPersonal() }
            Button("Annuleer", role: .cancel) {}
        } message: {
            Text("De bewegingen die je in de app hebt bewaard en het geleerde profiel worden verwijderd. "
                 + (model.trainingFiles.isEmpty ? "Geëxporteerde bestanden blijven bewaard."
                    : "De bestanden in je trainingsmap blijven staan; daaruit wordt Mijn profiel opnieuw geleerd."))
        }
    }

    // MARK: Collecting data

    private static let recordLengths: [Double] = [30, 60, 120, 300, 600]

    private static func lengthName(_ seconds: Double) -> String {
        seconds < 60 ? "\(Int(seconds)) seconden" : seconds == 60 ? "1 minuut" : "\(Int(seconds / 60)) minuten"
    }

    @ViewBuilder
    private var recordMenu: some View {
        if model.isRecording {
            Button(action: { model.finishFreeRecording() }) {
                Label("Stop opname", systemImage: "stop.circle.fill")
            }
            .help("Stop de vrije opname en analyseer")
        } else {
            Menu {
                ForEach(AnalysisView.recordLengths, id: \.self) { seconds in
                    Button(AnalysisView.lengthName(seconds)) {
                        model.freeSeconds = seconds
                        model.startFreeRecording()
                    }
                }
            } label: {
                Label("Vrije opname", systemImage: "record.circle")
            }
            .help("Neem op terwijl je je Mac gewoon gebruikt; ook je klikken en scrollen worden geleerd")
            .disabled(model.isAnalysing)
        }
    }

    private var recordingBanner: some View {
        HStack(spacing: 14) {
            RecordingDot()
            VStack(alignment: .leading, spacing: 2) {
                Text("Vrije opname loopt").font(.headline)
                RecordingStatus()
            }
            Spacer()
            Button("Stop en analyseer") { model.finishFreeRecording() }
                .controlSize(.large)
        }
        .padding(14)
        .card()
    }

    /// Everything about Mijn profiel in one place: what it is made of, the files it always
    /// learns from, and starting over.
    private var profileSection: some View {
        SettingsSection("Mijn profiel",
                        footer: "Zet je geëxporteerde opnames (.json of .csv) in de trainingsmap: ze tellen vanzelf mee, samen met wat je in de app bewaart. De app leest ze alleen en verandert er niets aan.") {
            if model.savedMovementCount > 0 {
                SettingRow("\(model.savedMovementCount) bewegingen",
                           subtitle: model.choice == .mine ? "In gebruik. Blijft bewaard bij elke update."
                               : "Niet in gebruik: je beweegt nu met het profiel \(model.choice.title).",
                           subtitleColor: model.choice == .mine ? .secondary : .orange) {
                    HStack(spacing: 8) {
                        if model.choice != .mine {
                            Button("Gebruik dit profiel") { model.choice = .mine }
                        }
                        Button("Toon analyse") { model.analyseSaved() }
                            .disabled(model.isAnalysing || model.lastIsSaved)
                    }
                }
                RowDivider()
            }
            SettingRow("Trainingsmap: \(trainingTitle)", subtitle: trainingSubtitle,
                       subtitleColor: model.trainingLeftOut > 0 || hasTrainingProblem ? .orange : .secondary) {
                HStack(spacing: 8) {
                    if !model.trainingFiles.isEmpty {
                        Button(showTrainingFiles ? "Verberg bestanden" : "Toon bestanden") {
                            withAnimation(.easeInOut(duration: 0.2)) { showTrainingFiles.toggle() }
                        }
                    }
                    Button("Open map") { model.openTrainingFolder() }
                }
            }
            if showTrainingFiles {
                ForEach(model.trainingFiles, id: \.name) { file in
                    RowDivider()
                    trainingFileRow(file)
                }
            }
            if model.savedInAppCount > 0 {
                RowDivider()
                SettingRow("Opnieuw beginnen",
                           subtitle: "Wist de \(model.savedInAppCount) bewegingen die je in de app hebt bewaard.") {
                    Button("Begin opnieuw…") { confirmClear = true }
                        .disabled(model.isAnalysing)
                }
            }
        }
    }

    private func trainingFileRow(_ file: TrainingData.File) -> some View {
        HStack(spacing: 8) {
            Image(systemName: file.problem == nil ? "doc.text" : "exclamationmark.triangle.fill")
                .foregroundColor(file.problem == nil ? .secondary : .orange)
            Text(file.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            Text(AnalysisView.describe(file))
                .foregroundColor(.secondary)
                .monospacedDigit()
        }
        .font(.callout)
        .padding(Design.rowPadding)
    }

    private var hasTrainingProblem: Bool { model.trainingFiles.contains { $0.problem != nil } }

    private var trainingTitle: String {
        switch model.trainingFiles.count {
        case 0: return "leeg"
        case 1: return "1 bestand"
        default: return "\(model.trainingFiles.count) bestanden"
        }
    }

    private var trainingSubtitle: String {
        if model.trainingLeftOut > 0 {
            return "Je hebt meer bewegingen dan het maximum van \(TrainingData.limit): \(model.trainingLeftOut) oudere tellen niet mee."
        }
        if hasTrainingProblem { return "Niet elk bestand kan gebruikt worden: zie de lijst." }
        return model.trainingFiles.isEmpty ? "Je profiel gebruikt alleen wat je in de app bewaart."
            : "Telt mee, samen met wat je in de app bewaart."
    }

    private static func describe(_ file: TrainingData.File) -> String {
        switch file.problem {
        case .isProfile: return "Profiel, geen opname: bevat geen bewegingen"
        case .unreadable: return "Niet te lezen, of geen bewegingen gevonden"
        case nil: return "\(file.movements) bewegingen"
        }
    }

    private var emptyState: some View {
        EmptyState(symbol: "chart.xyaxis.line", title: "Nog geen analyse",
                   message: "Kalibreer een paar minuten (het nauwkeurigst), neem op terwijl je je Mac gewoon gebruikt, of importeer een eerdere opname.") {
            Button(action: { model.section = .calibrate }) {
                Text("Kalibreer").frame(minWidth: 90)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Menu {
                ForEach(AnalysisView.recordLengths, id: \.self) { seconds in
                    Button(AnalysisView.lengthName(seconds)) {
                        model.freeSeconds = seconds
                        model.startFreeRecording()
                    }
                }
            } label: {
                Text("Vrije opname")
            }
            .controlSize(.large)
            .fixedSize()
            Button("Importeer…") { importFile() }
                .controlSize(.large)
        }
        .disabled(model.isAnalysing)
    }

    // MARK: Results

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
        report.library != nil && !compareWithModel ? "Nagebootst uit je eigen bewegingen" : "Nagebootst met het model"
    }

    private func noteStyle(_ note: FitNote) -> (String, Color) {
        switch note {
        case .library: return ("checkmark.seal.fill", .green)
        case .clutching: return ("hand.draw.fill", .blue)
        case .freeRecording: return ("info.circle.fill", .blue)
        default: return ("exclamationmark.triangle.fill", .orange)
        }
    }

    @ViewBuilder
    private func results(_ report: FitReport, original: FitReport) -> some View {
        // What was analysed, and saving it.
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.accentColor))
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.reportSource).font(.headline)
                    Text("\(report.measured.trials) bruikbare bewegingen"
                         + (model.lastIsSaved ? "" : ". Nog niet bewaard."))
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button(action: { model.savePersonal() }) {
                    Label("Bewaar in Mijn profiel", systemImage: "tray.and.arrow.down.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.isAnalysing || model.lastIsSaved)
                .help(model.lastIsSaved
                      ? "Dit zijn al je opgeslagen bewegingen: er valt niets toe te voegen"
                      : "Voegt deze bewegingen toe aan je bewaarde bewegingen en leert Mijn profiel opnieuw op alles samen")
            }
            .padding(14)
            if let habits = model.lastHabits {
                RowDivider()
                HStack(spacing: 8) {
                    Image(systemName: "computermouse").foregroundColor(.secondary)
                    Text(habits.summary)
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(Design.rowPadding)
            }
        }
        .card()

        let notes = visibleNotes(report)
        if !notes.isEmpty {
            VStack(spacing: 8) {
                ForEach(Array(notes.enumerated()), id: \.offset) { item in
                    let style = noteStyle(item.element)
                    Callout(symbol: style.0, color: style.1, text: dutch(item.element))
                }
            }
        }

        SettingsSection("Jij tegenover nagebootst",
                        trailing: original.library != nil ? AnyView(comparePicker) : nil) {
            comparisonRow(label: "", real: "Jij", simulated: "Nagebootst", header: true, index: -1)
            let rows = LearnReportFormatter.rows(report)
            ForEach(Array(rows.enumerated()), id: \.offset) { item in
                comparisonRow(label: dutchLabel(item.element.label), real: item.element.real,
                              simulated: item.element.simulated, header: false, index: item.offset)
            }
        }

        SettingsSection("Tempo volgens de wet van Fitts",
                        footer: "Moeilijkere doelen (ver weg en klein) kosten meer tijd. Hoe dichter de twee lijnen bij elkaar liggen, hoe beter.") {
            VStack(alignment: .leading, spacing: 10) {
                FittsChart(real: report.realFeatures, simulated: report.simulatedFeatures,
                           realColor: realColor, simulatedColor: simColor)
                    .equatable()
                    .frame(height: 240)
                legend(report)
            }
            .padding(12)
        }

        SettingsSection("Dezelfde bewegingen naast elkaar", footer: "Zelfde start, doel en doelgrootte.") {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10),
                                    GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(0..<report.examplePairs.count, id: \.self) { i in
                        let pair = report.examplePairs[i]
                        TrajectoryPlot(
                            series: [PlotSeries(samples: pair.simulated.samples, color: simColor),
                                     PlotSeries(samples: pair.real.samples, color: realColor)],
                            targetCenter: pair.real.target,
                            targetWidth: pair.real.width)
                            .equatable()
                            .frame(height: 150)
                    }
                }
                legend(report)
            }
            .padding(12)
        }

        VStack(alignment: .leading, spacing: 7) {
            DisclosureGroup(isExpanded: $showParameters.animation(.easeInOut(duration: 0.2))) {
                VStack(spacing: 0) {
                    let rows = parameterRows(report.profile)
                    ForEach(Array(rows.enumerated()), id: \.offset) { item in
                        comparisonRow(label: item.element.0, real: item.element.1, simulated: "", header: false, index: item.offset)
                    }
                }
                .card()
                .padding(.top, 6)
            } label: {
                Text("Geleerde parameters").font(.headline)
            }
            .padding(.horizontal, 4)
        }
    }

    private var comparePicker: some View {
        Picker("Vergelijk met", selection: $compareWithModel) {
            Text("Je eigen bewegingen").tag(false)
            Text("Alleen het model").tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
        .help("Mijn profiel bootst na uit je eigen bewegingen; ‘Alleen het model’ laat zien hoe ver het rekenmodel zelf komt")
    }

    private func legend(_ report: FitReport) -> some View {
        HStack(spacing: 16) {
            LegendItem(color: realColor, text: "Jij")
            LegendItem(color: simColor, text: simulatedName(report))
        }
    }

    private func comparisonRow(label: String, real: String, simulated: String, header: Bool, index: Int) -> some View {
        HStack {
            Text(label).frame(maxWidth: .infinity, alignment: .leading)
            Text(real).monospacedDigit().frame(width: 130, alignment: .trailing)
            Text(simulated).monospacedDigit().frame(width: 130, alignment: .trailing)
        }
        .font(header ? .caption.weight(.semibold) : .callout)
        .foregroundColor(header ? .secondary : .primary)
        .padding(.vertical, header ? 7 : 6)
        .padding(.horizontal, 14)
        .background(index >= 0 && index % 2 == 0 ? Color.primary.opacity(0.035) : Color.clear)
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

/// The countdown of a recording: a view of its own, so only this text refreshes every second.
private struct RecordingStatus: View {
    @EnvironmentObject var statusLine: StatusLine

    var body: some View {
        Text(statusLine.text)
            .font(.callout)
            .foregroundColor(.secondary)
            .monospacedDigit()
    }
}

/// Experimental: record yourself, then the bot, then run detect_tells.py on both.
struct ComparisonCard: View {
    @EnvironmentObject var model: AppModel

    private var running: Bool { model.compareIsRunning }

    var body: some View {
        SettingsSection("Vergelijk mens en bot",
                        footer: "Neemt eerst jou op; daarna herhaalt de bot exact dezelfde bewegingen en draait detect_tells.py op beide. Tijdens de bot-opname: raak de muis niet aan.") {
            SettingRow("Hoe lang jij opneemt", subtitle: "De bot speelt daarna je bewegingen na — zo telt alleen de beweging, niet de taak.") {
                Stepper(model.compareMinutes < 1 ? "\(Int(model.compareMinutes * 60)) s"
                        : String(format: "%g min", model.compareMinutes).replacingOccurrences(of: ".", with: ","),
                        value: $model.compareMinutes, in: 0.5...10, step: 0.5)
                    .monospacedDigit()
                    .fixedSize()
                    .disabled(running)
            }
            RowDivider()
            SettingRow("Hergebruik mijn opname",
                       subtitle: model.compareReferenceAvailable
                        ? "Vergelijk elke bot-run tegen je laatst opgenomen bewegingen — zo meet je de bot, niet een nieuwe opname."
                        : "Neem eerst één keer op; daarna kun je die opname hergebruiken.") {
                Toggle("", isOn: $model.compareReuseReference)
                    .labelsHidden()
                    .disabled(running || !model.compareReferenceAvailable)
            }
            RowDivider()
            statusRow
            if let result = model.compareResult, model.comparePhase == .done {
                RowDivider()
                resultRow(result)
            }
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        HStack(spacing: 12) {
            phaseIcon
            VStack(alignment: .leading, spacing: 2) {
                Text(phaseTitle).font(.callout.weight(.medium))
                if !model.compareStatus.isEmpty {
                    Text(model.compareStatus)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if running {
                if model.comparePhase == .recordingBot {
                    // Mouse is locked during the bot phase, so the button can't be clicked.
                    Text("Esc = stop").font(.caption).foregroundColor(.secondary)
                } else if model.comparePhase != .analysing {
                    Button("Stop") { model.cancelComparison() }
                }
            } else {
                Button(model.comparePhase == .done ? "Opnieuw" : "Start vergelijking") { model.startComparison() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isRunning || model.isRecording)
            }
        }
        .padding(Design.rowPadding)
    }

    private var phaseIcon: some View {
        Group {
            switch model.comparePhase {
            case .recordingSelf: Image(systemName: "hand.draw.fill").foregroundColor(.accentColor)
            case .waitBeforeBot: Image(systemName: "hourglass").foregroundColor(.orange)
            case .recordingBot: Image(systemName: "cursorarrow.motionlines").foregroundColor(.indigo)
            case .analysing: ProgressView().controlSize(.small)
            case .done: Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
            case .idle: Image(systemName: "sparkle.magnifyingglass").foregroundColor(.secondary)
            }
        }
        .font(.title3)
        .frame(width: 24)
    }

    private var phaseTitle: String {
        switch model.comparePhase {
        case .idle: return "Klaar om te vergelijken"
        case .recordingSelf: return "Opname 1 van 2: jij"
        case .waitBeforeBot: return "Zo meteen beweegt de bot"
        case .recordingBot: return "Opname 2 van 2: de bot"
        case .analysing: return "Analyseren"
        case .done: return "Uitslag"
        case let .failed(why): return why
        }
    }

    private func resultRow(_ result: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView([.horizontal, .vertical]) {
                Text(result)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(10)
            }
            .frame(maxWidth: .infinity, minHeight: 200, maxHeight: 360, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            if let files = model.compareFiles {
                HStack(spacing: 10) {
                    Button("Toon opnames in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([files.human, files.bot])
                    }
                    Text("Deze twee .json-bestanden zijn je mens- en bot-set.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
            }
        }
        .padding(Design.rowPadding)
    }
}
