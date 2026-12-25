import Foundation

/// The map's lines as one street network: every stretch drawn once, thicker the more often you passed (owner, 25 Dec). Passes in
/// the same direction of a street, or the opposite one, that would touch on screen (closer than `radius`) share one line and one
/// count, so a narrow road is as thick as either half of a wide road passed as often; sides clearly apart stay two lines, each
/// with its own count. The smoothest line draws a shared stretch: the newest one brought its GPS wobble along (owner, 25 Dec).
/// Give the newest line first.
public enum Bundles {
    /// A drawn stretch of one input line.
    public struct Piece: Sendable {
        public var line: Int        // whose shape this is
        public var newest: Int      // the newest line over most of the stretch, for its colour
        public var coords: [(lat: Double, lon: Double)]
        public var source: [Int]    // per coord, the input vertex at or before it (its speed and mode)
        public var levels: [Int]    // per coord, the thickness from there to the next coord, 0...`steps`
        public var fixed: [Bool]    // per coord: the thickness changes here, so it stays at every zoom
    }

    public static let steps = 16   // each under a third of a screen point, so a change of thickness never shows as a bump
    /// Passes for full thickness, as in Heat; more never make a line thicker.
    public static let full = 40.0
    /// Times the width of a street passed once, at full thickness (owner's pick from drawings of 2, 2.5 and 3).
    public static let thickest = 2.5

    public static func level(_ passes: Int) -> Int { min(steps, Int((Double(steps) * pow(Double(max(1, passes) - 1) / (full - 1), 0.7)).rounded())) }
    public static func width(level: Int) -> Double { 1 + (thickest - 1) * Double(level) / Double(steps) }

    private struct Sample { var x, y, dx, dy: Double; var i: Int }   // on segment i
    private struct Node { var x, y, dx, dy: Double; var passes: Int; var line, at, run, newest: Int }   // `line`, `at`: the last pass counted; `run`: the drawn stretch it is on

