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
