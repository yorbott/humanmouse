import AppKit
import CoreGraphics
import SwiftUI

struct CalibrationTarget: Equatable {
    var center: CGPoint
    var diameter: CGFloat
}

/// A short aiming exercise: click targets of different size and distance, so every
/// movement has a known start, target and target size. That labelled data gives the
/// most accurate personal profile.
final class CalibrationModel: ObservableObject {
    enum Phase {
        case idle, running, analysing, done, failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var completed = 0
    @Published var total = 40
    @Published private(set) var target: CalibrationTarget?
    @Published private(set) var misses = 0
    /// Place targets where your saved movements have few examples.
    @Published var fillGaps = true
    /// Saved movements plus this round, for choosing targets and for the overview.
    @Published private(set) var coverage = LibraryCoverage()

    weak var app: AppModel?
    private var recorder: MouseRecorder?
    private var trials: [Trial] = []
    private var segmentStart: (time: Double, position: Vec2)?
    private var press: (time: Double, global: Vec2, local: CGPoint, hit: Bool)?
    private var area = CGSize(width: 600, height: 400)
    private let diameters: [CGFloat] = [14, 20, 28, 40, 60]

    init(app: AppModel) {
        self.app = app
        app.isCalibrating = { [weak self] in self?.isRunning ?? false }
    }

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    var progress: Double {
        total > 0 ? Double(completed) / Double(total) : 0
    }

    func resize(_ size: CGSize) {
        area = size
    }

    /// Reloads the coverage of the saved movements (for the overview).
    func refreshCoverage() {
        let saved = (try? TrialRecording.load(from: ProfileStore.personalRecordingURL))?.trials ?? []
        coverage = LibraryCoverage(trials: saved)
    }

    func start() {
        refreshCoverage()
        let recorder = MouseRecorder()
        recorder.begin()
        self.recorder = recorder
        trials = []
        completed = 0
        misses = 0
        press = nil
        segmentStart = nil // the first target is a warm-up: measuring starts at its click
        phase = .running
        target = makeTarget(awayFrom: CGPoint(x: area.width / 2, y: area.height / 2))
    }

    func cancel() {
        recorder?.stop()
        recorder = nil
        target = nil
        phase = .idle
    }

    func pointerDown(at local: CGPoint) {
        guard isRunning, press == nil, let recorder = recorder, let t = target else { return }
        let global = MacMouseDriver.currentLocation()
        let hit = hypot(local.x - t.center.x, local.y - t.center.y) <= t.diameter / 2 + 2
        press = (time: recorder.now, global: Vec2(Double(global.x), Double(global.y)), local: local, hit: hit)
    }

    func pointerUp() {
        guard isRunning, let p = press, let recorder = recorder, let t = target else {
            press = nil
            return
        }
        press = nil
        let releaseTime = recorder.now
        guard p.hit else {
            misses += 1
            return
        }

        // The view and the screen differ only by a translation, so the target's screen
        // position follows from where the click landed.
        let targetGlobal = p.global + Vec2(Double(t.center.x - p.local.x), Double(t.center.y - p.local.y))
        if let s = segmentStart {
            var samples = [TrajectorySample(t: s.time, position: s.position)]
            samples += recorder.samples(from: s.time + 0.0001, to: p.time)
            trials.append(Trial(
                samples: samples,
                start: s.position,
                target: targetGlobal,
                width: Double(t.diameter),
                pressTime: p.time,
                pressDuration: releaseTime - p.time,
                isLabeled: true))
            coverage.add(start: s.position, target: targetGlobal, width: Double(t.diameter))
            completed += 1
        }
        let now = MacMouseDriver.currentLocation()
        segmentStart = (time: releaseTime, position: Vec2(Double(now.x), Double(now.y)))

        if completed >= total {
            finish()
        } else {
            target = makeTarget(awayFrom: t.center)
        }
    }

