import AppKit
import SwiftUI

// MARK: - Design system: grouped sections and rows, in the style of System Settings

enum Design {
    static let corner: CGFloat = 10
    static let rowPadding = EdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14)
    static let contentWidth: CGFloat = 780
    static var cardFill: Color { Color(nsColor: .controlBackgroundColor) }
    static var cardStroke: Color { Color.primary.opacity(0.08) }
}

/// The rounded background of a group.
struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: Design.corner, style: .continuous).fill(Design.cardFill))
            .overlay(RoundedRectangle(cornerRadius: Design.corner, style: .continuous).strokeBorder(Design.cardStroke))
            .clipShape(RoundedRectangle(cornerRadius: Design.corner, style: .continuous))
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
}

/// A titled group of rows. Put `RowDivider()` between rows.
struct SettingsSection<Content: View>: View {
    var title: String?
    var footer: String?
    var trailing: AnyView?
    let content: Content

    init(_ title: String? = nil, footer: String? = nil, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if title != nil || trailing != nil {
                HStack(alignment: .firstTextBaseline) {
                    if let title = title {
                        Text(title).font(.headline)
                    }
                    Spacer()
                    if let trailing = trailing { trailing }
                }
                .padding(.horizontal, 4)
            }
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            if let footer = footer {
                Text(footer)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

struct RowDivider: View {
    var body: some View {
        Divider().padding(.leading, 14)
    }
}

/// Title (and optional explanation) on the left, a control on the right.
struct SettingRow<Accessory: View>: View {
    var title: String
    var subtitle: String?
    var subtitleColor: Color = .secondary
    let accessory: Accessory

    init(_ title: String, subtitle: String? = nil, subtitleColor: Color = .secondary,
         @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.subtitle = subtitle
        self.subtitleColor = subtitleColor
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(subtitleColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 16)
            accessory
        }
        .padding(Design.rowPadding)
    }
}

/// A switch row.
struct ToggleRow: View {
    var title: String
    var subtitle: String?
    var subtitleColor: Color = .secondary
    @Binding var isOn: Bool

    init(_ title: String, subtitle: String? = nil, subtitleColor: Color = .secondary, isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        self.subtitleColor = subtitleColor
        _isOn = isOn
    }

    var body: some View {
        SettingRow(title, subtitle: subtitle, subtitleColor: subtitleColor) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

/// A slider row with its value.
struct SliderRow: View {
    var title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var format: String = "%.2f"
    /// Custom text for the value, instead of `format`.
    var display: ((Double) -> String)? = nil
    var help: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 150, alignment: .leading)
            Slider(value: $value, in: range)
            Text(display?(value) ?? String(format: format, value))
                .monospacedDigit()
                .foregroundColor(.secondary)
                .frame(width: 84, alignment: .trailing)
        }
        .help(help ?? "")
        .padding(Design.rowPadding)
    }
}

/// A key combination drawn as small key caps.
struct KeyCaps: View {
    var keys: String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(keys.enumerated()), id: \.offset) { item in
                Text(String(item.element))
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .frame(minWidth: 16, minHeight: 16)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
            }
        }
        .foregroundColor(.secondary)
    }
}

/// A small coloured capsule with a dot, e.g. "Actief".
struct StatusPill: View {
    var text: String
    var color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.caption.weight(.medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.15)))
        .foregroundColor(color)
    }
}

/// A centred message for a page that has nothing to show yet.
struct EmptyState<Actions: View>: View {
    var symbol: String
    var title: String
    var message: String
    let actions: Actions

    init(symbol: String, title: String, message: String, @ViewBuilder actions: () -> Actions) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.accentColor)
                .frame(width: 76, height: 76)
                .background(Circle().fill(Color.accentColor.opacity(0.1)))
            Text(title).font(.title3.weight(.semibold))
            Text(message)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            HStack(spacing: 10) { actions }
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}

/// A red dot that gently pulses, for a recording in progress.
struct RecordingDot: View {
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle().fill(Color.red.opacity(0.25))
                .frame(width: 26, height: 26)
                .scaleEffect(pulse ? 1 : 0.6)
                .opacity(pulse ? 0 : 1)
            Circle().fill(Color.red).frame(width: 12, height: 12)
        }
        .frame(width: 28, height: 28)
        .onAppear {
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}

/// Coloured callout for a note or warning.
struct Callout: View {
    var symbol: String
    var color: Color
    var text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundColor(color)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color.opacity(0.1)))
    }
}

