import Foundation

/// Trips side by side in one street as one line down the middle, with how often it was taken: drawn next to each other they made a blob as wide
/// as the GPS happened to wander (owner, 27 Dec). All trips together are shrunk to their middle in one go, so nothing can come loose.
public enum CentreLines {
    public typealias Point = (x: Double, y: Double)
    public struct Line: Sendable {
        public var points: [Point]
        public var passes: [Double]   // per point, about how many times you went there
    }

    /// `trips` in pixels of a picture `w` x `h`. Trips closer than `reach` run together, holes up to `hole` across close, and `beside` is how
    /// wide a street is when counting how often it was taken.
    public static func of(_ trips: [[Point]], width w: Int, height h: Int, reach: Double, hole: Double, beside: Double) -> [Line] {
        guard w > 8, h > 8, !trips.isEmpty else { return [] }
        let n = w * h, half = UInt8(max(5, min(240, reach / 2 * 5)))   // distances in fifths of a pixel, see `SmallGaps`
        // How often: every trip's length per cell, at most there and back.
        let cell = max(2, beside), cw = Int(Double(w) / cell) + 1, ch = Int(Double(h) / cell) + 1
        var count = [Float](repeating: 0, count: cw * ch)
        var toLine = [UInt8](repeating: 255, count: n)
        for t in trips {
            var own: [Int: Double] = [:]
            for (a, b) in zip(t, t.dropFirst()) {
                let d = hypot(b.x - a.x, b.y - a.y), steps = max(1, Int((d * 2).rounded(.up)))
                if max(a.x, b.x) < 0 || max(a.y, b.y) < 0 || min(a.x, b.x) >= Double(w) || min(a.y, b.y) >= Double(h) { continue }
                for i in 0...steps {
                    let f = Double(i) / Double(steps), x = a.x + (b.x - a.x) * f, y = a.y + (b.y - a.y) * f
                    guard x >= 0, y >= 0, x < Double(w), y < Double(h) else { continue }
                    toLine[Int(y) * w + Int(x)] = 0
                    if i > 0 { own[Int(y / cell) * cw + Int(x / cell), default: 0] += d / Double(steps) }
                }
            }
            for (c, l) in own { count[c] += Float(min(2, l / cell)) }
        }
        var mask = [UInt8](repeating: 0, count: n)
        toLine.withUnsafeMutableBufferPointer { SmallGaps.spread($0.baseAddress!, w, h) }
        for i in 0..<n where toLine[i] <= half { mask[i] = 255 }
        if hole >= 2 { mask.withUnsafeMutableBufferPointer { SmallGaps.holes($0.baseAddress!, w, h, most: Int(hole)) } }
        for x in 0..<w { mask[x] = 0; mask[n - 1 - x] = 0 }
        for y in 0..<h { mask[y * w] = 0; mask[y * w + w - 1] = 0 }
        var depth = mask
        depth.withUnsafeMutableBufferPointer { SmallGaps.spread($0.baseAddress!, w, h) }
        thin(&mask, depth, toLine, w)
        return lines(mask, depth, w).map { p in
            let raw = p.map { q -> Double in   // a square of three cells around it: a straight pass counts one
                var sum = 0.0
                let cx = Int(q.x / cell), cy = Int(q.y / cell)
                for y in max(0, cy - 1)...min(ch - 1, max(0, cy + 1)) { for x in max(0, cx - 1)...min(cw - 1, max(0, cx + 1)) { sum += Double(count[y * cw + x]) } }
                return max(1, sum / 3)
            }
            // Side streets push the count up where they cross: the middle one of a stretch decides, then the steps are smoothed out.
            let r = Int(4 * cell), step = max(1, r / 8)
            let middle = raw.indices.map { i -> Double in
                let s = stride(from: max(0, i - r), through: min(raw.count - 1, i + r), by: step).map { raw[$0] }.sorted()
                return s[s.count / 2]
            }
            let soft = smoothed(p, by: max(1.5, reach * 0.6)), passes = averaged(middle, r / 2)
            let keep = Simplify.flat(soft, within: 0.12, also: passes)
            return Line(points: keep.map { soft[$0] }, passes: keep.map { passes[$0] })
        }
    }

