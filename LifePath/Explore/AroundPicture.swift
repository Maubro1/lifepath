import Core
import SwiftUI

/// The streets around a spot, drawn from the map on the phone: orange where you have been, pale where not.
struct AroundPicture: View {
    enum Look: Equatable { case door, side(Around.Side), light(reach: Double) }
    let around: Around
    let look: Look
    let radius: Double                 // m from the middle to the nearest edge
    var walked: [(lat: Double, lon: Double)] = []

    var body: some View {
        Canvas { g, size in
            let s: Double = min(size.width, size.height) / 2 / radius, mid = CGPoint(x: size.width / 2, y: size.height / 2)
            let squeeze: Double = cos(around.lat * .pi / 180), kx: Double = PlaceGrid.mPerLat * squeeze * s, ky: Double = PlaceGrid.mPerLat * s
            func at(_ p: (lat: Double, lon: Double)) -> CGPoint { CGPoint(x: mid.x + (p.lon - around.lon) * kx, y: mid.y - (p.lat - around.lat) * ky) }
            // Few colours, so a handful of strokes instead of one per street.
            var pale = Path(), near = Path(), been = Path(), door = Path(), far = Path(), late = Path()
            for b in around.blocks {
                var line = Path()
                line.addLines(b.coords.map(at))
                guard line.boundingRect.intersects(CGRect(origin: .zero, size: size)) else { continue }
                let away = b.away ?? .infinity
                switch look {
                case .door:
                    if b.been { if away <= 300 { door.addPath(line) } else { been.addPath(line) } } else if away <= 630 { near.addPath(line) } else { pale.addPath(line) }
                case let .side(side):
                    if b.been { door.addPath(line) } else if Self.inside(b, side, around) { far.addPath(line) } else { pale.addPath(line) }
                case let .light(reach):
                    if away > reach { pale.addPath(line) } else if away < reach / 3 { late.addPath(line) } else if away < reach * 2 / 3 { been.addPath(line) } else { door.addPath(line) }
                }
            }
            if case let .side(side) = look {
                var wedge = Path()
                wedge.move(to: mid)
                wedge.addArc(center: mid, radius: radius * s, startAngle: .degrees(side.from - 90), endAngle: .degrees(side.from + side.width - 90), clockwise: false)
                wedge.closeSubpath()
                g.fill(wedge, with: .color(.satsuma.opacity(0.12)))
            }
            let round = { (w: CGFloat) in StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round) }
            g.stroke(pale, with: .color(.muted.opacity(0.28)), style: round(1))
            g.stroke(near, with: .color(.muted.opacity(0.75)), style: round(1.5))
            g.stroke(far, with: .color(.satsuma.opacity(0.5)), style: round(1.5))
            g.stroke(late, with: .color(.mustardLine), style: round(2.5))
            g.stroke(been, with: .color(look == .door ? .satsuma.opacity(0.45) : .sandLine), style: round(2.5))
            g.stroke(door, with: .color(.satsuma), style: round(2.5))
            if walked.count > 1 { g.stroke(Path { $0.addLines(walked.map(at)) }, with: .color(.satsuma), style: round(3.5)) }
            g.fill(Path(ellipseIn: CGRect(x: mid.x - 7, y: mid.y - 7, width: 14, height: 14)), with: .color(.card))
            g.fill(Path(ellipseIn: CGRect(x: mid.x - 5, y: mid.y - 5, width: 10, height: 10)), with: .color(.ink))
        }
        .accessibilityHidden(true)
    }

    private static func inside(_ b: Around.Block, _ s: Around.Side, _ a: Around) -> Bool {
        guard let p = b.coords.first else { return false }
        let x = (p.lon - a.lon) * cos(a.lat * .pi / 180), y = p.lat - a.lat
        let d = (atan2(x, y) * 180 / .pi - s.from + 720).truncatingRemainder(dividingBy: 360)
        return d <= s.width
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

private extension Color {
    static let mustardLine = Color(UIColor(Palette.mustard))
    static let sandLine = Color(UIColor(Palette.sand))
}
