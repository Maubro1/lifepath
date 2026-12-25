import Foundation

/// The map's lines as one street network: every stretch drawn once, thicker the more often you passed (owner, 25 Dec). Passes in
/// the same direction of a street, or the opposite one, that would touch on screen (closer than `radius`) share one line and one
/// count, so a narrow road is as thick as either half of a wide road passed as often; sides clearly apart stay two lines, each
/// with its own count. The first line given draws a shared stretch: give the newest first.
public enum Bundles {
    /// A drawn stretch of one input line.
    public struct Piece: Sendable {
        public var line: Int
        public var coords: [(lat: Double, lon: Double)]
        public var source: [Int]    // per coord, the input vertex at or before it (its speed and mode)
        public var levels: [Int]    // per coord, the thickness from there to the next coord, 0...`steps`
        public var fixed: [Bool]    // per coord: the thickness changes here, so it stays at every zoom
    }

    public static let steps = 8
    /// Passes for full thickness; more never make a line thicker.
    public static let full = 20.0
    /// Times the width of a street passed once, at full thickness (owner's pick from drawings of 2, 2.5 and 3).
    public static let thickest = 2.5

    public static func level(_ passes: Int) -> Int { min(steps, Int((Double(steps) * log(Double(max(1, passes))) / log(full)).rounded())) }
    public static func width(level: Int) -> Double { 1 + (thickest - 1) * Double(level) / Double(steps) }

    private struct Sample { var x, y, dx, dy: Double; var i: Int }   // on segment i
    private struct Node { var x, y, dx, dy: Double; var passes: Int; var line, at: Int }   // `line`, `at`: the last pass counted