struct PermissionBanner: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 20))
                .foregroundColor(.white)
                .frame(width: 38, height: 38)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.orange))
            VStack(alignment: .leading, spacing: 3) {
                Text("Toestemming nodig").font(.headline)
                Text("Zet HumanMouse aan onder Systeeminstellingen › Privacy en beveiliging › Toegankelijkheid (macOS 12: Systeemvoorkeuren › Beveiliging en privacy). Kalibreren en analyseren werken ook zonder.")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Open instellingen") {
                model.refreshTrust(prompt: true)
                model.openAccessibilitySettings()
            }
            .controlSize(.large)
        }
        .padding(14)
        .card()
    }
}

/// The strip at the bottom of each page: what HumanMouse is doing, and Stop.
struct StatusBar: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var statusLine: StatusLine

    private var busy: Bool { model.isRunning || model.isAnalysing || model.isRecording }

    var body: some View {
        HStack(spacing: 10) {
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: model.idleEnabled ? "moon.zzz.fill" : "checkmark.circle.fill")
                    .foregroundColor(model.idleEnabled ? .indigo : .secondary)
                    .font(.callout)
            }
            Text(statusLine.text)
                .font(.callout)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(statusLine.text)
            Spacer()
            if model.isRunning {
                Button(action: { model.stop() }) {
                    Label("Stop", systemImage: "stop.fill")
                }
                .tint(.red)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.escape, modifiers: [])
                .help("Stopt de beweging (Esc). Zelf de muis bewegen stopt ook.")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 34)
        .background(.bar)
    }
}

/// Background shared by the plots.
struct PlotBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }
}

/// A set of samples drawn in one colour.
struct PlotSeries: Equatable {
    var samples: [TrajectorySample]
    var color: Color
}

/// Draws trajectories scaled to fit, one dot per mouse report (wider spacing = faster).
/// Use with `.equatable()`: it is redrawn only when the data changes, not on every model update.
struct TrajectoryPlot: View, Equatable {
    var series: [PlotSeries]
    var targetCenter: Vec2? = nil
    var targetWidth: Double = 0
    var showDots = true

    var body: some View {
        Canvas { context, size in
            var minX = Double.infinity, minY = Double.infinity
            var maxX = -Double.infinity, maxY = -Double.infinity
            for s in series {
                for p in s.samples {
                    minX = min(minX, p.position.x); maxX = max(maxX, p.position.x)
                    minY = min(minY, p.position.y); maxY = max(maxY, p.position.y)
                }
            }
            if let c = targetCenter {
                let r = targetWidth / 2
                minX = min(minX, c.x - r); maxX = max(maxX, c.x + r)
                minY = min(minY, c.y - r); maxY = max(maxY, c.y + r)
            }
            guard minX.isFinite else { return }

            let width = Double(size.width), height = Double(size.height)
            let pad = 14.0
            let spanX = max(maxX - minX, 1), spanY = max(maxY - minY, 1)
            let scale = min((width - 2 * pad) / spanX, (height - 2 * pad) / spanY)
            let ox = (width - spanX * scale) / 2 - minX * scale
            let oy = (height - spanY * scale) / 2 - minY * scale
            func map(_ v: Vec2) -> CGPoint { CGPoint(x: ox + v.x * scale, y: oy + v.y * scale) }

            if let c = targetCenter {
                let p = map(c)
                let r = max(3, targetWidth / 2 * scale)
                let rect = CGRect(x: Double(p.x) - r, y: Double(p.y) - r, width: 2 * r, height: 2 * r)
                context.fill(Path(ellipseIn: rect), with: .color(Color.yellow.opacity(0.35)))
                context.stroke(Path(ellipseIn: rect), with: .color(Color.orange.opacity(0.6)), lineWidth: 1)
            }
            for s in series where s.samples.count > 1 {
                var path = Path()
                path.move(to: map(s.samples[0].position))
                for p in s.samples.dropFirst() { path.addLine(to: map(p.position)) }
                context.stroke(path, with: .color(s.color.opacity(0.55)), lineWidth: 1.2)
                if showDots {
                    var dots = Path()  // one fill for all of them: far cheaper than one each
                    for p in s.samples {
                        let q = map(p.position)
                        dots.addEllipse(in: CGRect(x: Double(q.x) - 1.3, y: Double(q.y) - 1.3, width: 2.6, height: 2.6))
                    }
                    context.fill(dots, with: .color(s.color))
                }
            }
        }
        .modifier(PlotBackground())
    }
}

/// Scatter of movement time against index of difficulty, with a regression line per group.
/// Use with `.equatable()`: with a full profile it is thousands of dots.
struct FittsChart: View, Equatable {
    var real: [TrialFeatures]
    var simulated: [TrialFeatures]
    var realColor: Color = .accentColor
    var simulatedColor: Color = .orange

