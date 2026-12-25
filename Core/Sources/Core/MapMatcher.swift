import Foundation

/// One run of consecutive points matched to one way: from `fromM` to `toM` metres along it, the points timed `start...end`.
public struct MatchedStretch: Sendable, Equatable, Codable {
    public var seq: Int
    public var wayId: Int64
    public var fromM, toM: Double
    public var confidence: Double   // 0...1; below MapMatcher.confident the map shows the recorded line
    public var start, end: Date   // times of its first and last point: stable however the trip's points are read
    public init(seq: Int, wayId: Int64, fromM: Double, toM: Double, confidence: Double, start: Date, end: Date) {
        self.seq = seq; self.wayId = wayId; self.fromM = fromM; self.toM = toM; self.confidence = confidence; self.start = start; self.end = end
    }
}

/// Hidden Markov Model map matching with Viterbi decoding (Newson & Krumm 2009), in log space.
public enum MapMatcher {
    public static let version = 6   // 3: one candidate per way, bad fixes on rails skipped; 4: the line follows the route through every corner; 5: no street along a jump; 6: streets followed where GPS dropped out; re-matches history once
    public static let confident = 0.6

    /// A used point: its candidates, their log emissions, and the best log score of a path ending in each (forward Viterbi).
    struct Step { var i: Int; var sigma: Double; var rough: Bool; var walking: Bool; var mode: TravelMode?; var cands: [Candidate]; var emis: [Double]; var fwd: [Double] }

    /// Points inside a stretch of `modes` with confidence ≥ `TravelModes.confident` match only that mode's networks.
    public static func match(_ points: [FilteredPoint], graph: RoadGraph, modes: [ModeStretch] = []) -> [MatchedStretch] {
        let fast = roughRunSpeed(points).map { $0 > 15 }
        var modeAt = [TravelMode?](repeating: nil, count: points.count)
        for m in modes where m.confidence >= TravelModes.confident {
            for i in points.indices where m.start <= points[i].t && points[i].t <= m.end { modeAt[i] = m.mode }
        }
        var out: [MatchedStretch] = [], chain: [Step] = [], trans: [[[Double]]] = []  // trans[k]: log transition chain[k-1] -> chain[k]
        func flush() { out += stretches(chain, trans, points, graph: graph, seq: out.count); chain = []; trans = [] }

        for (i, p) in points.enumerated() where p.kind != .still {
            let rough = p.kind == .rough, mode = modeAt[i]
            // Rough fixes match only in a confident tram, train or boat stretch; without one, only fast (3a).
            if rough && !(mode.map { [.tram, .train, .boat].contains($0) } ?? fast[i]) { continue }
            let sigma = rough ? min(p.hAcc, 300) : max(4, p.hAcc)
            if let prev = chain.last, distance(points[prev.i], p) < 2 * sigma { continue }
            let walking = mode.map { [.walk, .run, .bike].contains($0) } ?? (!rough && isWalking(points, i))   // walking ignores one-way
            // Faster than any walk or bike ride: a wrong first fix after GPS woke, never a way along a street.
            if let prev = chain.last, !rough, walking, prev.walking, distance(points[prev.i], p) > 15 * p.t.timeIntervalSince(points[prev.i].t) { flush() }
            let kinds: Set<WayKind> = switch mode {
            case .walk?, .run?, .bike?: [.foot, .cycle, .road]
            case .car?, .bus?: [.road]
            case .vehicle?: rough ? [.rail, .tram, .ferry] : [.road, .rail, .tram, .ferry]
            case .tram?: [.tram, .rail]
            case .train?: [.rail]
            case .boat?: [.ferry]
            case nil: rough ? [.rail, .tram, .ferry] : walking ? [.foot, .cycle, .road] : [.road, .rail, .tram, .ferry]
            }
            // The nearest point of each of the 8 nearest ways (64 routes a step): 8 nearest segments were often 8 bits of one or two
            // ways, crowding out the way actually taken (a train ride broke into 1-minute pieces, 2026-11-24).
            var seenWays = Set<Int64>()
            let cands = Array(graph.candidates(lat: p.lat, lon: p.lon, radius: rough ? min(p.hAcc, 1500) : max(30, 2 * p.hAcc))
                .filter { kinds.contains(graph.ways[graph.index[$0.wayId]!].kind) && seenWays.insert($0.wayId).inserted }.prefix(8))
            if cands.isEmpty {
                // On rails a fix with no track near it is a bad fix (in trains a quarter of "precise" fixes lie 190 m+ off): skip it.
                // Elsewhere it may be a walk off the map (a park), which must not be drawn on a street, so the chain ends.
                if rough || mode.map({ [.train, .tram, .boat].contains($0) }) == true { continue }
                flush(); continue
            }
            // shortcut: bikes may ride against one-way roads and the -2 road penalty ignores oneway:bicycle and cycle lanes on the road, upgrade if matches show bikes on the wrong side
            let emis = cands.map { -0.5 * ($0.distance / sigma) * ($0.distance / sigma)
                - (mode == .bike && graph.ways[graph.index[$0.wayId]!].kind == .road ? 2 : 0) }
            var step = Step(i: i, sigma: sigma, rough: rough, walking: walking, mode: mode, cands: cands, emis: emis, fwd: emis)
            if let prev = chain.last {
                let straight = distance(points[prev.i], p), beta = rough || prev.rough ? 50.0 : 3.0
                let t = prev.cands.map { a in
                    graph.routeDistances(from: a, to: cands, limit: 2 * straight + 200, oneway: !(walking && prev.walking))
                        .map { $0.map { -abs($0 - straight) / beta } ?? -.infinity }
                }
                step.fwd = cands.indices.map { j in prev.fwd.indices.map { prev.fwd[$0] + t[$0][j] }.max()! + emis[j] }
                if step.fwd.allSatisfy({ $0 == -.infinity }) { flush(); step.fwd = emis } else { trans.append(t) }
            }
            if chain.isEmpty { trans = [[]] }
            chain.append(step)
        }
        flush()
        return bridged(out, points, modeAt, graph)
    }