    /// `half`: half the drawn width of a street passed once, in metres at this zoom: the last step tidies what the eye sees by it.
    /// `box`: only what lies inside is drawn, so a street view never walks whole train rides.
    public static func pieces(_ lines: [[(lat: Double, lon: Double)]], radius: Double, half: Double = 0,
                              box: (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double)? = nil) -> [Piece] {
        guard let first = lines.first(where: { !$0.isEmpty })?.first else { return [] }
        let lat0 = box.map { ($0.minLat + $0.maxLat) / 2 } ?? first.lat, ky = 111_320.0, kx = ky * cos(lat0 * .pi / 180)
        let step = radius / 2, leave = radius * 1.5, cell = leave * 2, again = 12   // samples (6 radii) before the same trip counts, or merges with itself, again
        var nodes: [Node] = [], grid: [Int64: [Int32]] = [:]
        func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 ^ Int64(y) & 0xFFFF_FFFF }
        /// Nodes within `leave` running the same way (30 degrees, either direction); a node of this very pass does not count.
        func near(_ s: Sample, _ body: (Int, Double) -> Void) {
            let cx = Int((s.x / cell - 0.5).rounded(.down)), cy = Int((s.y / cell - 0.5).rounded(.down))
            for x in cx...cx + 1 { for y in cy...cy + 1 {
                for n in grid[key(x, y)] ?? [] {
                    let m = nodes[Int(n)], dx = m.x - s.x, dy = m.y - s.y, d = dx * dx + dy * dy
                    if d <= leave * leave, abs(m.dx * s.dx + m.dy * s.dy) >= 0.866 { body(Int(n), d) }
                }
            } }
        }
        var runs: [(line: Int, samples: [Sample], nodes: [Int], from: Int?, to: Int?)] = []
        var links = Set<[Int64]>()
        /// Mean turn per sample: near zero along a mapped street, high for a line that wobbles with its GPS.
        func wobble(_ s: [[Sample]]) -> Double {
            var turn = 0.0, n = 0.0
            for run in s { for (a, b) in zip(run, run.dropFirst()) { turn += abs(a.dx * b.dy - a.dy * b.dx); n += 1 } }
            return n > 0 ? turn / n : 0
        }
        let walks = lines.enumerated().map { l, c -> (line: Int, runs: [[Sample]], wobble: Double) in
            let s = walk(c, step: step, kx: kx, ky: ky, box: box)
            return (l, s, wobble(s))
        }.sorted { ($0.wobble, $0.line) < ($1.wobble, $1.line) }
        for (l, walked, _) in walks {
            for s in walked {
                var run: [Sample] = [], ids: [Int] = [], from: Int?, last: Int?
                var held = 0, first: Int?   // the last samples of `run` that lie on a shared street, and the street's node at the first of them
                func add(_ s: Sample, at: Int) {
                    grid[key(Int((s.x / cell).rounded(.down)), Int((s.y / cell).rounded(.down))), default: []].append(Int32(nodes.count))
                    ids.append(nodes.count); nodes.append(Node(x: s.x, y: s.y, dx: s.dx, dy: s.dy, passes: 1, line: l, at: at, run: runs.count, newest: l))
                }
                func apart(_ a: Int?, _ b: Int?) -> Bool {   // too far to touch on screen: without a link the drawn trip has a hole
                    guard let a, let b else { return false }
                    return nodes[a].run != nodes[b].run && hypot(nodes[a].x - nodes[b].x, nodes[a].y - nodes[b].y) > radius
                }
                func beside(_ s: Sample, _ a: Int, _ b: Int) -> Bool {   // within two radii of the straight line between two nodes
                    let vx = nodes[b].x - nodes[a].x, vy = nodes[b].y - nodes[a].y, l = vx * vx + vy * vy
                    let u = l > 0 ? max(0, min(1, ((s.x - nodes[a].x) * vx + (s.y - nodes[a].y) * vy) / l)) : 0
                    return hypot(nodes[a].x + u * vx - s.x, nodes[a].y + u * vy - s.y) <= 2 * radius
                }
                func close(_ end: Int, to: Int?) {
                    // A swing of one or two samples between shared stretches is noise around the same street, unless it links two streets.
                    // A link is drawn once, as thick as the street it reaches, and is no street to merge with.
                    if run.count < 3, !run.isEmpty, let a = from, let b = to, apart(a, b) {
                        func spot(_ n: Int) -> Int64 { key(Int((nodes[n].x / leave).rounded(.down)), Int((nodes[n].y / leave).rounded(.down))) }
                        if links.insert([min(spot(a), spot(b)), max(spot(a), spot(b))]).inserted { runs.append((l, run, run.map { _ in b }, from, to)) }
                    } else if let a = from ?? to, let b = to ?? from, run.count <= 6, !apart(a, b), run.allSatisfy({ beside($0, a, b) }) {
                        // Off the street and straight back onto it, or a start or end right beside it: a bump on the line, no street of its own.
                    } else if run.count >= 3 || (from == nil && to == nil && !run.isEmpty) || (run.count == 2 && (from == nil || to == nil)) {
                        while ids.count < run.count { add(run[ids.count], at: end - run.count + ids.count) }
                        runs.append((l, run, ids, from, to))
                    }
                    run = []; ids = []
                }
                for (i, p) in s.enumerated() {
                    var best: Int?, bestD = Double.infinity
                    let on = last.map { nodes[$0].run }   // stay on the stretch followed so far, up to half a radius further out: no flipping, no small swings
                    near(p) { n, d0 in
                        guard nodes[n].run == on && run.isEmpty || d0 <= radius * radius else { return }
                        let d = nodes[n].run == on && d0 <= radius * radius ? d0 - leave * leave : d0
                        if nodes[n].line == l, i - nodes[n].at < again { if nodes[n].passes > 1, d < bestD, run.isEmpty { best = n; bestD = d }; return }
                        nodes[n].passes += 1; nodes[n].line = l; nodes[n].at = i; nodes[n].newest = min(nodes[n].newest, l)
                        if d < bestD { best = n; bestD = d }
                    }
                    // Two lines are one street only while they stay together: a line drawn on its own keeps its own way past a short touch
                    // (both sides of a canal met halfway; owner, 25 Dec).
                    if let best, !run.isEmpty, held + 1 < again, !(run.count - held <= 6 && from != nil) {
                        if held == 0 { first = best }
                        held += 1; run.append(p); last = best
                        continue
                    }
                    if held > 0 {
                        if let best { run.removeLast(held); close(i - held, to: first ?? best) }
                        held = 0
                    }
                    if let best {
                        if run.isEmpty, apart(last, best) { from = last; run = [p] }   // straight from one shared street onto another
                        if !run.isEmpty { close(i, to: best) }
                        last = best
                    } else {
                        if run.isEmpty { from = last }
                        run.append(p)
                        if run.count > again { add(run[ids.count], at: i - run.count + 1 + ids.count) }   // late, so a line never merges with its own last steps
                    }
                }
                if held > 0 { run.removeLast(held); close(s.count - held, to: first) } else { close(s.count, to: nil) }
            }
        }
        // Counts swing where streets cross: the middle one of 21 samples decides.
        let levels = runs.map { r -> [Int] in
            let raw = r.nodes.map { level(nodes[$0].passes) }
            return raw.indices.map { i -> Int in
                let w = raw[max(0, i - 10)...min(raw.count - 1, i + 10)].sorted()
                return w[w.count / 2]
            }
        }
        // The last step is for the eye only (owner, 25 Dec): a line that nowhere comes clear of a thicker one is a bump on its edge.
        var spots: [Int64: [(x: Double, y: Double, run: Int, level: Int)]] = [:]
        let wide = max(half * (thickest + 3), 1)
        if half > 0 {
            for (n, r) in runs.enumerated() { for (s, v) in zip(r.samples, levels[n]) {
                spots[key(Int((s.x / wide).rounded(.down)), Int((s.y / wide).rounded(.down))), default: []].append((s.x, s.y, n, v))
            } }
        }
        var hidden = Set<Int>()
        func covered(_ s: Sample, _ n: Int, _ own: Int) -> Bool {
            let nub = runs[n].samples.count <= again ? 2.0 : 0   // a short one may stick out by a line's width: a nub
            let cx = Int((s.x / wide).rounded(.down)), cy = Int((s.y / wide).rounded(.down))
            for x in cx - 1...cx + 1 { for y in cy - 1...cy + 1 {
                for o in spots[key(x, y)] ?? [] where o.level > own + 1 && o.run != n && !hidden.contains(o.run) {
                    if hypot(o.x - s.x, o.y - s.y) <= half * (width(level: o.level) + 1 + nub) { return true }   // it touches the thicker line
                }
            } }
            return false
        }
        if half > 0 {
            for n in runs.indices.reversed() where zip(runs[n].samples, levels[n]).allSatisfy({ covered($0, n, $1) }) { hidden.insert(n) }
        }
        /// A node to end on; on a line that disappeared, the nearest spot still drawn.
        func place(_ n: Int) -> (lat: Double, lon: Double) {
            var x = nodes[n].x, y = nodes[n].y
            if hidden.contains(nodes[n].run) {
                let cx = Int((x / wide).rounded(.down)), cy = Int((y / wide).rounded(.down)), at = (x: x, y: y)
                var best = Double.infinity
                for i in cx - 1...cx + 1 { for j in cy - 1...cy + 1 {
                    for o in spots[key(i, j)] ?? [] where !hidden.contains(o.run) {
                        let d = hypot(o.x - at.x, o.y - at.y)
                        if d < best { best = d; x = o.x; y = o.y }
                    }
                } }
            }
            return (y / ky, x / kx)
        }
        return runs.indices.filter { !hidden.contains($0) }.map { n in
            let r = runs[n], lv = levels[n], c = lines[r.line], a = r.samples[0]
            var out = Piece(line: r.line, newest: r.nodes.map { nodes[$0].newest }.sorted()[r.nodes.count / 2], coords: [], source: [], levels: [], fixed: [])
            func put(_ p: (lat: Double, lon: Double), _ i: Int, _ level: Int, _ fixed: Bool) {
                if let q = out.coords.last, q.lat == p.lat, q.lon == p.lon { out.levels[out.levels.count - 1] = level; return }
                out.coords.append(p); out.source.append(i); out.levels.append(level); out.fixed.append(fixed)
            }
            if let n = r.from { put(place(n), a.i, lv[0], false) }
            put((a.y / ky, a.x / kx), a.i, lv[0], false)
            // Smoothed by about two screen points: wobble goes, and zoomed in the line stays on its street.
            let sigma = half * 1.3 / step, reach = Int((2 * sigma).rounded())
            if reach > 0, r.samples.count > 2 {
                let even = r.samples.indices.map { k -> (lat: Double, lon: Double) in
                    let m = min(reach, k, r.samples.count - 1 - k)   // the ends stay in place
                    var x = 0.0, y = 0.0, sum = 0.0
                    for j in -m...m {
                        let w = exp(-Double(j * j) / (2 * sigma * sigma))
                        x += w * r.samples[k + j].x; y += w * r.samples[k + j].y; sum += w
                    }
                    return (y / sum / ky, x / sum / kx)
                }
                let keep = Set(Simplify.douglasPeucker(even, tolerance: half * 0.4))
                for k in even.indices.dropFirst() where keep.contains(k) || lv[k] != lv[k - 1] { put(even[k], r.samples[k].i, lv[k], lv[k] != lv[k - 1]) }
                if let n = r.to { put(place(n), r.samples[r.samples.count - 1].i, lv[lv.count - 1], false) }
                return out
            }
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
