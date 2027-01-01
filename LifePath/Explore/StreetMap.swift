import Core
import SwiftUI

/// The streets around a place as ready paths in metres, north up.
struct ReachPaths: Sendable {
    var all = Path(), been = Path()

    init(_ a: Around) {
        for b in a.blocks {
            let p = b.coords.map { Self.at($0, a) }
            all.addLines(p)
            if b.been { been.addLines(p) }
        }
    }

    /// Metres right of and below the middle.
    static func at(_ p: (lat: Double, lon: Double), _ a: Around) -> CGPoint {
        CGPoint(x: (p.lon - a.lon) * PlaceGrid.mPerLat * cos(a.lat * .pi / 180), y: (a.lat - p.lat) * PlaceGrid.mPerLat)
    }
}

/// Streets around a walk, drawn by the app itself: pale, yours in orange, the walk in dots that become a line where you have been.
struct StreetMap: View, Animatable {
    struct Frame: Equatable { var scale = 0.1, x = 0.0, y = 0.0 }   // points per metre, and the metres in the middle

    let paths: ReachPaths
    var walk: [CGPoint] = []
    var done: [CGPoint] = []
    var frame: Frame
    let middle: CGPoint
    nonisolated var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(frame.scale, AnimatablePair(frame.x, frame.y)) }
        set { frame.scale = newValue.first; frame.x = newValue.second.first; frame.y = newValue.second.second }
    }

    func point(_ p: CGPoint) -> CGPoint { Self.point(p, frame, middle) }
    static func point(_ p: CGPoint, _ f: Frame, _ middle: CGPoint) -> CGPoint { CGPoint(x: middle.x + (p.x - f.x) * f.scale, y: middle.y + (p.y - f.y) * f.scale) }

    /// All of it inside `room`.
    static func fit(_ points: [CGPoint], _ room: CGSize) -> Frame {
        guard let a = points.map(\.x).min(), let b = points.map(\.x).max(), let c = points.map(\.y).min(), let d = points.map(\.y).max() else { return Frame() }
        return Frame(scale: min(Double(room.width) / max(b - a, 300), Double(room.height) / max(d - c, 300)), x: (a + b) / 2, y: (c + d) / 2)
    }

    var body: some View {
        Canvas { g, size in
            let to = CGAffineTransform(a: frame.scale, b: 0, c: 0, d: frame.scale, tx: middle.x - frame.x * frame.scale, ty: middle.y - frame.y * frame.scale)
            func draw(_ p: Path, _ c: Color, _ w: CGFloat, _ dash: [CGFloat] = []) {
                g.stroke(p.applying(to), with: .color(c), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round, dash: dash))
            }
            func line(_ p: [CGPoint]) -> Path { Path { $0.addLines(p) } }
            let thick = min(max(frame.scale * 12, 1), 5)
            draw(paths.all, .muted.opacity(0.28), thick)
            draw(paths.been, .satsuma.opacity(0.38), thick)
            if walk.count > 1 { draw(line(walk), .page, 10); draw(line(walk), .satsuma, 6, [0.1, 10]) }
            if done.count > 1 { draw(line(done), .page, 10); draw(line(done), .satsuma, 6) }
        }
        .accessibilityHidden(true)
    }
}

/// The white handle you pull.
struct Handle: View {
    var body: some View {
        Circle().fill(.white).frame(width: 32, height: 32)
            .overlay { Circle().fill(Color.satsuma).frame(width: 10, height: 10) }
            .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
            .accessibilityHidden(true)
    }
}