    /// Where GPS dropped out (over 60 m and 20 s between two precise fixes, no street matched across), the shortest way along the
    /// streets instead of a straight line through buildings (owner, 25 Dec), unless it is a real detour. Its pieces have no time of
    /// their own, like the links in `stretches`: they are drawn, and never count as streets walked.
    static func bridged(_ found: [MatchedStretch], _ points: [FilteredPoint], _ modeAt: [TravelMode?], _ graph: RoadGraph) -> [MatchedStretch] {
        let sure = found.filter { $0.confidence >= confident }
        // A fix that jumped away and back is an error the map leaves out: no streets to it.
        let steady = Set(Simplify.dropSpikes(points.map { (lat: $0.lat, lon: $0.lon) }))
        var links: [MatchedStretch] = []
        for (i, j) in zip(points.indices, points.indices.dropFirst()) where points[i].kind == .moving && points[j].kind == .moving && steady.contains(i) && steady.contains(j) {
            let a = points[i], b = points[j], straight = distance(a, b), dt = b.t.timeIntervalSince(a.t)
            // Fixes this poor jump around on their own (indoors): no walk to draw.
            guard dropout(a, b), max(a.hAcc, b.hAcc) <= 30, !sure.contains(where: { ($0.start <= a.t && $0.end >= b.t) || ($0.start == $0.end && $0.start == b.t) }) else { continue }
            let kinds: Set<WayKind>, walking: Bool
            switch modeAt[j] ?? modeAt[i] {
            case .walk?, .run?, .bike?: kinds = [.foot, .cycle, .road]; walking = true
            case .car?, .bus?: kinds = [.road]; walking = false
            case nil: walking = straight / dt < 2.5; kinds = walking ? [.foot, .cycle, .road] : [.road]
            default: continue   // rides on rails and water follow their own track
            }
            func ends(_ p: FilteredPoint, _ at: Date, _ time: KeyPath<MatchedStretch, Date>) -> [Candidate] {
                let all = graph.candidates(lat: p.lat, lon: p.lon, radius: max(30, 2 * p.hAcc)).filter { kinds.contains(graph.ways[graph.index[$0.wayId]!].kind) }
                let on = sure.first { $0[keyPath: time] == at }?.wayId   // already on a street: go on from there
                let same = all.filter { $0.wayId == on }
                return Array((same.isEmpty ? all : same).prefix(4))
            }
            var best: [(way: Int64, fromM: Double, toM: Double)]?, length = 1.6 * straight
            for u in ends(a, a.t, \.end) {
                for v in ends(b, b.t, \.start) {
                    let off = u.distance + v.distance
                    guard off < length, let r = graph.route(from: u, to: v, limit: length - off, oneway: !walking) else { continue }
                    let l = off + r.reduce(0) { $0 + abs($1.toM - $1.fromM) }
                    if l < length { best = r; length = l }
                }
            }
            for w in best ?? [] { links.append(MatchedStretch(seq: 0, wayId: w.way, fromM: w.fromM, toM: w.toM, confidence: confident, start: b.t, end: b.t)) }
        }
        guard !links.isEmpty else { return found }
        // In time order, a link before the stretch that starts at the same fix.
        var out: [MatchedStretch] = [], rest = links[...]
        for s in found {
            while let l = rest.first, l.start <= s.start { out.append(l); rest.removeFirst() }
            out.append(s)
        }
        out += rest
        for k in out.indices { out[k].seq = k }
        return out
    }