    /// Takes pixels off from the outside in, never one that holds two parts together. Only on a trip itself can a line end, so no whiskers grow.
    private static func thin(_ mask: inout [UInt8], _ depth: [UInt8], _ toLine: [UInt8], _ w: Int) {
        let around = [1, 1 - w, -w, -w - 1, -1, w - 1, w, w + 1]
        let simple = (0..<256).map { b -> Bool in   // one stretch of line around it
            let x = (0..<8).map { b >> $0 & 1 == 1 }
            return [0, 2, 4, 6].filter { !x[$0] && (x[$0 + 1] || x[($0 + 2) % 8]) }.count == 1 && b.nonzeroBitCount >= 1
        }
        var rings = [[Int]](repeating: [], count: 256)
        for i in mask.indices where mask[i] != 0 { rings[Int(depth[i])].append(i) }
        func take(_ i: Int) -> Bool {
            var b = 0
            for k in 0..<8 where mask[i + around[k]] != 0 { b |= 1 << k }
            guard simple[b], b.nonzeroBitCount > 1 || toLine[i] > 7 else { return false }
            mask[i] = 0
            return true
        }
        var left: [Int] = []
        for ring in rings where !ring.isEmpty {
            left = (left + ring).filter { !take($0) }
            left = left.reversed().filter { !take($0) }   // the other way round too, so no side is favoured
        }
        var before = -1
        while left.count != before { before = left.count; left = left.filter { !take($0) } }
    }