    var body: some View {
        // Worked out here, once per change, and not each time the window is drawn.
        let realFit = MotionMetrics(real), simulatedFit = MotionMetrics(simulated)
        return Canvas { context, size in
            let all = real + simulated
            guard !all.isEmpty else { return }
            let width = Double(size.width), height = Double(size.height)
            let left = 46.0, bottom = 30.0, top = 10.0, right = 12.0
            let maxID = max(all.map { $0.indexOfDifficulty }.max() ?? 1, 1) * 1.05
            let maxMT = max(all.map { $0.movementTime }.max() ?? 1, 0.2) * 1.05
            func map(_ id: Double, _ mt: Double) -> CGPoint {
                CGPoint(x: left + id / maxID * (width - left - right),
                        y: height - bottom - mt / maxMT * (height - bottom - top))
            }

            // Grid and labels.
            for k in 0...4 {
                let mt = maxMT * Double(k) / 4
                let p = map(0, mt)
                var line = Path()
                line.move(to: p)
                line.addLine(to: CGPoint(x: width - right, y: Double(p.y)))
                context.stroke(line, with: .color(Color(NSColor.separatorColor)), lineWidth: 0.5)
                context.draw(Text(String(format: "%.0f ms", mt * 1000)).font(.caption2).foregroundColor(.secondary),
                             at: CGPoint(x: left - 6, y: Double(p.y)), anchor: .trailing)
                let id = maxID * Double(k) / 4
                context.draw(Text(String(format: "%.1f", id)).font(.caption2).foregroundColor(.secondary),
                             at: CGPoint(x: Double(map(id, 0).x), y: height - bottom + 12), anchor: .center)
            }
            context.draw(Text("moeilijkheid (bits) = log₂(afstand / grootte + 1)").font(.caption2).foregroundColor(.secondary),
                         at: CGPoint(x: width - right, y: height - 4), anchor: .bottomTrailing)

            func drawGroup(_ f: [TrialFeatures], _ m: MotionMetrics, _ color: Color) {
                var dots = Path()  // one fill for all of them: far cheaper than one each
                for x in f {
                    let p = map(x.indexOfDifficulty, x.movementTime)
                    dots.addEllipse(in: CGRect(x: Double(p.x) - 2.5, y: Double(p.y) - 2.5, width: 5, height: 5))
                }
                context.fill(dots, with: .color(color.opacity(0.6)))
                var line = Path()
                line.move(to: map(0, max(0, m.fittsA)))
                line.addLine(to: map(maxID, max(0, m.fittsA + m.fittsB * maxID)))
                context.stroke(line, with: .color(color), lineWidth: 2)
            }
            drawGroup(simulated, simulatedFit, simulatedColor)
            drawGroup(real, realFit, realColor)
        }
        .modifier(PlotBackground())
    }
}

struct LegendItem: View {
    var color: Color
    var text: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(text).font(.caption).foregroundColor(.secondary)
        }
    }
}

/// The state of an update with its action. Compact: only shown when there is something
/// to do (sidebar, menu bar panel). Full: always shows the state (Settings).
struct UpdateCard: View {
    @EnvironmentObject var updater: Updater
    var compact: Bool

    var body: some View {
        switch updater.state {
        case let .available(changes):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundColor(.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Update beschikbaar").font(.callout.weight(.semibold))
                        Text(changes.count == 1 ? "1 wijziging" : "\(changes.count) wijzigingen")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                if !compact {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(changes.prefix(6).enumerated()), id: \.offset) { item in
                            Text("• " + item.element)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        if changes.count > 6 {
                            Text("en nog \(changes.count - 6)…").font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                Button(action: { updater.update() }) {
                    Text("Werk bij en herstart").frame(maxWidth: compact ? .infinity : nil)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(compact ? .small : .regular)
            }
            .padding(compact ? 10 : 0)
            .background(compact ? RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.accentColor.opacity(0.1)) : nil)
        case let .updating(step):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(step).font(.callout).lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(compact ? 10 : 0)
            .background(compact ? RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.05)) : nil)
        case let .failed(message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Button("Probeer opnieuw") { updater.check() }
                    .controlSize(.small)
            }
            .padding(compact ? 10 : 0)
        case .checking where !compact:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Controleren…").font(.callout).foregroundColor(.secondary)
                Spacer()
            }
        case .upToDate where !compact:
            Label("Je hebt de nieuwste versie", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundColor(.green)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .idle where !compact:
            Text("Nog niet gecontroleerd")
                .font(.callout)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        default:
            EmptyView()
        }
    }
}
