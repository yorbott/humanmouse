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
                    self.phase = .failed("\(error)")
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

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                PageHeader(title: "Kalibreren",
                           subtitle: "Klik de blauwe stippen zo snel en nauwkeurig aan als je normaal zou doen. Daarna leert HumanMouse jouw stijl.")
                controls
            }
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 14)

            GeometryReader { geo in
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color(NSColor.textBackgroundColor))
                    RoundedRectangle(cornerRadius: 10).stroke(Color(NSColor.separatorColor))
                    if let t = cal.target {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: t.diameter, height: t.diameter)
                            .position(t.center)
                        Circle()
                            .fill(Color.white)
                            .frame(width: 3, height: 3)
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
            .padding([.horizontal, .bottom], 24)

            Divider()
            StatusBar()
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch cal.phase {
        case .running:
            HStack(spacing: 14) {
                ProgressView(value: cal.progress)
                    .frame(maxWidth: 320)
                Text("\(cal.completed) van \(cal.total)")
                    .monospacedDigit()
                if cal.misses > 0 {
                    Text("\(cal.misses) gemist").foregroundColor(.secondary)
                }
                Spacer()
                Button("Annuleren") { cal.cancel() }
            }
        case .analysing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Je bewegingen worden geanalyseerd en nagebootst…")
                Spacer()
            }
        default:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    Stepper("Aantal doelen: \(cal.total)", value: $cal.total, in: 20...120, step: 10)
                        .frame(maxWidth: 220)
                    Text("ongeveer \(max(1, cal.total / 40)) min")
                        .foregroundColor(.secondary)
                    Toggle("Vul gaten in je bibliotheek", isOn: $cal.fillGaps)
                        .help("Zet de doelen vooral op afstanden en in richtingen waarvan je nog weinig opgeslagen bewegingen hebt")
                    Spacer()
                    if case .done = cal.phase {
                        Button("Bekijk analyse") { model.section = .analyse }
                    }
                    Button("Start kalibratie") { cal.start() }
                        .buttonStyle(.borderedProminent)
                }
                if cal.coverage.total > 0 {
                    DisclosureGroup("Dekking van je opgeslagen bewegingen (\(cal.coverage.total))") {
                        HStack(alignment: .top, spacing: 16) {
                            CoverageGrid(coverage: cal.coverage)
                            Text("Per afstand (rijen) en richting (kolommen): hoeveel van je opgeslagen bewegingen er zijn. Oranje vakjes zijn leeg. Met ‘Vul gaten’ aan komen de doelen vooral daar. Heel lange afstanden passen alleen in een groot venster.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 6)
                    }
                }
            }
            .onAppear { cal.refreshCoverage() }
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        switch cal.phase {
        case .done:
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundColor(.green)
                Text("Klaar! Bekijk de vergelijking onder Analyse.")
            }
        case .failed(let message):
            VStack(spacing: 8) {
                Image(systemName: "xmark.octagon.fill").font(.system(size: 40)).foregroundColor(.red)
                Text("Analyse mislukt: \(message)")
                Text("Probeer het opnieuw met meer doelen.").foregroundColor(.secondary)
            }
        case .analysing:
            ProgressView()
        default:
            VStack(spacing: 8) {
                Image(systemName: "scope").font(.system(size: 40)).foregroundColor(.secondary)
                Text("Druk op Start kalibratie. Klik dan steeds op de blauwe stip.")
                    .foregroundColor(.secondary)
                Text("Tip: maak het venster groot, dan lijken de afstanden op je echte gebruik.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}
