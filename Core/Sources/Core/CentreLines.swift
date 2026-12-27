import Foundation

/// The trips as the map draws them: your own lines, with how often each street was taken. Only a stray track beside a busy path moves onto it.
/// 0.9.47 drew a new line down the middle of all trips together instead. There one stray track counted as much as the forty beside it, so
/// streets got loops and ran 6 m off (owner, 27 Dec: "we started to draw the map too loosely from the data").
public enum CentreLines {
    public typealias Point = (x: Double, y: Double)
    public struct Line: Sendable {
        public var points: [Point]
        public var passes: [Double]   // per point, about how many times you went there
    }

    /// `trips` in pixels of a picture `w` x `h`; what lies outside is left out. `spread` and `most`: see `gathered`. `soft`: how much the
    /// lines are smoothed along their length. `beside`: how wide a street is when counting how often it was taken.
    public static func of(_ trips: [[Point]], width w: Int, height h: Int, spread: Double, most: Double, soft: Double, beside: Double) -> [Line] {
        guard w > 8, h > 8 else { return [] }
        let gap = max(2, spread / 2.5)   // between the points of a line
        let (pieces, trip) = inside(trips, Double(w), Double(h), margin: 4 * max(spread, beside), gap: gap)
        let lines = gathered(pieces, trip, width: w, height: h, spread: spread, most: most, gap: gap).map { smoothed($0, by: soft / gap) }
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

    /// Every point moves sideways to where most trips are, looking about `spread` pixels around and moving at most `most`. Equal paths further
    /// apart than twice the spread keep their own place, and a trip on its own stays exactly where it was.
    private static func gathered(_ lines: [[Point]], _ trip: [Int], width w: Int, height h: Int, spread: Double, most: Double, gap: Double) -> [[Point]] {
        guard spread >= 2, lines.count > 1 else { return lines }
        let cell = gap, cw = Int(Double(w) / cell) + 3, ch = Int(Double(h) / cell) + 3, s = spread / cell
        let one = 1.15 / (2.5066 * s)   // what a single trip counts on its own line
        let reach = max(2, Int(spread / gap)), soft = (0...3).map { exp(-Double($0 * $0) / 2) }
        var now = lines, many = [Float](repeating: 0, count: cw * ch), own = many, touched: [Int] = []
        for _ in 0..<10 {
            for i in many.indices { many[i] = 0 }
            for (k, t) in now.enumerated() {
                // Shared out over the four cells around it: counted in one cell, straight streets waved from cell to cell.
                for p in t where p.x >= 0 && p.y >= 0 && p.x < Double(w) && p.y < Double(h) {
                    let fx = p.x / cell + 0.5, fy = p.y / cell + 0.5, i = Int(fx), j = Int(fy), a = Float(fx - Double(i)), b = Float(fy - Double(j)), c = j * cw + i
                    for (c, v) in [(c, (1 - a) * (1 - b)), (c + 1, a * (1 - b)), (c + cw, (1 - a) * b), (c + cw + 1, a * b)] {
                        if own[c] == 0 { touched.append(c) }
                        own[c] += v
                    }
                }
                if k + 1 == now.count || trip[k + 1] != trip[k] {   // each trip once per cell, however long it stayed there
                    for c in touched { many[c] += min(1, own[c]); own[c] = 0 }
                    touched.removeAll(keepingCapacity: true)
                }
            }
            blur(&many, cw, ch, s)
            func at(_ x: Double, _ y: Double) -> Double {
                let fx = x / cell + 0.5, fy = y / cell + 0.5, i = Int(fx), j = Int(fy), a = fx - Double(i), b = fy - Double(j), k = j * cw + i
                return (Double(many[k]) * (1 - a) + Double(many[k + 1]) * a) * (1 - b) + (Double(many[k + cw]) * (1 - a) + Double(many[k + cw + 1]) * a) * b
            }
            var moved = 0.0
            for k in now.indices where now[k].count > 4 {
                let t = now[k], first = lines[k]
                var any = false
                let off = t.indices.map { i -> Point in
                    let p = t[i], a = t[max(0, i - reach)], b = t[min(t.count - 1, i + reach)], l = hypot(b.x - a.x, b.y - a.y)
                    guard l > 0.5, p.x >= cell, p.y >= cell, p.x < Double(w) - cell, p.y < Double(h) - cell else { return (0, 0) }
                    let nx = -(b.y - a.y) / l, ny = (b.x - a.x) / l
                    let up = at(p.x + nx * cell / 2, p.y + ny * cell / 2), down = at(p.x - nx * cell / 2, p.y - ny * cell / 2)
                    let crowd = min(1, ((up + down) / 2 / one - 1.4) / 1.6)
                    guard crowd > 0 else { return (0, 0) }
                    any = true
                    let d = crowd * max(-spread, min(spread, spread * spread * 2 * (up - down) / (up + down) / cell))
                    return (nx * d, ny * d)
                }
                guard any else { continue }
                now[k] = t.indices.map { i in
                    var x = off[i].x, y = off[i].y, sum = 1.0
                    for j in 1...3 where i >= j && i + j < t.count { x += soft[j] * (off[i - j].x + off[i + j].x); y += soft[j] * (off[i - j].y + off[i + j].y); sum += 2 * soft[j] }
                    let gx = t[i].x + x / sum - first[i].x, gy = t[i].y + y / sum - first[i].y, f = min(1, most / max(hypot(gx, gy), 0.001))
                    let q: Point = (first[i].x + gx * f, first[i].y + gy * f)
                    moved = max(moved, hypot(q.x - t[i].x, q.y - t[i].y))
                    return q
                }
            }
            if moved < 0.4 { break }
        }
        return now
    }

    /// Two box blurs, together about a Gaussian of `s` cells. Rows and columns without anything near cost nothing.
    private static func blur(_ a: inout [Float], _ w: Int, _ h: Int, _ s: Double) {
        let r = max(1, Int((sqrt(6 * s * s + 1) - 1) / 2 + 0.5)), share = 1 / Float(2 * r + 1)
        var b = [Float](repeating: 0, count: w * h), sums = [Float](repeating: 0, count: w)
        a.withUnsafeMutableBufferPointer { a in b.withUnsafeMutableBufferPointer { b in sums.withUnsafeMutableBufferPointer { sums in
            var filled = (0..<h).map { y in (0..<w).contains { a[y * w + $0] != 0 } }
            for _ in 0..<2 {
                for y in 0..<h {   // along each row
                    let o = y * w
                    guard filled[y] else { for x in 0..<w { b[o + x] = 0 }; continue }
                    var sum: Float = 0
                    for x in 0..<min(r, w) { sum += a[o + x] }
                    for x in 0..<w {
                        if x + r < w { sum += a[o + x + r] }
                        if x > r { sum -= a[o + x - r - 1] }
                        b[o + x] = max(0, sum) * share
                    }
                }
                for x in 0..<w { sums[x] = 0 }   // then down all columns at once, which is far quicker than one by one
                for y in 0..<min(r, h) { for x in 0..<w { sums[x] += b[y * w + x] } }
                for y in 0..<h {
                    if y + r < h { for x in 0..<w { sums[x] += b[(y + r) * w + x] } }
                    if y > r { for x in 0..<w { sums[x] -= b[(y - r - 1) * w + x] } }
                    for x in 0..<w { a[y * w + x] = max(0, sums[x]) * share }
                }
                filled = (0..<h).map { y in filled[max(0, y - r)...min(h - 1, y + r)].contains(true) }
            }
        } } }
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