    /// `box`: only what lies inside is drawn, so a street view never walks whole train rides.
    public static func pieces(_ lines: [[(lat: Double, lon: Double)]], radius: Double,
                              box: (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double)? = nil) -> [Piece] {
        guard let first = lines.first(where: { !$0.isEmpty })?.first else { return [] }
        let lat0 = box.map { ($0.minLat + $0.maxLat) / 2 } ?? first.lat, ky = 111_320.0, kx = ky * cos(lat0 * .pi / 180)
        let step = radius / 2, cell = radius * 2, apart = 12   // samples (6 radii) before the same trip counts, or merges with itself, again
        var nodes: [Node] = [], grid: [Int64: [Int32]] = [:]
        func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 ^ Int64(y) & 0xFFFF_FFFF }
        /// Nodes within `radius` running the same way (30 degrees, either direction); a node of this very pass does not count.
        func near(_ s: Sample, _ body: (Int, Double) -> Void) {
            let cx = Int((s.x / cell - 0.5).rounded(.down)), cy = Int((s.y / cell - 0.5).rounded(.down))
            for x in cx...cx + 1 { for y in cy...cy + 1 {
                for n in grid[key(x, y)] ?? [] {
                    let m = nodes[Int(n)], dx = m.x - s.x, dy = m.y - s.y, d = dx * dx + dy * dy
                    if d <= radius * radius, abs(m.dx * s.dx + m.dy * s.dy) >= 0.866 { body(Int(n), d) }
                }
            } }
        }
        var runs: [(line: Int, samples: [Sample], nodes: [Int], from: Int?, to: Int?)] = []
        for (l, c) in lines.enumerated() {
            for s in walk(c, step: step, kx: kx, ky: ky, box: box) {
                var run: [Sample] = [], ids: [Int] = [], from: Int?, last: Int?
                func add(_ s: Sample, at: Int) {
                    grid[key(Int((s.x / cell).rounded(.down)), Int((s.y / cell).rounded(.down))), default: []].append(Int32(nodes.count))
                    ids.append(nodes.count); nodes.append(Node(x: s.x, y: s.y, dx: s.dx, dy: s.dy, passes: 1, line: l, at: at))
                }
                func close(_ end: Int, to: Int?) {
                    // A swing of one or two samples between shared stretches is noise around the same street.
                    if run.count >= 3 || (from == nil && to == nil && !run.isEmpty) || (run.count == 2 && (from == nil || to == nil)) {
                        while ids.count < run.count { add(run[ids.count], at: end - run.count + ids.count) }
                        runs.append((l, run, ids, from, to))
                    }
                    run = []; ids = []
                }
                for (i, p) in s.enumerated() {
                    var best: Int?, bestD = Double.infinity
                    near(p) { n, d in
                        if nodes[n].line == l, i - nodes[n].at < apart { if nodes[n].passes > 1, d < bestD, run.isEmpty { best = n; bestD = d }; return }
                        nodes[n].passes += 1; nodes[n].line = l; nodes[n].at = i
                        if d < bestD { best = n; bestD = d }
                    }
                    if let best {
                        if !run.isEmpty { close(i, to: best) }
                        last = best
                    } else {
                        if run.isEmpty { from = last }
                        run.append(p)
                        if run.count > apart { add(run[ids.count], at: i - run.count + 1 + ids.count) }   // late, so a line never merges with its own last steps
                    }
                }
                close(s.count, to: nil)
            }
        }
        func place(_ n: Int) -> (lat: Double, lon: Double) { (nodes[n].y / ky, nodes[n].x / kx) }
        return runs.map { r in
            // Counts swing where streets cross: the middle one of 11 samples decides.
            let raw = r.nodes.map { level(nodes[$0].passes) }
            let lv = raw.indices.map { i -> Int in
                let w = raw[max(0, i - 5)...min(raw.count - 1, i + 5)].sorted()
                return w[w.count / 2]
            }
            let c = lines[r.line], a = r.samples[0]
            var out = Piece(line: r.line, coords: [], source: [], levels: [], fixed: [])
            func put(_ p: (lat: Double, lon: Double), _ i: Int, _ level: Int, _ fixed: Bool) {
                if let q = out.coords.last, q.lat == p.lat, q.lon == p.lon { out.levels[out.levels.count - 1] = level; return }
                out.coords.append(p); out.source.append(i); out.levels.append(level); out.fixed.append(fixed)
            }
            if let n = r.from { put(place(n), a.i, lv[0], false) }
            put((a.y / ky, a.x / kx), a.i, lv[0], false)
            for k in r.samples.indices.dropFirst() {
                let p = r.samples[k - 1], q = r.samples[k]
                if q.i > p.i { for v in (p.i + 1)...q.i { put(c[v], v, lv[k - 1], false) } }
                if lv[k] != lv[k - 1] || k == r.samples.count - 1 { put((q.y / ky, q.x / kx), q.i, lv[k], lv[k] != lv[k - 1]) }
            }
            if let n = r.to { put(place(n), r.samples[r.samples.count - 1].i, lv[lv.count - 1], false) }
            return out
        }.filter { $0.coords.count > 1 }
    }

    /// Even samples along a line, in stretches that lie inside the box; the last one is the line's own end.
    private static func walk(_ c: [(lat: Double, lon: Double)], step: Double, kx: Double, ky: Double,
                             box: (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double)?) -> [[Sample]] {
        var out: [[Sample]] = [], cur: [Sample] = []
        func flush() {
            if cur.count > 1 {
                for i in cur.indices {   // direction over the neighbours on both sides
                    let a = cur[max(0, i - 1)], b = cur[min(cur.count - 1, i + 1)], d = hypot(b.x - a.x, b.y - a.y)
                    if d > 0 { cur[i].dx = (b.x - a.x) / d; cur[i].dy = (b.y - a.y) / d }
                }
                out.append(cur)
            }
            cur = []
        }
        guard c.count > 1 else { return [] }
        for i in 0..<(c.count - 1) {
            let a = c[i], b = c[i + 1]
            if let box, max(a.lat, b.lat) < box.minLat || min(a.lat, b.lat) > box.maxLat || max(a.lon, b.lon) < box.minLon || min(a.lon, b.lon) > box.maxLon {
                flush(); continue
            }
            let x = a.lon * kx, y = a.lat * ky, dx = b.lon * kx - x, dy = b.lat * ky - y, n = max(1, Int((hypot(dx, dy) / step).rounded(.up)))
            for j in 0..<n {
                let f = Double(j) / Double(n), px = x + dx * f, py = y + dy * f
                if let q = cur.last, j == 0, hypot(px - q.x, py - q.y) < step * 0.5 { continue }   // short segments: no crowding
                if let box, py / ky < box.minLat || py / ky > box.maxLat || px / kx < box.minLon || px / kx > box.maxLon { flush(); continue }
                cur.append(Sample(x: px, y: py, dx: 0, dy: 0, i: i))
            }
        }
        if let e = c.last, !cur.isEmpty {
            let q = cur[cur.count - 1], px = e.lon * kx, py = e.lat * ky
            if box == nil || (e.lat >= box!.minLat && e.lat <= box!.maxLat && e.lon >= box!.minLon && e.lon <= box!.maxLon), q.x != px || q.y != py {
                cur.append(Sample(x: px, y: py, dx: 0, dy: 0, i: c.count - 1))
            }
        }
        flush()
        return out
    }
}