    private func finish() {
        recorder?.stop()
        recorder = nil
        target = nil
        phase = .analysing
        let data = trials
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try ProfileFitter.fit(data) }
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let report):
                    self.phase = .done
                    self.app?.setReport(report, source: "Kalibratie (\(data.count) bewegingen)", trials: data)
                case .failure(let error):
                    if case let FitError.notEnoughData(usable, needed) = error {
                        self.phase = .failed("Te weinig bruikbare bewegingen (\(usable), minimaal \(needed)).")
                    } else {
                        self.phase = .failed("De analyse ging mis: \(AppModel.describe(error))")
                    }
                }
            }
        }
    }

    private func makeTarget(awayFrom p: CGPoint) -> CalibrationTarget {
        let minDistance = min(140, max(area.width, area.height) / 3)
        func random() -> CalibrationTarget {
            let d = diameters.randomElement() ?? 24
            let margin = d / 2 + 12
            let maxX = max(margin + 1, area.width - margin)
            let maxY = max(margin + 1, area.height - margin)
            var c = p
            for _ in 0..<60 {
                c = CGPoint(x: CGFloat.random(in: margin...maxX), y: CGFloat.random(in: margin...maxY))
                if hypot(c.x - p.x, c.y - p.y) >= minDistance { break }
            }
            return CalibrationTarget(center: c, diameter: d)
        }
        guard fillGaps else { return random() }
        // Try a number of targets and take one of the moves with the fewest examples so
        // far. Picking among the best few, not always the very best, keeps it unpredictable.
        let from = Vec2(Double(p.x), Double(p.y))
        let candidates = (0..<40).map { _ -> (target: CalibrationTarget, need: Double) in
            let t = random()
            let to = Vec2(Double(t.center.x), Double(t.center.y))
            return (t, coverage.need(start: from, target: to, width: Double(t.diameter)))
        }
        let best = candidates.sorted { $0.need < $1.need }.prefix(4)
        return best.randomElement()?.target ?? random()
    }
}

/// Which moves your saved movements cover: rows are distances, columns directions.
struct CoverageGrid: View {
    var coverage: LibraryCoverage

    var body: some View {
        let maxCount = max(1, coverage.counts.flatMap { $0 }.max() ?? 1)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Text("").frame(width: 70, alignment: .leading)
                ForEach(0..<LibraryCoverage.directionCount, id: \.self) { d in
                    Text(LibraryCoverage.directionSymbols[d])
                        .font(.caption)
                        .frame(width: 30)
                }
            }
            ForEach(0..<LibraryCoverage.bands.count, id: \.self) { band in
                HStack(spacing: 3) {
                    Text(LibraryCoverage.bands[band].label)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(width: 70, alignment: .leading)
                    ForEach(0..<LibraryCoverage.directionCount, id: \.self) { d in
                        let n = coverage.counts[band][d]
                        RoundedRectangle(cornerRadius: 4)
                            .fill(n == 0 ? Color.orange.opacity(0.25) : Color.accentColor.opacity(0.2 + 0.8 * Double(n) / Double(maxCount)))
                            .frame(width: 30, height: 22)
                            .overlay(Text("\(n)").font(.caption2).monospacedDigit())
                            .help("\(n) bewegingen, \(LibraryCoverage.bands[band].label), richting \(LibraryCoverage.directionSymbols[d])")
                    }
                }
            }
        }
    }
}

