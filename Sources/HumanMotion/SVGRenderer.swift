import Foundation

/// Renders trajectories as an SVG: the path on the left (one dot per mouse report, so
/// dot spacing shows speed), and speed over time on the right.
public enum SVGRenderer {
    private static let palette = ["#2563eb", "#dc2626", "#16a34a", "#9333ea", "#ea580c", "#0891b2", "#be185d", "#4d7c0f"]

    public static func render(
        _ trajectories: [[TrajectorySample]],
        target: Vec2? = nil,
        targetWidth: Double? = nil,
        title: String = "humanmouse"
    ) -> String {
        let width = 1200.0
        let height = 640.0
        let pathX = 30.0, pathY = 70.0, pathW = 660.0, pathH = 540.0
        let spX = 760.0, spY = 70.0, spW = 410.0, spH = 500.0

        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        func include(_ p: Vec2, _ r: Double = 0) {
            minX = min(minX, p.x - r); maxX = max(maxX, p.x + r)
            minY = min(minY, p.y - r); maxY = max(maxY, p.y + r)
        }
        for tr in trajectories { for s in tr { include(s.position) } }
        if let target = target { include(target, (targetWidth ?? 0) / 2) }
        if !minX.isFinite { minX = 0; maxX = 1; minY = 0; maxY = 1 }

        let spanX = max(maxX - minX, 1), spanY = max(maxY - minY, 1)
        let scale = min(pathW / spanX, pathH / spanY) * 0.94
        let ox = pathX + (pathW - spanX * scale) / 2 - minX * scale
        let oy = pathY + (pathH - spanY * scale) / 2 - minY * scale
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        func px(_ p: Vec2) -> String { "\(f(ox + p.x * scale)),\(f(oy + p.y * scale))" }

        var svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(Int(width))" height="\(Int(height))" viewBox="0 0 \(Int(width)) \(Int(height))" font-family="-apple-system, Helvetica, Arial, sans-serif">
        <rect width="100%" height="100%" fill="#ffffff"/>
        <text x="30" y="36" font-size="20" font-weight="600" fill="#111827">\(escape(title))</text>
        <text x="30" y="58" font-size="12" fill="#6b7280">Path (1 dot = 1 mouse report; wider spacing = faster)</text>
        <text x="\(f(spX))" y="58" font-size="12" fill="#6b7280">Speed (pt/s) over time (s)</text>
        <rect x="\(f(pathX))" y="\(f(pathY))" width="\(f(pathW))" height="\(f(pathH))" fill="#f9fafb" stroke="#e5e7eb"/>

        """

        if let target = target, let w = targetWidth {
            let c = Vec2(ox + target.x * scale, oy + target.y * scale)
            svg += "<circle cx=\"\(f(c.x))\" cy=\"\(f(c.y))\" r=\"\(f(max(2, w / 2 * scale)))\" fill=\"#fde68a\" fill-opacity=\"0.6\" stroke=\"#d97706\"/>\n"
        }

        for (i, tr) in trajectories.enumerated() where !tr.isEmpty {
            let color = palette[i % palette.count]
            let points = tr.map { px($0.position) }.joined(separator: " ")
            svg += "<polyline points=\"\(points)\" fill=\"none\" stroke=\"\(color)\" stroke-opacity=\"0.55\" stroke-width=\"1.2\"/>\n"
            for s in tr {
                let p = Vec2(ox + s.position.x * scale, oy + s.position.y * scale)
                svg += "<circle cx=\"\(f(p.x))\" cy=\"\(f(p.y))\" r=\"1.6\" fill=\"\(color)\"/>\n"
            }
        }

        // Speed panel.
        let speeds = trajectories.map { TrajectoryStats.smoothedSpeeds($0, window: 1) }
        let maxT = max(trajectories.compactMap { tr in tr.last.map { $0.t - (tr.first?.t ?? 0) } }.max() ?? 1, 0.05)
        let maxV = max(speeds.compactMap { $0.max() }.max() ?? 1, 1)
        svg += "<rect x=\"\(f(spX))\" y=\"\(f(spY))\" width=\"\(f(spW))\" height=\"\(f(spH))\" fill=\"#f9fafb\" stroke=\"#e5e7eb\"/>\n"
        for k in 0...4 {
            let fy = Double(k) / 4
            let y = spY + spH - fy * spH
            svg += "<line x1=\"\(f(spX))\" y1=\"\(f(y))\" x2=\"\(f(spX + spW))\" y2=\"\(f(y))\" stroke=\"#e5e7eb\"/>\n"
            svg += "<text x=\"\(f(spX - 6))\" y=\"\(f(y + 4))\" font-size=\"10\" fill=\"#6b7280\" text-anchor=\"end\">\(Int(maxV * fy))</text>\n"
            let x = spX + fy * spW
            svg += "<text x=\"\(f(x))\" y=\"\(f(spY + spH + 16))\" font-size=\"10\" fill=\"#6b7280\" text-anchor=\"middle\">\(String(format: "%.2f", maxT * fy))</text>\n"
        }
        for (i, tr) in trajectories.enumerated() where tr.count > 1 {
            let color = palette[i % palette.count]
            let t0 = tr[0].t
            let pts = zip(tr, speeds[i]).map { s, v in
                "\(f(spX + (s.t - t0) / maxT * spW)),\(f(spY + spH - v / maxV * spH))"
            }.joined(separator: " ")
            svg += "<polyline points=\"\(pts)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"1.5\"/>\n"
        }

        svg += "</svg>\n"
        return svg
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