    /// The thinned picture as lines: at a crossing the two straightest go on as one and the others end on it.
    private static func lines(_ mask: [UInt8], _ depth: [UInt8], _ w: Int) -> [[Point]] {
        let around = [1, -w, -1, w, 1 - w, -w - 1, w - 1, w + 1]   // straight ones first
        let on = mask.indices.filter { mask[$0] != 0 }
        func near(_ i: Int) -> [Int] {   // a slanted step that two straight ones make too is left out
            around.filter { s in
                guard mask[i + s] != 0 else { return false }
                if abs(s) == 1 || abs(s) == w { return true }
                let dx = [1, 1 - w, w + 1].contains(s) ? 1 : -1, dy = s - dx
                return mask[i + dx] == 0 && mask[i + dy] == 0
            }.map { i + $0 }
        }
        func place(_ i: Int) -> Point { (Double(i % w) + 0.5, Double(i / w) + 0.5) }
        var node: [Int: Int] = [:], nodes: [(at: Point, deep: Double)] = []
        for i in on where node[i] == nil && near(i).count > 2 {   // crossings: touching ones are one
            var all = [i], k = 0
            node[i] = nodes.count
            while k < all.count { for j in near(all[k]) where node[j] == nil && near(j).count > 2 { node[j] = nodes.count; all.append(j) }; k += 1 }
            let p = all.map(place), c = Double(all.count)
            nodes.append(((p.map(\.x).reduce(0, +) / c, p.map(\.y).reduce(0, +) / c), Double(all.map { depth[$0] }.max()!) / 5))
        }
        for i in on where near(i).count == 1 { node[i] = nodes.count; nodes.append((place(i), -1)) }   // ends
        struct Edge { var a, b: Int; var p: [Point] }
        var edges: [Edge] = [], done = Set<Int>()
        func walk(_ start: Int, _ first: Int, _ from: Int) {
            var p = [nodes[from].at], last = start, i = first
            while true {
                if let to = node[i] { p.append(nodes[to].at); if to != from || p.count > 4 { edges.append(Edge(a: from, b: to, p: p)) }; return }
                guard done.insert(i).inserted else { return }
                p.append(place(i))
                guard let next = near(i).first(where: { $0 != last && !done.contains($0) && !(node[$0] == from && p.count < 3) }) else { return }
                last = i; i = next
            }
        }
        for i in on { if let from = node[i] { for j in near(i) where node[j] != from || nodes[from].deep < 0 {
            if let to = node[j] { if from < to { edges.append(Edge(a: from, b: to, p: [nodes[from].at, nodes[to].at])) } } else if !done.contains(j) { walk(i, j, from) }
        } } }
        for i in on where node[i] == nil && !done.contains(i) {   // rings without a crossing
            var p: [Point] = [], at: Int? = i
            while let j = at { done.insert(j); p.append(place(j)); at = near(j).first { !done.contains($0) } }
            if p.count > 4 { edges.append(Edge(a: -1, b: -1, p: p + [p[0]])) }
        }
        func length(_ p: [Point]) -> Double { zip(p, p.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) } }
        // A stub that hardly leaves the street is no street.
        edges.removeAll { e in
            guard e.a >= 0, (nodes[e.a].deep < 0) != (nodes[e.b].deep < 0) else { return false }
            return length(e.p) < max(nodes[e.a].deep, nodes[e.b].deep) * 1.3 + 3
        }
        var at: [Int: [(edge: Int, start: Bool)]] = [:]
        for (k, e) in edges.enumerated() where e.a >= 0 { at[e.a, default: []].append((k, true)); at[e.b, default: []].append((k, false)) }
        func way(_ e: (edge: Int, start: Bool), _ deep: Double) -> Point {   // where it heads, seen a little past the crossing
            let p = edges[e.edge].p, q = e.start ? p : p.reversed(), k = min(q.count - 1, Int(deep) + 6), d = hypot(q[k].x - q[0].x, q[k].y - q[0].y)
            return d > 0 ? ((q[k].x - q[0].x) / d, (q[k].y - q[0].y) / d) : (0, 0)
        }
        var join: [Int: Int] = [:]   // edge end (2 * edge, + 1 for its far end) to the one it goes on in
        for (v, ends) in at where ends.count > 1 {
            var pairs: [(Double, Int, Int)] = []
            let ways = ends.map { way($0, nodes[v].deep) }
            for i in ends.indices { for j in ends.indices where j > i && ends[i].edge != ends[j].edge { pairs.append((ways[i].x * ways[j].x + ways[i].y * ways[j].y, i, j)) } }
            var used = Set<Int>()
            for (c, i, j) in pairs.sorted(by: { $0.0 < $1.0 }) where c < -0.5 || ends.count == 2 {
                if used.contains(i) || used.contains(j) { continue }
                used.formUnion([i, j])
                let a = ends[i].edge * 2 + (ends[i].start ? 0 : 1), b = ends[j].edge * 2 + (ends[j].start ? 0 : 1)
                join[a] = b; join[b] = a
            }
        }
        var out: [[Point]] = [], seen = Set<Int>()
        func follow(_ first: Int) {   // `first`: the end to start from
            var p: [Point] = [], end = first
            while seen.insert(end / 2).inserted {
                let q = edges[end / 2].p
                p += (end % 2 == 0 ? q : q.reversed()).dropFirst(p.isEmpty ? 0 : 1)
                guard let on = join[end ^ 1] else { break }
                end = on
            }
            if p.count > 1 { out.append(p) }
        }
        for k in edges.indices { for end in [2 * k, 2 * k + 1] where join[end] == nil && !seen.contains(k) { follow(end) } }
        for k in edges.indices where !seen.contains(k) { follow(2 * k) }
        return out.map(even)
    }

    /// A point per pixel of length.
    private static func even(_ p: [Point]) -> [Point] {
        var out = [p[0]], left = 1.0
        for (a, b) in zip(p, p.dropFirst()) {
            let d = hypot(b.x - a.x, b.y - a.y)
            var at = left
            while at < d { out.append((a.x + (b.x - a.x) * at / d, a.y + (b.y - a.y) * at / d)); at += 1 }
            left = at - d
        }
        let e = p[p.count - 1], l = out[out.count - 1]
        if hypot(e.x - l.x, e.y - l.y) > 0.01 { out.append(e) }
        return out
    }

    /// Smoothed along its length; the ends stay, so what was joined stays joined.
    private static func smoothed(_ p: [Point], by sigma: Double) -> [Point] {
        let reach = Int((2.5 * sigma).rounded(.up)), n = p.count
        guard n > 4 else { return p }
        let ring = hypot(p[0].x - p[n - 1].x, p[0].y - p[n - 1].y) < 0.01, weight = (0...reach).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        return p.indices.map { i in
            let m = ring ? min(reach, (n - 1) / 2) : min(reach, i, n - 1 - i)
            var x = p[i].x, y = p[i].y, sum = 1.0
            for k in 0..<m {
                let a = p[(i - k - 1 + 2 * (n - 1)) % (n - 1)], b = i + k + 1 < n ? p[i + k + 1] : p[(i + k + 1) % (n - 1)], w = weight[k + 1]
                x += w * (a.x + b.x); y += w * (a.y + b.y); sum += 2 * w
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