    /// Picks each step's candidate by max-marginal (forward + backward Viterbi) and groups runs on one way into stretches.
    static func stretches(_ chain: [Step], _ trans: [[[Double]]], _ points: [FilteredPoint], graph: RoadGraph, seq: Int) -> [MatchedStretch] {
        guard chain.count > 1 else { return [] }
        var bwd = chain.map { [Double](repeating: 0, count: $0.cands.count) }
        for k in stride(from: chain.count - 2, through: 0, by: -1) {
            bwd[k] = bwd[k].indices.map { i in chain[k + 1].cands.indices.map { j in trans[k + 1][i][j] + chain[k + 1].emis[j] + bwd[k + 1][j] }.max()! }
        }
        // Chosen candidate, whether it lies within 2σ (precise fixes: at most 15 m, as iOS often says 14 m for fixes 5 m off, and a
        // short cut the map lacks was bent onto a street 25 m away), and the margin over the best candidate on another way more
        // than 10 m beside it (a cycle path along the road is as good a line, so it does not make the choice unsure).
        var picks: [(c: Candidate, near: Bool, margin: Double)] = []
        for (k, s) in chain.enumerated() {
            let m = s.cands.indices.map { s.fwd[$0] + bwd[k][$0] }, best = m.max()!
            // Ties (a junction node shared by two ways) keep the previous way, so a street is not split at every crossing.
            let j = m.indices.first { m[$0] >= best - 1e-6 && s.cands[$0].wayId == picks.last?.c.wayId } ?? m.firstIndex(of: best)!
            let c = s.cands[j], runner = m.indices.filter { s.cands[$0].wayId != c.wayId && Geo.distance(s.cands[$0].lat, s.cands[$0].lon, c.lat, c.lon) > 10 }.map { m[$0] }.max() ?? -.infinity
            picks.append((c, c.distance <= (s.rough ? 2 * s.sigma : min(2 * s.sigma, 15)), 1 - exp(runner - best)))
        }
        var runs: [(way: Int64, a: Int, b: Int)] = []  // picks a..<b on one way
        for (k, p) in picks.enumerated() {
            if runs.last?.way == p.c.wayId { runs[runs.count - 1].b = k + 1 } else { runs.append((p.c.wayId, k, k + 1)) }
        }
        // A one-point run is a nick into a crossing way at a junction when the same way goes on after it: dropped, and that way rejoined.
        // Between two different ways it is a short piece of the route (half the ways are under 31 m): kept while the route joins it on both sides.
        var kept: [(way: Int64, a: Int, b: Int)] = []
        for (n, r) in runs.enumerated() where r.b - r.a > 1 || (n > 0 && n + 1 < runs.count && runs[n - 1].way != runs[n + 1].way) {
            if kept.last?.way == r.way { kept[kept.count - 1].b = r.b } else { kept.append(r) }
        }
        func confidence(_ r: (way: Int64, a: Int, b: Int)) -> Double {
            let run = picks[r.a..<r.b], len = Double(run.count)
            let conf = Double(run.filter(\.near).count) / len * run.map(\.margin).reduce(0, +) / len
            // Without a confident mode rough fixes see only rail/tram/ferry, so no road competes: below train-only speeds
            // (25 m/s) a car beside a railway is as likely, and the stretch stays unsure.
            let steps = chain[r.a..<r.b]
            if steps.count > 1, steps.allSatisfy({ $0.rough && $0.mode == nil }) {
                let v = zip(steps, steps.dropFirst()).map { a, b -> Double in
                    let dt = points[b.i].t.timeIntervalSince(points[a.i].t)
                    return dt > 0 ? distance(points[a.i], points[b.i]) / dt : 0
                }.sorted()
                if v[v.count / 2] < 25 { return min(conf, confident / 2) }
            }
            return max(0, min(1, conf))
        }
        let conf = kept.map(confidence)
        // Where the route turns from one sure run into the next, both run to their corner, and ways too short to hold a fix come
        // between them: the line then follows the route instead of the fixes beside it. Never over a detour (a right-angled corner
        // is at most 1.41 times the straight line), as where you cross a square with no mapped path: there the fixes are drawn.
        var links = kept.indices.map { n -> [(way: Int64, fromM: Double, toM: Double)]? in
            guard n > 0, kept[n - 1].b == kept[n].a, min(conf[n - 1], conf[n]) >= confident else { return nil }
            let a = kept[n].a - 1, b = kept[n].a, u = picks[a].c, v = picks[b].c
            guard !dropout(points[chain[a].i], points[chain[b].i]) else { return nil }   // `bridged` draws it, without counting it as walked
            let r = graph.route(from: u, to: v, limit: 1.5 * Geo.distance(u.lat, u.lon, v.lat, v.lon) + 5, oneway: !(chain[a].walking && chain[b].walking))
            return r.flatMap { $0.count > 1 && $0[0].way == u.wayId && $0[$0.count - 1].way == v.wayId ? $0 : nil }
        } + [nil]
        var gone = Set<Int>(), before = -1
        while gone.count > before {   // a one-point run stays only while linked on both sides
            before = gone.count
            for n in kept.indices where kept[n].b - kept[n].a == 1 && (links[n] == nil || links[n + 1] == nil) { gone.insert(n); links[n] = nil; links[n + 1] = nil }
        }
        var out: [MatchedStretch] = []
        for (n, r) in kept.enumerated() where !gone.contains(n) {
            let start = points[chain[r.a].i].t
            for w in links[n]?.dropFirst().dropLast() ?? [] {   // timed at the next run's first fix, as no fix is theirs
                out.append(MatchedStretch(seq: seq + out.count, wayId: w.way, fromM: w.fromM, toM: w.toM, confidence: min(conf[n - 1], conf[n]), start: start, end: start))
            }
            out.append(MatchedStretch(seq: seq + out.count, wayId: r.way, fromM: links[n]?.last?.fromM ?? along(picks[r.a].c, graph),
                                      toM: links[n + 1]?.first?.toM ?? along(picks[r.b - 1].c, graph), confidence: conf[n], start: start, end: points[chain[r.b - 1].i].t))
        }
        return out
    }

