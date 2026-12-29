import Core
import SwiftUI

/// The streets around a place as ready paths in metres, north up, so a finger can move over them without work.
struct ReachPaths: Sendable {
    static let longest = 30                    // minutes on foot
    var all = Path(), been = Path()
    var new = [Path](repeating: Path(), count: longest + 1), known = [Path](repeating: Path(), count: longest + 1)   // by the minute you get there
    private var far = [[Double]](repeating: [Double](repeating: 0, count: longest + 1), count: 24)                   // per 15 degrees: how far out that is
    var streets: [(all: Int, unseen: [(name: String, away: Double)])] = []                                         // per minute
    var days: [Int] = [], outings = 0

    /// `whole`: also what you reach by the minute, not only the streets.
    init(_ a: Around, whole: Bool = true) {
        for b in a.blocks {
            let p = b.coords.map { Self.at($0, a) }
            all.addLines(p)
            if b.been { been.addLines(p) }
            guard whole, let away = b.away else { continue }
            let m = Int((away / Around.pace / 60).rounded(.up))
            guard m <= Self.longest else { continue }
            if b.been { known[m].addLines(p) } else { new[m].addLines(p) }
            for q in [p[0], p[p.count - 1]] {
                let k = Int((atan2(q.x, -q.y) * 180 / .pi + 367.5) / 15) % 24
                far[k][m] = max(far[k][m], hypot(q.x, q.y))
            }
        }
        guard whole else { return }
        for k in far.indices { for m in 1...Self.longest { far[k][m] = max(far[k][m], far[k][m - 1]) } }
        streets = (0...Self.longest).map { a.streets(minutes: Double($0)) }
        days = a.daysOut; outings = a.outings
    }

    /// Metres right of and below the middle, and back.
    static func at(_ p: (lat: Double, lon: Double), _ a: Around) -> CGPoint {
        CGPoint(x: (p.lon - a.lon) * PlaceGrid.mPerLat * cos(a.lat * .pi / 180), y: (a.lat - p.lat) * PlaceGrid.mPerLat)
    }
    static func spot(_ p: CGPoint, _ a: Around) -> (lat: Double, lon: Double) {
        (a.lat - p.y / PlaceGrid.mPerLat, a.lon + p.x / (PlaceGrid.mPerLat * cos(a.lat * .pi / 180)))
    }

    /// How far out you get in a direction, along the streets.
    func reach(_ degrees: Double, _ minutes: Double) -> Double {
        let row = far[Int((degrees + 367.5) / 15) % 24], m = min(max(minutes, 0), Double(Self.longest)), i = Int(m)
        let r = i < Self.longest ? row[i] + (row[i + 1] - row[i]) * (m - Double(i)) : row[i]
        return max(r, m * 60 * Around.pace * 0.35)   // a canal in the way still leaves the handle free of the door
    }
    /// And the other way round: how long it takes to get there.
    func minutes(_ degrees: Double, _ metres: Double) -> Double { (0...Self.longest).map(Double.init).first { reach(degrees, $0) >= metres } ?? Double(Self.longest) }
}

/// Explore's own map: what you can reach is clear and the rest misty, or a beam over the side you never go, or what is still in the light.
struct ReachMap: View, Animatable {
    enum Lens: String, CaseIterable, Identifiable { case door = "10 minutes", side = "Unseen side", dark = "Before dark"; var id: String { rawValue } }
    static let ring = 1760.0, wide = 18.0

    let paths: ReachPaths
    let lens: Lens
    var minutes: Double        // shown clear
    var turn: Double           // the beam, degrees
    var scale: Double          // points per metre
    var walk: [CGPoint] = []   // metres
    let middle: CGPoint        // the door on the screen
    nonisolated var animatableData: AnimatablePair<AnimatablePair<Double, Double>, Double> {
        get { AnimatablePair(AnimatablePair(minutes, turn), scale) }
        set { minutes = newValue.first.first; turn = newValue.first.second; scale = newValue.second }
    }

    private static let mist = Color(UIColor(Palette.fog)), night = Color(UIColor(Hex(light: 0x5A4E4A, dark: 0x0E0C0B))), lit = Color(UIColor(Hex(light: 0xF3F0E9, dark: 0x453D30)))

