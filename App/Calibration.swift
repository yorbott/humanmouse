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

    func start() {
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
        let d = diameters.randomElement() ?? 24
        let margin = d / 2 + 12
        let maxX = max(margin + 1, area.width - margin)
        let maxY = max(margin + 1, area.height - margin)
        let minDistance = min(140, max(area.width, area.height) / 3)
        var c = p
        for _ in 0..<60 {
            c = CGPoint(x: CGFloat.random(in: margin...maxX), y: CGFloat.random(in: margin...maxY))
            if hypot(c.x - p.x, c.y - p.y) >= minDistance { break }
        }
        return CalibrationTarget(center: c, diameter: d)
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
            HStack(spacing: 14) {
                Stepper("Aantal doelen: \(cal.total)", value: $cal.total, in: 20...120, step: 10)
                    .frame(maxWidth: 220)
                Text("ongeveer \(max(1, cal.total / 40)) min")
                    .foregroundColor(.secondary)
                Spacer()
                if case .done = cal.phase {
                    Button("Bekijk analyse") { model.section = .analyse }
                }
                Button("Start kalibratie") { cal.start() }
                    .buttonStyle(.borderedProminent)
            }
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
