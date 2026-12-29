import Core
import SwiftUI

/// A round on its streets, small: dots are still to walk.
struct RoundPicture: View {
    let around: Around
    let walk: Around.Walk

    var body: some View {
        Canvas { g, size in
            let c = walk.coords, a = c.map(\.lat).min()!, b = c.map(\.lat).max()!, l = c.map(\.lon).min()!, r = c.map(\.lon).max()!
            let k = cos(around.lat * .pi / 180), s = min((size.width - 36) / max((r - l) * k, 1e-6), (size.height - 28) / max(b - a, 1e-6))
            func at(_ p: (lat: Double, lon: Double)) -> CGPoint { CGPoint(x: size.width / 2 + (p.lon - (l + r) / 2) * k * s, y: size.height / 2 - (p.lat - (a + b) / 2) * s) }
            var pale = Path(), been = Path()
            let frame = CGRect(origin: .zero, size: size)
            for b in around.blocks {
                let p = Path { $0.addLines(b.coords.map(at)) }
                guard p.boundingRect.intersects(frame) else { continue }
                if b.been { been.addPath(p) } else { pale.addPath(p) }
            }
            g.stroke(pale, with: .color(.muted.opacity(0.35)), lineWidth: 1.5)
            g.stroke(been, with: .color(.satsuma.opacity(0.35)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            g.stroke(Path { $0.addLines(c.map(at)) }, with: .color(.satsuma), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round, dash: [0.1, 9]))
            let o = at(c[0])
            g.fill(Path(ellipseIn: CGRect(x: o.x - 7, y: o.y - 7, width: 14, height: 14)), with: .color(.page))
            g.fill(Path(ellipseIn: CGRect(x: o.x - 5, y: o.y - 5, width: 10, height: 10)), with: .color(.ink))
        }
        .accessibilityHidden(true)
    }
}

/// Your ways between two spots: the usual one thick, others thinner, the one never taken in dots.
struct WaysPicture: View {
    let ways: UsualWays
    let untaken: Around.Walk?

    static let colours: [Color] = [.satsuma, .earth, Color(UIColor(Palette.navy)), .muted]

    var body: some View {
        Canvas { g, size in
            let lines: [[[(lat: Double, lon: Double)]]] = ways.ways.prefix(4).map(\.lines)
            var fit: [(lat: Double, lon: Double)] = [ways.home, ways.to]
            for w in lines { for l in w { fit += l } }
            if let u = untaken { fit += u.coords }
            let a = fit.map(\.lat).min()!, b = fit.map(\.lat).max()!, c = fit.map(\.lon).min()!, d = fit.map(\.lon).max()!
            let k: Double = cos((a + b) / 2 * .pi / 180), wide = Double(size.width) - 32, high = Double(size.height) - 32
            let s: Double = min(wide / max((d - c) * k, 1e-6), high / max(b - a, 1e-6))
            func at(_ p: (lat: Double, lon: Double)) -> CGPoint { CGPoint(x: size.width / 2 + (p.lon - (c + d) / 2) * k * s, y: size.height / 2 - (p.lat - (a + b) / 2) * s) }
            for (i, w) in lines.enumerated().reversed() {
                var path = Path()
                for l in w { path.addLines(l.map(at)) }
                g.stroke(path, with: .color(Self.colours[i]), style: StrokeStyle(lineWidth: i == 0 ? 5 : 2.5, lineCap: .round, lineJoin: .round))
            }
            if let u = untaken { g.stroke(Path { $0.addLines(u.coords.map(at)) }, with: .color(.ink), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [0.1, 7])) }
            for p in [ways.home, ways.to] {
                let q = at(p)
                g.fill(Path(ellipseIn: CGRect(x: q.x - 7, y: q.y - 7, width: 14, height: 14)), with: .color(.card))
                g.fill(Path(ellipseIn: CGRect(x: q.x - 5, y: q.y - 5, width: 10, height: 10)), with: .color(.ink))
            }
        }
        .accessibilityHidden(true)
    }
}