    var body: some View {
        Canvas { g, size in
            let to = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: middle.x, ty: middle.y)
            func draw(_ g: inout GraphicsContext, _ p: Path, _ c: Color, _ w: CGFloat) {
                g.stroke(p.applying(to), with: .color(c), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            }
            let dark = lens == .dark, whole = Path(CGRect(origin: .zero, size: size)), thick = min(max(scale * 12, 1), 3.2)
            g.fill(whole, with: .color(dark ? Self.night : Self.mist))
            draw(&g, paths.all, dark ? .white.opacity(0.10) : .muted.opacity(0.22), max(0.6, thick * 0.6))
            if lens != .dark { draw(&g, paths.been, .satsuma.opacity(lens == .side ? 0.75 : 0.28), thick) }

            if lens == .side {
                var beam = Path()
                beam.move(to: middle)
                beam.addArc(center: middle, radius: Self.ring * scale, startAngle: .degrees(turn - Self.wide - 90), endAngle: .degrees(turn + Self.wide - 90), clockwise: false)
                beam.closeSubpath()
                g.drawLayer { l in
                    l.clip(to: beam)
                    l.fill(whole, with: .color(.card))
                    draw(&l, paths.all, .muted.opacity(0.85), thick)
                    draw(&l, paths.been, .satsuma, thick * 1.5)
                }
                for (k, n) in paths.days.enumerated() {
                    let a = (Double(k) * 5 + 2.5) * .pi / 180, x = sin(a), y = -cos(a), r = Self.ring * scale
                    let lit = abs((Double(k) * 5 + 2.5 - turn + 900).truncatingRemainder(dividingBy: 360) - 180) <= Self.wide
                    let long = n == 0 ? 0.1 : 6 + 12 * min(1, Double(n) / 12).squareRoot()
                    g.stroke(Path { $0.move(to: CGPoint(x: middle.x + x * r, y: middle.y + y * r)); $0.addLine(to: CGPoint(x: middle.x + x * (r + long), y: middle.y + y * (r + long))) },
                             with: .color(n == 0 ? .ink.opacity(lit ? 0.9 : 0.35) : .satsuma.opacity(lit ? 1 : 0.7)), style: StrokeStyle(lineWidth: n == 0 ? 3 : 4, lineCap: .round))
                }
            } else {
                let last = min(ReachPaths.longest, max(0, Int(minutes.rounded(.down))))
                if minutes > 0.5 {
                    g.drawLayer { l in   // the ground along every street you can reach, its edge soft
                        l.addFilter(.blur(radius: max(3, 28 * scale)))
                        for m in 0...last { for p in [paths.new[m], paths.known[m]] { draw(&l, p, dark ? Self.lit : .card, 150 * scale) } }
                    }
                    for m in 0...last { draw(&g, paths.new[m], .muted.opacity(dark ? 0.45 : 0.8), thick) }
                    for m in 0...last { draw(&g, paths.known[m], .satsuma.opacity(0.85), thick * 1.5) }
                }
            }
            if walk.count > 1 {
                let line = Path { $0.addLines(walk) }
                draw(&g, line, .page, 9); draw(&g, line, .satsuma, 5)
            }
            g.fill(Path(ellipseIn: CGRect(x: middle.x - 12, y: middle.y - 12, width: 24, height: 24)), with: .color(.page))
            g.fill(Path(ellipseIn: CGRect(x: middle.x - 8.5, y: middle.y - 8.5, width: 17, height: 17)), with: .color(.ink))
        }
        .accessibilityHidden(true)
    }
}

/// The white handle you pull, with what it stands at.
struct Handle: View {
    var text: String?
    var sun = false
    var body: some View {
        Circle().fill(sun ? Color.sun : .white).stroke(.white, lineWidth: sun ? 4 : 0).frame(width: 32, height: 32)
            .overlay { if !sun { Circle().fill(Color.satsuma).frame(width: 10, height: 10) } }
            .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
            .overlay(alignment: .top) {
                if let text {
                    Text(text).font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(Color.page).fixedSize()
                        .padding(.horizontal, 12).padding(.vertical, 6).background(Color.ink, in: .capsule).offset(y: -42)
                }
            }
            .accessibilityHidden(true)
    }
}

extension Color {
    static let sun = Color(red: 0.96, green: 0.65, blue: 0.22)
}
