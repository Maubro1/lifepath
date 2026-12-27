import Foundation

/// The trips as the map draws them: your own lines, where you went, with how often each street was taken.
/// Never moved together: a new line down the middle (0.9.47) ran 6 m off the precise fixes, pulling strays onto the busy path (0.9.48) 4 m,
/// the trips themselves 1.7 m (26 places; owner, 27 Dec: "we started to draw the map too loosely from the data").
public enum CentreLines {
    public typealias Point = (x: Double, y: Double)
    public struct Line: Sendable {
        public var points: [Point]
        public var passes: [Double]   // per point, about how many times you went there
    }

    /// `trips` in pixels of a picture `w` x `h`; what lies outside is left out. `soft`: how much the lines are smoothed
    /// along their length. `beside`: how wide a street is when counting how often it was taken.
    public static func of(_ trips: [[Point]], width w: Int, height h: Int, soft: Double, beside: Double) -> [Line] {
        guard w > 8, h > 8 else { return [] }
        let gap = 2.0   // between the points of a line
        let (pieces, trip) = inside(trips, Double(w), Double(h), margin: 4 * beside, gap: gap)
        let lines = pieces.map { smoothed($0, by: soft / gap) }
        // How often: every trip's length per cell, at most there and back.
        let cell = max(gap, beside), cw = Int(Double(w) / cell) + 1, ch = Int(Double(h) / cell) + 1
        var count = [Float](repeating: 0, count: cw * ch), own: [Int: Double] = [:]
        for (k, t) in lines.enumerated() {
            for (a, b) in zip(t, t.dropFirst()) {
                let x = (a.x + b.x) / 2, y = (a.y + b.y) / 2
                if x >= 0, y >= 0, x < Double(w), y < Double(h) { own[Int(y / cell) * cw + Int(x / cell), default: 0] += hypot(b.x - a.x, b.y - a.y) }
            }
            if k + 1 == lines.count || trip[k + 1] != trip[k] {
                for (c, l) in own { count[c] += Float(min(2, l / cell)) }
                own.removeAll(keepingCapacity: true)
            }
        }
        let r = max(1, Int(4 * cell / gap)), step = max(1, r / 8)
        return lines.map { t in
            let raw = t.map { q -> Double in   // a square of three cells around it: a straight pass counts one
                let cx = Int((q.x / cell).rounded(.down)), cy = Int((q.y / cell).rounded(.down))
                var sum: Float = 0
                for y in (cy - 1)...(cy + 1) where y >= 0 && y < ch { for x in (cx - 1)...(cx + 1) where x >= 0 && x < cw { sum += count[y * cw + x] } }
                return max(1, Double(sum) / 3)
            }
            // Side streets push the count up where they cross: the middle one of a stretch decides, then the steps are smoothed out.
            let middle = raw.indices.map { i -> Double in
                let s = stride(from: max(0, i - r), through: min(raw.count - 1, i + r), by: step).map { raw[$0] }.sorted()
                return s[s.count / 2]
            }
            let passes = averaged(middle, r / 2), keep = Simplify.flat(t, within: 0.2, also: passes)
            return Line(points: keep.map { t[$0] }, passes: keep.map { passes[$0] })
        }
    }

    /// The parts of the trips in the picture, a point every `gap`, and which trip each came from.
    private static func inside(_ trips: [[Point]], _ w: Double, _ h: Double, margin m: Double, gap: Double) -> (pieces: [[Point]], trip: [Int]) {
        var pieces: [[Point]] = [], from: [Int] = []
        for (k, t) in trips.enumerated() {
            var run: [Point] = []
            func close() {
                if run.count > 1 { pieces.append(even(run, gap)); from.append(k) }
                run = []
            }
            for (a, b) in zip(t, t.dropFirst()) {
                if max(a.x, b.x) < -m || max(a.y, b.y) < -m || min(a.x, b.x) > w + m || min(a.y, b.y) > h + m { close(); continue }
                if run.isEmpty { run = [a] }
                run.append(b)
            }
            close()
        }
        return (pieces, from)
    }

    /// A point per `gap` of length, and every corner.
    private static func even(_ p: [Point], _ gap: Double) -> [Point] {
        var out = [p[0]]
        for (a, b) in zip(p, p.dropFirst()) {
            let d = hypot(b.x - a.x, b.y - a.y)
            guard d > 0.01 else { continue }
            let n = max(1, Int((d / gap).rounded()))
            for i in 1...n { let f = Double(i) / Double(n); out.append((a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f)) }
        }
        return out
    }

    /// Smoothed along its length by a Gaussian of `sigma` points; the ends stay, so what was joined stays joined.
    private static func smoothed(_ p: [Point], by sigma: Double) -> [Point] {
        guard sigma > 0.3, p.count > 2 else { return p }
        let weight = (0...Int((2.5 * sigma).rounded(.up))).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        return p.indices.map { i in
            var x = p[i].x, y = p[i].y, sum = 1.0
            for k in stride(from: 1, through: min(weight.count - 1, i, p.count - 1 - i), by: 1) {
                x += weight[k] * (p[i - k].x + p[i + k].x); y += weight[k] * (p[i - k].y + p[i + k].y); sum += 2 * weight[k]
            }
            return (x / sum, y / sum)
        }
    }

    private static func averaged(_ v: [Double], _ r: Int) -> [Double] {
        var sum = [0.0]
        for x in v { sum.append(sum[sum.count - 1] + x) }
        return v.indices.map { i in let a = max(0, i - r), b = min(v.count, i + r + 1); return (sum[b] - sum[a]) / Double(b - a) }
    }
}

extension Simplify {
    /// Indices to keep so that every point stays `within` of the line, and `also` within a tenth of its value.
    static func flat(_ p: [CentreLines.Point], within: Double, also v: [Double]) -> [Int] {
        guard p.count > 2 else { return Array(p.indices) }
        var keep = [Bool](repeating: false, count: p.count), stack = [(0, p.count - 1)]
        keep[0] = true; keep[p.count - 1] = true
        while let (a, b) = stack.popLast() {
            guard b - a > 1 else { continue }
            let dx = p[b].x - p[a].x, dy = p[b].y - p[a].y, l = hypot(dx, dy)
            var worst = 1.0, at = -1
            for i in (a + 1)..<b {
                let far = l > 0.01 ? abs((p[i].x - p[a].x) * dy - (p[i].y - p[a].y) * dx) / l : hypot(p[i].x - p[a].x, p[i].y - p[a].y)
                let f = Double(i - a) / Double(b - a), off = max(far / within, abs(v[a] + (v[b] - v[a]) * f - v[i]) / (0.1 * v[i]))
                if off > worst { worst = off; at = i }
            }
            if at > 0 { keep[at] = true; stack.append((a, at)); stack.append((at, b)) }
        }
        return p.indices.filter { keep[$0] }
    }
}
