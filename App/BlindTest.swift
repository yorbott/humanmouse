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
    /// The replay is still drawing. Afterwards the animation stops, instead of redrawing
    /// both panels 60 times a second for nothing.
    @Published private(set) var isPlaying = false
    /// Play at half speed; changing it starts the replay again.
    @Published var slowMotion = false {
        didSet { if round != nil { replay() } }
    }
    /// Seconds of waiting before the movements start, in replay time.
    static let lead = 0.3
    private var stopPlaying: DispatchWorkItem?
    /// Right or wrong per answered round, for the progress dots.
    @Published private(set) var answers: [Bool] = []
    let total = 10

    private var trials: [Trial] = []
    private var usable: [Int] = []
    /// Movements not shown yet in this test, so no movement comes back in a later round.
    private var remaining: [Int] = []
    private var library: MotionLibrary?
    private var profile = HumanProfile.standard

    func start(app: AppModel) {
        let saved = app.savedTrials
        trials = saved.count >= MotionLibrary.minimumTemplates ? saved : app.lastTrials
        let library = MotionLibrary(trials: trials)
        guard library.isUsable else {
            message = "Nog te weinig bewegingen. Kalibreer eerst en klik daarna in Analyse op Bewaar in Mijn profiel."
            round = nil
            return
        }
        self.library = library
        usable = library.templates.map { $0.source }
        remaining = usable.shuffled()
        profile = app.personal ?? .standard
        message = nil
        number = 0
        correct = 0
        answers = []
        finished = false
        next()
    }

    func next() {
        guard number < total else {
            finished = true
            round = nil
            replay()
            return
        }
        // Drawn without putting back; only with fewer movements than rounds does one repeat.
        if remaining.isEmpty { remaining = usable.shuffled() }
        guard let index = remaining.popLast(), var library = library else { return }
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
        answers.append(right)
    }

    func replay() {
        playStart = Date()
        stopPlaying?.cancel()
        guard let r = round else {
            isPlaying = false
            return
        }
        isPlaying = true
        let length = max(r.a.last?.t ?? 0, r.b.last?.t ?? 0) + BlindTestModel.lead
        let wall = length / playbackRate + 0.1
        let item = DispatchWorkItem { [weak self] in self?.isPlaying = false }
        stopPlaying = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wall, execute: item)
    }

    /// Replay time per second of real time.
    var playbackRate: Double { slowMotion ? 0.5 : 1 }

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
            return "Bij gokken heb je gemiddeld 5 van de 10 goed. De nabootsing is overtuigend."
        case 8:
            return "Misschien zie je iets, misschien was het geluk. Doe de test nog eens."
        default:
            return "Waaraan zag je het? Met die informatie kan de nabootsing beter worden."
        }
    }
}

struct BlindTestView: View {
    @EnvironmentObject var model: AppModel
    /// Lives in the app, not in this page, so a test in progress survives a visit to another section.
    @EnvironmentObject var test: BlindTestModel

