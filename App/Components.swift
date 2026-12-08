import AppKit
import SwiftUI

struct PageHeader: View {
    var title: String
    var subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.largeTitle.bold())
            Text(subtitle).foregroundColor(.secondary)
        }
    }
}

struct SliderRow: View {
    var title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var format: String

    var body: some View {
        HStack {
            Text(title).frame(width: 110, alignment: .leading)
            Slider(value: $value, in: range)
            Text(String(format: format, value))
                .monospacedDigit()
                .foregroundColor(.secondary)
                .frame(width: 70, alignment: .trailing)
        }
    }
}

struct PermissionBanner: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
                .font(.title2)
            VStack(alignment: .leading, spacing: 4) {
                Text("Toestemming nodig").bold()
                Text("HumanMouse mag de muis pas besturen als je het aanzet onder Systeemvoorkeuren → Beveiliging en privacy → Privacy → Toegankelijkheid. Analyseren en kalibreren werken ook zonder.")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            VStack(spacing: 6) {
                Button("Open instellingen") { model.openAccessibilitySettings() }
                Button("Controleer opnieuw") { model.refreshTrust(prompt: true) }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
    }
}

struct StatusBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            if model.isRunning || model.isAnalysing || model.isRecording {
                ProgressView().controlSize(.small)
            }
            Text(model.status)
                .foregroundColor(.secondary)
                .lineLimit(2)
            Spacer()
            if model.isRunning {
                Button("Stop") { model.stop() }
                    .keyboardShortcut(.escape, modifiers: [])
                    .help("Stopt de beweging (Esc). Zelf de muis bewegen stopt ook.")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color(NSColor.windowBackgroundColor))
    }
}

/// A set of samples drawn in one colour.
struct PlotSeries {
    var samples: [TrajectorySample]
    var color: Color
}

/// Draws trajectories scaled to fit, one dot per mouse report (wider spacing = faster).
struct TrajectoryPlot: View {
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
                    for p in s.samples {
                        let q = map(p.position)
                        let dot = CGRect(x: Double(q.x) - 1.3, y: Double(q.y) - 1.3, width: 2.6, height: 2.6)
                        context.fill(Path(ellipseIn: dot), with: .color(s.color))
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(NSColor.separatorColor)))
    }
}

/// Scatter of movement time against index of difficulty, with a regression line per group.
struct FittsChart: View {
    var real: [TrialFeatures]
    var simulated: [TrialFeatures]
    var realColor: Color = .accentColor
    var simulatedColor: Color = .orange

    var body: some View {
        Canvas { context, size in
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

            func drawGroup(_ f: [TrialFeatures], _ color: Color) {
                for x in f {
                    let p = map(x.indexOfDifficulty, x.movementTime)
                    context.fill(Path(ellipseIn: CGRect(x: Double(p.x) - 2.5, y: Double(p.y) - 2.5, width: 5, height: 5)),
                                 with: .color(color.opacity(0.7)))
                }
                let m = MotionMetrics(f)
                var line = Path()
                line.move(to: map(0, max(0, m.fittsA)))
                line.addLine(to: map(maxID, max(0, m.fittsA + m.fittsB * maxID)))
                context.stroke(line, with: .color(color), lineWidth: 2)
            }
            drawGroup(simulated, simulatedColor)
            drawGroup(real, realColor)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(NSColor.separatorColor)))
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