    static func along(_ c: Candidate, _ g: RoadGraph) -> Double {
        let l = g.lens[g.index[c.wayId]!]
        return l[..<c.segment].reduce(0, +) + c.t * l[c.segment]
    }

    /// GPS was out between these two fixes, and you moved on meanwhile.
    static func dropout(_ a: FilteredPoint, _ b: FilteredPoint) -> Bool { b.t.timeIntervalSince(a.t) > 20 && distance(a, b) > 60 }

    static func distance(_ a: FilteredPoint, _ b: FilteredPoint) -> Double { Geo.distance(a.lat, a.lon, b.lat, b.lon) }

    /// Walking pace: median Doppler speed over ±30 s below 2.5 m/s (straight-line speed over the window when no Doppler).
    static func isWalking(_ p: [FilteredPoint], _ i: Int) -> Bool {
        var lo = i, hi = i
        while lo > 0, p[i].t.timeIntervalSince(p[lo - 1].t) <= 30 { lo -= 1 }
        while hi < p.count - 1, p[hi + 1].t.timeIntervalSince(p[i].t) <= 30 { hi += 1 }
        let s = p[lo...hi].filter { $0.kind == .moving && $0.speed >= 0 }.map(\.speed).sorted()
        if !s.isEmpty { return s[s.count / 2] < 2.5 }
        let dt = p[hi].t.timeIntervalSince(p[lo].t)
        return dt <= 0 || distance(p[lo], p[hi]) / dt < 2.5
    }

    /// Per point: the straight-line speed, first to last, of its run of rough fixes (0 for precise points).
    static func roughRunSpeed(_ p: [FilteredPoint]) -> [Double] {
        var out = [Double](repeating: 0, count: p.count), a = 0
        while a < p.count {
            guard p[a].kind == .rough else { a += 1; continue }
            var b = a
            while b + 1 < p.count, p[b + 1].kind == .rough { b += 1 }
            let dt = p[b].t.timeIntervalSince(p[a].t)
            if dt > 0 { for k in a...b { out[k] = distance(p[a], p[b]) / dt } }
            a = b + 1
        }
        return out
    }
}