    var body: some View {
        Page("Echt of nep", subtitle: "Zie jij welke beweging echt is?") {
            if let message = test.message {
                Callout(symbol: "info.circle.fill", color: .blue, text: message)
            }

            if let r = test.round {
                roundView(r)
            } else if test.finished {
                resultView
            } else {
                EmptyState(symbol: "eye", title: "Echt of nep",
                           message: "Je ziet steeds twee keer dezelfde beweging: één echte van jou en één nagebootste, in willekeurige volgorde. Rond 5 van de 10 goed betekent dat ze niet uit elkaar te houden zijn.") {
                    Button(action: { test.start(app: model) }) {
                        Text("Start test").frame(minWidth: 100)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Toggle(isOn: $test.slowMotion) {
                    Label("Vertraagd", systemImage: "tortoise")
                }
                .toggleStyle(.button)
                .help("Speel de bewegingen op halve snelheid af")
                if test.round != nil || test.finished {
                    Button(action: { test.start(app: model) }) {
                        Label("Opnieuw beginnen", systemImage: "arrow.counterclockwise")
                    }
                    .help("Begin een nieuwe test van 10 rondes")
                }
            }
        }
    }

    // MARK: A round

    @ViewBuilder
    private func roundView(_ r: BlindTestModel.Round) -> some View {
        HStack(spacing: 14) {
            Text("Ronde \(test.number) van \(test.total)")
                .font(.headline)
                .monospacedDigit()
            progressDots
            Spacer()
            Button(action: { test.replay() }) {
                Label("Speel opnieuw", systemImage: "play.circle")
            }
            .keyboardShortcut(" ", modifiers: [])
            .help("Speel beide bewegingen opnieuw af (spatie)")
        }

        let bounds = ReplayPlot.bounds(r.a, r.b, target: r.target, width: r.width)
        HStack(spacing: 14) {
            panel("A", samples: r.a, round: r, bounds: bounds, isReal: r.realIsA)
            panel("B", samples: r.b, round: r, bounds: bounds, isReal: !r.realIsA)
        }

        HStack(spacing: 12) {
            if let right = test.lastAnswerRight {
                Image(systemName: right ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.title2)
                    .foregroundColor(right ? .green : .red)
                VStack(alignment: .leading, spacing: 1) {
                    Text(right ? "Goed gezien" : "Mis").font(.headline)
                    Text("\(r.realIsA ? "A" : "B") was de echte beweging.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button(action: { test.next() }) {
                    Text(test.number < test.total ? "Volgende" : "Bekijk uitslag").frame(minWidth: 110)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            } else {
                Text("Welke is echt?")
                    .font(.headline)
                Spacer()
                answerButton("A")
                answerButton("B")
            }
        }
        .padding(14)
        .card()
    }

    private func answerButton(_ name: String) -> some View {
        Button(action: { test.answer(aIsReal: name == "A") }) {
            HStack(spacing: 8) {
                Text("\(name) is echt")
                KeyCaps(keys: name)
            }
            .frame(minWidth: 110)
        }
        .controlSize(.large)
        .keyboardShortcut(KeyEquivalent(Character(name.lowercased())), modifiers: [])
    }

    private var progressDots: some View {
        HStack(spacing: 5) {
            ForEach(0..<test.total, id: \.self) { i in
                Circle()
                    .fill(i < test.answers.count ? (test.answers[i] ? Color.green : Color.red)
                          : i == test.answers.count ? Color.accentColor : Color.primary.opacity(0.15))
                    .frame(width: 7, height: 7)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: test.answers.count)
    }

    private func panel(_ name: String, samples: [TrajectorySample], round: BlindTestModel.Round,
                       bounds: CGRect, isReal: Bool) -> some View {
        let answered = test.lastAnswerRight != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(name)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(answered ? (isReal ? Color.accentColor : Color.orange) : Color.secondary))
                if answered {
                    Text(isReal ? "Echt" : "Nagebootst")
                        .font(.callout.weight(.medium))
                        .foregroundColor(isReal ? .accentColor : .orange)
                        .transition(.opacity)
                }
                Spacer()
            }
            // Animates only while replaying; afterwards the whole movement stays drawn.
            TimelineView(.animation(minimumInterval: nil, paused: !test.isPlaying)) { context in
                let elapsed = test.isPlaying
                    ? context.date.timeIntervalSince(test.playStart) * test.playbackRate - BlindTestModel.lead
                    : Double.infinity
                ReplayPlot(samples: samples, target: round.target, width: round.width, bounds: bounds,
                           time: elapsed)
            }
            .frame(height: 300)
        }
        .padding(12)
        .card()
        .animation(.easeInOut(duration: 0.2), value: answered)
    }

    // MARK: Result

    private var resultView: some View {
        HStack(spacing: 28) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.08), lineWidth: 12)
                Circle()
                    .trim(from: 0, to: CGFloat(test.correct) / CGFloat(test.total))
                    .stroke(resultColor, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text("\(test.correct)")
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("van \(test.total)")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
            }
            .frame(width: 130, height: 130)
            VStack(alignment: .leading, spacing: 10) {
                Text(resultTitle).font(.title2.weight(.semibold))
                Text(test.verdict)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: { test.start(app: model) }) {
                    Text("Nog een keer").frame(minWidth: 100)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .card()
    }

    private var resultColor: Color {
        test.correct <= 7 ? .green : test.correct == 8 ? .orange : .red
    }

    private var resultTitle: String {
        test.correct <= 7 ? "Niet te onderscheiden" : test.correct == 8 ? "Twijfelachtig" : "Je ziet het verschil"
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
        .modifier(PlotBackground())
    }
}
