import AppKit
import SwiftUI

/// "Echt of nep": a real movement of yours and an imitation of the same move (start,
/// target, size), side by side in random order. If you cannot tell them apart, the
/// imitation is good. Each imitation is made without its own recording.
final class BlindTestModel: ObservableObject {
    struct Round {
        var a: [TrajectorySample]
        var b: [TrajectorySample]
        var realIsA: Bool
        var target: Vec2
        var width: Double
    }

    @Published private(set) var round: Round?
    @Published private(set) var number = 0
    @Published private(set) var correct = 0
    /// nil until answered; then whether the answer was right.
    @Published private(set) var lastAnswerRight: Bool?
    @Published private(set) var finished = false
    @Published private(set) var message: String?
    @Published private(set) var playStart = Date()
    let total = 10

    private var trials: [Trial] = []
    private var usable: [Int] = []
    private var library: MotionLibrary?
    private var profile = HumanProfile.standard

    func start(app: AppModel) {
        let saved = (try? TrialRecording.load(from: ProfileStore.personalRecordingURL))?.trials ?? []
        trials = saved.count >= MotionLibrary.minimumTemplates ? saved : app.lastTrials
        let library = MotionLibrary(trials: trials)
        guard library.isUsable else {
            message = "Nog te weinig bewegingen. Kalibreer eerst en klik op Opslaan als Mijn profiel."
            round = nil
            return
        }
        self.library = library
        usable = library.templates.map { $0.source }
        profile = app.personal ?? .standard
        message = nil
        number = 0
        correct = 0
        finished = false
        next()
    }

    func next() {
        guard number < total else {
            finished = true
            round = nil
            return
        }
        guard let index = usable.randomElement(), var library = library else { return }
        let real = trials[index]
        library.excludedSource = index
        let session = MotionSession(profile: profile, library: library)
        let fake = ProfileFitter.simulate(real, session: session)
        let realSamples = BlindTestModel.movementOnly(real.samples, until: real.pressTime)
        let fakeSamples = BlindTestModel.movementOnly(fake.samples, until: nil)
        let realIsA = Bool.random()
        round = Round(a: realIsA ? realSamples : fakeSamples, b: realIsA ? fakeSamples : realSamples,
                      realIsA: realIsA, target: real.target, width: real.width)
        number += 1
        lastAnswerRight = nil
        replay()
    }

    func answer(aIsReal: Bool) {
        guard let r = round, lastAnswerRight == nil else { return }
        let right = aIsReal == r.realIsA
        if right { correct += 1 }
        lastAnswerRight = right
    }

    func replay() {
        playStart = Date()
    }

    /// The movement itself, on the same footing for both: from the moment the cursor starts
    /// moving (the waiting before it would give the real one away) to the last report.
    static func movementOnly(_ samples: [TrajectorySample], until press: Double?) -> [TrajectorySample] {
        var s: [TrajectorySample] = []
        for x in samples {
            if let press = press, x.t > press + 1e-6 { break }
            if let last = s.last, last.position.distance(to: x.position) < 0.01 { continue }
            s.append(x)
        }
        guard s.count > 2,
              let moved = s.firstIndex(where: { $0.position.distance(to: s[0].position) > 2 }) else { return s }
        let o = max(0, moved - 1)
        let t0 = s[moved].t - 0.008
        var out = [TrajectorySample(t: 0, position: s[o].position)]
        for x in s[moved...] { out.append(TrajectorySample(t: x.t - t0, position: x.position)) }
        return out
    }

    /// The verdict after all rounds.
    var verdict: String {
        switch correct {
        case 0...7:
            return "Niet betrouwbaar te onderscheiden: bij gokken heb je gemiddeld 5 van de 10 goed. De nabootsing is overtuigend."
        case 8:
            return "Twijfelachtig: misschien zie je iets, misschien was het geluk. Doe de test nog eens."
        default:
            return "Je ziet het verschil. Vertel me waaraan, dan kan ik het verbeteren."
        }
    }
}