struct CalibrationView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var cal: CalibrationModel
    @State private var showCoverage = false
    /// The window frame before "Groot venster", to go back to.
    @State private var frameBeforeEnlarging: NSRect?

    var body: some View {
        VStack(spacing: 0) {
            controls
                .padding(.horizontal, 20)
                .padding(.vertical, 12)

            GeometryReader { geo in
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08))
                    if let t = cal.target {
                        TargetDot(diameter: t.diameter)
                            .position(t.center)
                    } else {
                        placeholder
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in cal.pointerDown(at: value.startLocation) }
                        .onEnded { _ in cal.pointerUp() }
                )
                .onAppear { cal.resize(geo.size) }
                .onChange(of: geo.size) { size in cal.resize(size) }
            }
            .padding([.horizontal, .bottom], 20)

            StatusBar()
        }
        .onChange(of: cal.isRunning) { running in
            if running { showCoverage = false }
        }
        // Leaving the page (another section, ⌘1–4) ends a round in progress: otherwise the
        // recorder keeps polling and idle mode stays blocked, waiting for a calibration
        // nobody can finish from another page.
        .onDisappear {
            if cal.isRunning {
                cal.cancel()
                model.status = "Kalibratie afgebroken: je ging naar een ander onderdeel"
            }
        }
        .navigationTitle("Kalibreren")
        .navigationSubtitle("Klik de stippen zoals je normaal zou doen")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: toggleLargeWindow) {
                    Label(frameBeforeEnlarging == nil ? "Groot venster" : "Normaal venster",
                          systemImage: frameBeforeEnlarging == nil ? "arrow.up.left.and.arrow.down.right"
                                                                   : "arrow.down.right.and.arrow.up.left")
                }
                .help(frameBeforeEnlarging == nil
                      ? "Maak het venster zo groot als het scherm: de afstanden lijken dan het meest op je echte gebruik"
                      : "Terug naar de vorige venstergrootte")
            }
        }
    }

    /// Fills the screen without the separate full-screen space (which hides the toolbar and
    /// the controls on macOS 12), and back.
    private func toggleLargeWindow() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            return
        }
        if let previous = frameBeforeEnlarging {
            window.setFrame(previous, display: true, animate: true)
            frameBeforeEnlarging = nil
        } else if let screen = window.screen ?? NSScreen.main {
            frameBeforeEnlarging = window.frame
            window.setFrame(screen.visibleFrame, display: true, animate: true)
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch cal.phase {
        case .running:
            HStack(spacing: 14) {
                Text("\(cal.completed) van \(cal.total)")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                ProgressView(value: cal.progress)
                if cal.misses > 0 {
                    Text("\(cal.misses) gemist")
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                Button("Annuleer") { cal.cancel() }
            }
            .frame(height: 30)
        case .analysing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Je bewegingen worden geanalyseerd en nagebootst…")
                    .font(.callout)
                Spacer()
            }
            .frame(height: 30)
        default:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 18) {
                    Stepper("\(cal.total) doelen", value: $cal.total, in: 20...120, step: 10)
                        .monospacedDigit()
                        .fixedSize()
                    Text("± \(max(1, cal.total / 40)) min")
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                    Divider().frame(height: 18)
                    Toggle("Vul gaten aan", isOn: $cal.fillGaps)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .help("Zet de doelen vooral op afstanden en in richtingen waarvan je nog weinig bewaarde bewegingen hebt")
                    if cal.coverage.total > 0 {
                        Button(action: { withAnimation(.easeInOut(duration: 0.2)) { showCoverage.toggle() } }) {
                            Label(showCoverage ? "Verberg dekking" : "Toon dekking",
                                  systemImage: showCoverage ? "chevron.up.circle.fill" : "square.grid.3x3")
                        }
                        .buttonStyle(.borderless)
                        .help(showCoverage ? "Verberg het overzicht" : "Hoeveel bewaarde bewegingen je per afstand en richting hebt")
                    }
                    Spacer()
                }
                .frame(height: 30)
                if showCoverage && cal.coverage.total > 0 {
                    HStack(alignment: .top, spacing: 18) {
                        CoverageGrid(coverage: cal.coverage)
                        Text("Per afstand (rijen) en richting (kolommen): hoeveel van je \(cal.coverage.total) bewaarde bewegingen er zijn. Oranje vakjes zijn leeg; met ‘Vul gaten aan’ komen de doelen vooral daar. Heel lange afstanden passen alleen in een groot venster.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button(action: { withAnimation(.easeInOut(duration: 0.2)) { showCoverage = false } }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .keyboardShortcut(.cancelAction)
                        .help("Sluit (Esc)")
                    }
                    .padding(12)
                    .card()
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .onAppear { cal.refreshCoverage() }
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        switch cal.phase {
        case .done:
            EmptyState(symbol: "checkmark", title: "Klaar!",
                       message: "Je bewegingen zijn geanalyseerd. Bekijk de vergelijking en bewaar ze in Mijn profiel.") {
                Button(action: { model.section = .analyse }) {
                    Text("Bekijk analyse").frame(minWidth: 110)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                Button("Nog een ronde") { cal.start() }
                    .controlSize(.large)
            }
        case .failed(let message):
            EmptyState(symbol: "exclamationmark.triangle", title: "Analyse mislukt",
                       message: "\(message)\nProbeer het opnieuw met meer doelen.") {
                Button("Opnieuw") { cal.start() }
                    .controlSize(.large)
            }
        case .analysing:
            VStack(spacing: 12) {
                ProgressView()
                Text("Analyseren…").foregroundColor(.secondary)
            }
        default:
            EmptyState(symbol: "scope", title: "Klik de blauwe stippen",
                       message: "Zo snel en nauwkeurig als je normaal zou doen. Het duurt ongeveer \(max(1, cal.total / 40)) \(cal.total / 40 > 1 ? "minuten" : "minuut"); maak het venster groot (knop rechtsboven), dan lijken de afstanden op je echte gebruik.") {
                Button(action: { cal.start() }) {
                    Text("Start kalibratie").frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// A calibration target: a solid dot with a soft shadow and a small centre mark.
struct TargetDot: View {
    var diameter: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: [Color.accentColor.opacity(0.85), Color.accentColor],
                                     startPoint: .top, endPoint: .bottom))
                .shadow(color: Color.accentColor.opacity(0.35), radius: 4, y: 1)
            Circle()
                .fill(Color.white.opacity(0.9))
                .frame(width: 3, height: 3)
        }
        .frame(width: diameter, height: diameter)
    }
}