struct BlindTestView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var test = BlindTestModel()
    @State private var slowMotion = false

    var body: some View {
        Page {
            PageHeader(title: "Echt of nep",
                       subtitle: "Een echte beweging van jou en een nagebootste, in willekeurige volgorde. Welke is echt? Rond 5 van de 10 goed betekent: niet te onderscheiden.")

            HStack(spacing: 14) {
                if test.round != nil {
                    Text("Ronde \(test.number) van \(test.total)")
                        .monospacedDigit()
                    Text("\(test.correct) goed")
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                Toggle("Vertraagd (½×)", isOn: $slowMotion)
                Button(test.round == nil ? "Start test" : "Opnieuw beginnen") { test.start(app: model) }
                    .buttonStyle(.borderedProminent)
            }

            if let message = test.message {
                Label(message, systemImage: "info.circle")
                    .foregroundColor(.secondary)
            }

            if let r = test.round {
                let bounds = ReplayPlot.bounds(r.a, r.b, target: r.target, width: r.width)
                HStack(spacing: 14) {
                    panel("A", samples: r.a, round: r, bounds: bounds, isReal: r.realIsA)
                    panel("B", samples: r.b, round: r, bounds: bounds, isReal: !r.realIsA)
                }
                HStack(spacing: 10) {
                    Button("Speel opnieuw") { test.replay() }
                    Spacer()
                    if let right = test.lastAnswerRight {
                        Label(right ? "Goed!" : "Mis.", systemImage: right ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundColor(right ? .green : .red)
                        Text("\(r.realIsA ? "A" : "B") was echt.")
                        Button(test.number < test.total ? "Volgende" : "Uitslag") { test.next() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button("A is echt") { test.answer(aIsReal: true) }
                        Button("B is echt") { test.answer(aIsReal: false) }
                    }
                }
            } else if test.finished {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(test.correct) van de \(test.total) goed")
                            .font(.title2.bold())
                        Text(test.verdict)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
            } else if test.message == nil {
                Text("Druk op Start test. De bewegingen komen uit je opgeslagen bewegingen; de nagebootste wordt steeds gemaakt zonder de echte als voorbeeld.")
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func panel(_ name: String, samples: [TrajectorySample], round: BlindTestModel.Round,
                       bounds: CGRect, isReal: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).font(.headline)
                if test.lastAnswerRight != nil {
                    Text(isReal ? "echt" : "nagebootst")
                        .font(.caption)
                        .foregroundColor(isReal ? .accentColor : .orange)
                }
            }
            TimelineView(.animation) { context in
                let elapsed = context.date.timeIntervalSince(test.playStart) * (slowMotion ? 0.5 : 1)
                ReplayPlot(samples: samples, target: round.target, width: round.width, bounds: bounds,
                           time: elapsed - 0.3)
            }
            .frame(height: 300)
        }
    }
}

/// Draws a movement as it happened, up to `time` (s): the trail, every report as a dot,
/// and the cursor.
struct ReplayPlot: View {
    var samples: [TrajectorySample]
    var target: Vec2
    var width: Double
    var bounds: CGRect
    var time: Double

    static func bounds(_ a: [TrajectorySample], _ b: [TrajectorySample], target: Vec2, width: Double) -> CGRect {
        var minX = target.x - width / 2, maxX = target.x + width / 2
        var minY = target.y - width / 2, maxY = target.y + width / 2
        for p in a + b {
            minX = min(minX, p.position.x); maxX = max(maxX, p.position.x)
            minY = min(minY, p.position.y); maxY = max(maxY, p.position.y)
        }
        return CGRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
    }

    var body: some View {
        Canvas { context, size in
            let pad = 16.0
            let w = Double(size.width), h = Double(size.height)
            let scale = min((w - 2 * pad) / Double(bounds.width), (h - 2 * pad) / Double(bounds.height))
            let ox = (w - Double(bounds.width) * scale) / 2 - Double(bounds.minX) * scale
            let oy = (h - Double(bounds.height) * scale) / 2 - Double(bounds.minY) * scale
            func map(_ v: Vec2) -> CGPoint { CGPoint(x: ox + v.x * scale, y: oy + v.y * scale) }

            let c = map(target)
            let r = max(3, width / 2 * scale)
            let rect = CGRect(x: Double(c.x) - r, y: Double(c.y) - r, width: 2 * r, height: 2 * r)
            context.fill(Path(ellipseIn: rect), with: .color(Color.yellow.opacity(0.3)))
            context.stroke(Path(ellipseIn: rect), with: .color(Color.orange.opacity(0.5)), lineWidth: 1)

            let shown = samples.filter { $0.t <= max(time, 0) }
            guard let first = shown.first else { return }
            var path = Path()
            path.move(to: map(first.position))
            for p in shown.dropFirst() { path.addLine(to: map(p.position)) }
            context.stroke(path, with: .color(Color.primary.opacity(0.45)), lineWidth: 1.2)
            for p in shown {
                let q = map(p.position)
                context.fill(Path(ellipseIn: CGRect(x: Double(q.x) - 1.4, y: Double(q.y) - 1.4, width: 2.8, height: 2.8)),
                             with: .color(Color.primary.opacity(0.8)))
            }
            let cursor = map(shown[shown.count - 1].position)
            let dot = CGRect(x: Double(cursor.x) - 5, y: Double(cursor.y) - 5, width: 10, height: 10)
            context.fill(Path(ellipseIn: dot), with: .color(Color.accentColor))
            context.stroke(Path(ellipseIn: dot), with: .color(.white), lineWidth: 1.5)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(NSColor.separatorColor)))
    }
}
