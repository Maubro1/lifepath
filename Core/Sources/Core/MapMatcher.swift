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
    public static let version = 9   // 3: one candidate per way, bad fixes on rails skipped; 4: the line follows the route through every corner; 5: no street along a jump; 6: streets followed where GPS dropped out; 7: also to a vague fix clearly farther on, and past poor fixes on a bike or in a car; 8: also by slip roads; 9: driving fast, only onto roads that join; re-matches history once
    public static let confident = 0.6
    /// From 45 km/h a car is on a road the map knows, and from one road it only gets onto another where they join. So the right one is
    /// looked for this far (m) from a fix: in a slip road's bend GPS lay 47 m outside while it claimed 8 m (owner, 27 Dec). Slower (a car
    /// park, a track over a hill) and on foot or by bike the fixes are believed as before; a bus has its own rule (`bridged`).
    static let onRoad = (speed: 12.5, reach: 60.0)

    /// A used point: its candidates, their log emissions, and the best log score of a path ending in each (forward Viterbi).
    struct Step { var i: Int; var sigma: Double; var rough: Bool; var walking: Bool; var driving: Bool; var mode: TravelMode?; var cands: [Candidate]; var emis: [Double]; var fwd: [Double] }

    /// Points inside a stretch of `modes` with confidence ≥ `TravelModes.confident` match only that mode's networks.
    /// Driving fast (`onRoad`) GPS's own positions are used: the filtered ones overshoot in a bend, there up to 25 m farther.
    public static func match(_ points: [FilteredPoint], graph: RoadGraph, modes: [ModeStretch] = []) -> [MatchedStretch] {
        let modeAt = modesAt(points, modes)
        var points = points
        let driving = points.indices.map { points[$0].kind == .moving && modeAt[$0] == .car && points[$0].speed >= onRoad.speed }
        for i in points.indices where driving[i] { points[i].lat = points[i].rawLat; points[i].lon = points[i].rawLon }
        let fast = roughRunSpeed(points).map { $0 > 15 }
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
            let cands = Array(graph.candidates(lat: p.lat, lon: p.lon, radius: rough ? min(p.hAcc, 1500) : max(driving[i] ? onRoad.reach : 30, 2 * p.hAcc))
                .filter { kinds.contains(graph.ways[graph.index[$0.wayId]!].kind) && seenWays.insert($0.wayId).inserted }.prefix(8))
            if cands.isEmpty {
                // On rails a fix with no track near it is a bad fix (in trains a quarter of "precise" fixes lie 190 m+ off): skip it.
                // Elsewhere it may be a walk off the map (a park), which must not be drawn on a street, so the chain ends.
                if rough || mode.map({ [.train, .tram, .boat].contains($0) }) == true { continue }
                flush(); continue
            }
            // A bike takes the cycle way, else the road, else a path: a preference, no ban (people walk their bike, and paths miss tags).
            // With the road alone at -2, a path beside the road would win.
            // shortcut: bikes may ride against one-way roads and the penalties ignore oneway:bicycle and cycle lanes on the road, upgrade if matches show bikes on the wrong side
            let emis = cands.map { c -> Double in
                let kind = graph.ways[graph.index[c.wayId]!].kind, off = c.distance / sigma
                return -0.5 * off * off - (mode != .bike ? 0 : kind == .foot ? 3 : kind == .road ? 2 : 0)
            }
            var step = Step(i: i, sigma: sigma, rough: rough, walking: walking, driving: driving[i], mode: mode, cands: cands, emis: emis, fwd: emis)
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
        // Where GPS jumped to for a moment there is a street too, and it was never yours.
        let away = jumped(points)
        if !away.isEmpty {
            out.removeAll { m in
                let own = points.indices.filter { m.start <= points[$0].t && points[$0].t <= m.end && points[$0].kind != .still }
                return !own.isEmpty && own.allSatisfy(away.contains)
            }
        }
        return bridged(out, points, modeAt, graph)
    }

    /// The confident mode at each point.
    static func modesAt(_ points: [FilteredPoint], _ modes: [ModeStretch]) -> [TravelMode?] {
        var out = [TravelMode?](repeating: nil, count: points.count)
        for m in modes where m.confidence >= TravelModes.confident {
            for i in points.indices where m.start <= points[i].t && points[i].t <= m.end { out[i] = m.mode }
        }
        return out
    }

    /// Fixes GPS put somewhere else for up to 30 s: it got there and left again far faster than the phone's own speed, while the way past
    /// them fits that speed.
    static func jumped(_ p: [FilteredPoint]) -> Set<Int> {
        let u = p.indices.filter { p[$0].kind == .moving && p[$0].hAcc <= 50 }
        func leap(_ a: Int, _ b: Int) -> Bool {
            guard p[a].speed >= 0, p[b].speed >= 0 else { return false }
            let far = distance(p[a], p[b]) - p[a].hAcc - p[b].hAcc
            return far > 25 && far > 2.5 * max(p[a].speed, p[b].speed, 1.5) * p[b].t.timeIntervalSince(p[a].t)
        }
        var out = Set<Int>(), k = 0
        while k + 2 < u.count {
            var next = k + 1
            if leap(u[k], u[k + 1]) {
                for m in k + 2..<u.count where p[u[m]].t.timeIntervalSince(p[u[k]].t) <= 30 {
                    if leap(u[m - 1], u[m]), !leap(u[k], u[m]) { out.formUnion(u[(k + 1)..<m]); next = m; break }
                }
            }
            k = next
        }
        return out
    }

    /// On foot, where one fix lies farther from the next than anyone runs (4 m/s, beyond what both say they may be off): one of them is
    /// wrong. From the last to the first fix around it, at most 90 s apart, that a run (3 m/s) does explain:
    /// the map leaves out what lies between.
    static func leaps(_ p: [FilteredPoint], _ used: [Int], _ modeAt: [TravelMode?]) -> [(i: Int, j: Int)] {
        let foot: Set<TravelMode?> = [.walk, .run]
        func far(_ i: Int, _ j: Int) -> (m: Double, s: Double) { (distance(p[i], p[j]), p[j].t.timeIntervalSince(p[i].t)) }
        var out: [(i: Int, j: Int)] = []
        for n in used.indices.dropFirst() where foot.contains(modeAt[used[n - 1]]) && foot.contains(modeAt[used[n]]) && (out.last?.j ?? -1) < used[n] {
            let i = used[n - 1], j = used[n], d = far(i, j)
            guard d.m > 60, d.m - p[i].hAcc - p[j].hAcc > 4 * d.s else { continue }
            var best: (i: Int, j: Int)?, short = 90.0
            for a in (0..<n).reversed() {
                guard foot.contains(modeAt[used[a]]), far(used[a], j).s <= short else { break }
                for b in n..<used.count {
                    let e = far(used[a], used[b])
                    guard foot.contains(modeAt[used[b]]), e.s <= short else { break }
                    if e.m > 60, e.m <= 3 * e.s { best = (used[a], used[b]); short = e.s; break }
                }
            }
            // Off and back within a minute is a jump the map leaves out: no way to it.
            guard let (a, b) = best else { continue }
            let third = far(a, b).m / 3
            let back = used.contains { ($0 > b && far(b, $0).s <= 60 && far(a, $0).m < third) || ($0 < a && far($0, a).s <= 60 && far($0, b).m < third) }
            if !back { out.append((a, b)) }
        }
        return out
    }

    /// Where GPS dropped out (over 60 m and 20 s between two precise fixes, no street matched across), and on a bike or in a car also
    /// where it was poor (`poor`; you follow a street there, while a walk may cross a square), the shortest way along the streets
    /// instead of a line through buildings: unless it is a real detour, or a fix on the way lies farther from it than
    /// that fix says it may be off. Its pieces have no time of their own, like the links in `stretches`: they are drawn, and never
    /// count as streets walked.
    static func bridged(_ found: [MatchedStretch], _ points: [FilteredPoint], _ modeAt: [TravelMode?], _ graph: RoadGraph) -> [MatchedStretch] {
        let sure = found.filter { $0.confidence >= confident }
        // A fix that jumped away and back is an error the map leaves out: no streets to it.
        let steady = Set(Simplify.dropSpikes(points.map { (lat: $0.lat, lon: $0.lon) }))
        let used = points.indices.filter { points[$0].kind != .still }
        var onStreet = [Bool](repeating: false, count: points.count)
        for s in sure where s.start < s.end { for i in used where s.start <= points[i].t && points[i].t <= s.end { onStreet[i] = true } }
        // From each fix the streets can go on from, to the next one: the very next fix, or past the poor ones between.
        var pairs: [(i: Int, j: Int)] = [], from = used.first
        for (n, j) in used.enumerated().dropFirst() {
            let last = used[n - 1], ends = onStreet[j] || !poor(points[j]) || (n == used.count - 1 && points[j].hAcc <= 30)
            if !ends, points[j].kind == .rough || [.bike, .car, .bus].contains(modeAt[j]) { continue }
            if let i = from, i != last || dropout(points[i], points[j]) { pairs.append((i, j)) }
            from = j
        }
        // A car or bus is on a road, whatever its GPS says of itself: between two fixes on a road, past all those beside it.
        // On foot too, but only for a path of over 100 m that runs along the street and is as long.
        var roads: [(i: Int, j: Int)] = [], road: Int?
        for (n, j) in used.enumerated() {
            if ![.walk, .run, .car, .bus].contains(modeAt[j]) { road = nil } else if onStreet[j] {
                if let i = road, n > 0, i != used[n - 1] { roads.append((i, j)) }
                road = j
            }
        }
        // On foot past poor fixes (between buildings), only along a path right beside every one of them that leads onto a street already
        // sure: the longest such way first, up to 90 s. Anything looser would bend a walk across a square onto its edge.
        var paths: [(i: Int, j: Int)] = []
        for n in used.indices where onStreet[used[n]] && [.walk, .run].contains(modeAt[used[n]]) {
            for by in [-1, 1] {
                var k = n + by, run: [Int] = []
                while used.indices.contains(k), !onStreet[used[k]], poor(points[used[k]]), [.walk, .run].contains(modeAt[used[k]]),
                      abs(points[used[k]].t.timeIntervalSince(points[used[n]].t)) <= 90 { run.append(used[k]); k += by }
                for far in run.dropFirst().reversed() { paths.append((i: min(far, used[n]), j: max(far, used[n]))) }
            }
        }
        var links: [MatchedStretch] = [], done: [(i: Int, j: Int)] = []
        for (n, (i, j)) in (roads + paths + pairs).enumerated() where !done.contains(where: { $0.i <= i && j <= $0.j }) && points[i].kind == .moving && points[j].kind == .moving && steady.contains(i) && steady.contains(j) {
            let a = points[i], b = points[j], straight = distance(a, b), dt = b.t.timeIntervalSince(a.t), between = points[(i + 1)..<j].filter { $0.kind != .still }
            // Fixes this poor jump around on their own (indoors): no walk to draw, unless you clearly got away.
            guard max(a.hAcc, b.hAcc) <= max(30, straight / 4), !sure.contains(where: { ($0.start <= a.t && $0.end >= b.t) || ($0.start == $0.end && $0.start > a.t && $0.start <= b.t) }) else { continue }   // nor where the ways between them are linked already, each too short to hold a fix: drawn twice, the line jumps back
            let mode = modeAt[j] ?? modeAt[i], kinds: Set<WayKind>, walking: Bool
            switch mode {
            case .walk?, .run?, .bike?: kinds = [.foot, .cycle, .road]; walking = true
            case .car?, .bus?: kinds = [.road]; walking = false
            case nil: walking = straight / dt < 2.5; kinds = walking ? [.foot, .cycle, .road] : [.road]
            default: continue   // rides on rails and water follow their own track
            }
            let free = walking && n < roads.count   // on foot you may leave the street
            let close = n >= roads.count && n < roads.count + paths.count
            guard between.isEmpty || (close && straight > 20) || (straight > (free ? 100 : 40) && (free || [.bike, .car, .bus].contains(mode))) else { continue }
            let path = points[i...j].filter { $0.kind != .still }, went = zip(path, path.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
            func ends(_ p: FilteredPoint, _ at: Date, _ time: KeyPath<MatchedStretch, Date>) -> [Candidate] {
                let all = graph.candidates(lat: p.lat, lon: p.lon, radius: max(30, 2 * p.hAcc)).filter { kinds.contains(graph.ways[graph.index[$0.wayId]!].kind) }
                let on = sure.first { $0[keyPath: time] == at }?.wayId   // already on a street: go on from there
                let same = all.filter { $0.wayId == on }
                return Array((same.isEmpty ? all : same).prefix(4))
            }
            var best: [(way: Int64, fromM: Double, toM: Double)]?, length = (between.isEmpty ? 1.6 : 2) * straight
            for u in ends(a, a.t, \.end) {
                for v in ends(b, b.t, \.start) {
                    let off = u.distance + v.distance
                    guard off < length, let r = graph.route(from: u, to: v, limit: length - off, oneway: !walking) else { continue }
                    let l = off + r.reduce(0) { $0 + abs($1.toM - $1.fromM) }
                    guard l < length else { continue }
                    if !between.isEmpty {   // round a corner (1.41 times the straight line), never there and back; a car or bus also takes slip roads
                        guard l - off <= ([.car, .bus].contains(mode) ? 1.6 : 1.45) * Geo.distance(u.lat, u.lon, v.lat, v.lon) + 5 else { continue }
                        let line = r.flatMap { w in graph.ways[graph.index[w.way]!].slice(fromM: w.fromM, toM: w.toM) }
                        guard line.count > 1, !close || path.allSatisfy({ Transit.distance($0, to: line) <= 15 }), between.allSatisfy({ Transit.distance($0, to: line) <= max(1.2 * $0.hAcc, n >= roads.count ? 0 : free ? 35 : mode == .bus ? 120 : 50) }) else { continue }
                        // Beside the street and as long, that is GPS drifting (up to 31 m while it claims 14). A short cut is shorter or far
                        // from the corner, up and down the street is much longer: those stay as recorded.
                        guard !free || (l - off <= went + 5 && went <= 1.35 * (l - off)
                            && line.allSatisfy { Transit.distance($0, to: path.map { (lat: $0.lat, lon: $0.lon) }) <= 30 }) else { continue }
                    }
                    best = r; length = l
                }
            }
            guard var way = best else { continue }
            if n < roads.count + paths.count { done.append((i, j)) }
            // Two pieces that meet, at the first and the last fix left out, so the map draws nothing between them (`TripLines.snapped`).
            if !between.isEmpty, let l = way.popLast() { let mid = (l.fromM + l.toM) / 2; way += [(l.way, l.fromM, mid), (l.way, mid, l.toM)] }
            for (k, w) in way.enumerated() {
                let t = k == way.count - 1 ? b.t : between.first?.t ?? b.t
                links.append(MatchedStretch(seq: 0, wayId: w.way, fromM: w.fromM, toM: w.toM, confidence: confident, start: t, end: t))
            }
        }
        guard !links.isEmpty else { return found }
        links = links.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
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
            let onRoad = s.rough || s.mode == .car || s.mode == .bus   // no short cuts off the map: a car or bus is on a road
            picks.append((c, c.distance <= (s.driving ? max(2 * s.sigma, Self.onRoad.reach) : onRoad ? 2 * s.sigma : min(2 * s.sigma, 15)), 1 - exp(runner - best)))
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
        let along = picks.map { Self.along($0.c, graph) }
        kept = kept.flatMap { legs($0, chain, along, points) }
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
            out.append(MatchedStretch(seq: seq + out.count, wayId: r.way, fromM: links[n]?.last?.fromM ?? along[r.a],
                                      toM: links[n + 1]?.first?.toM ?? along[r.b - 1], confidence: conf[n], start: start, end: points[chain[r.b - 1].i].t))
        }
        return out
    }

    /// A stretch is drawn from its first to its last point, so walking up and down one street became one
    /// short line. Where the phone's speed says you walked much farther than you got along
    /// the street, the run is cut: legs of 40 m or more between two turns follow the street, the rest stays as recorded. By speed, not
    /// positions: those also go up and down while you stand still.
    static func legs(_ r: (way: Int64, a: Int, b: Int), _ chain: [Step], _ at: [Double], _ points: [FilteredPoint]) -> [(way: Int64, a: Int, b: Int)] {
        // Walking around a parked car hangs onto the drive: judged apart, and the drive stays whole when nothing changes.
        if let k = (r.a + 1..<r.b).first(where: { chain[$0].walking != chain[r.a].walking }) {
            let parts = [(r.way, r.a, k), (r.way, k, r.b)], cut = parts.map { legs($0, chain, at, points) }
            return zip(parts, cut).allSatisfy { $1.count == 1 && $1[0].a == $0.1 && $1[0].b == $0.2 } ? [r] : cut.flatMap { $0 }
        }
        // On a street that passes itself (a loop) the metres along it jump: no turns to tell.
        guard chain[r.a].walking, !zip(r.a..<r.b, (r.a..<r.b).dropFirst()).contains(where: { abs(at[$1] - at[$0]) > 2 * distance(points[chain[$0].i], points[chain[$1].i]) + 30 }) else { return [r] }
        var walked = [0.0]   // metres by speed since r.a, per step
        for k in r.a + 1..<r.b {
            var d = 0.0
            for i in chain[k - 1].i..<chain[k].i where points[i].speed >= 0.5 { d += points[i].speed * min(points[i + 1].t.timeIntervalSince(points[i].t), 10) }
            walked.append(walked[k - r.a - 1] + d)
        }
        func extra(_ a: Int, _ b: Int) -> Double { walked[b - r.a] - walked[a - r.a] - 1.5 * abs(at[b] - at[a]) }
        func cut(_ a: Int, _ b: Int) -> [(Int, Int)] {
            var i = a, j = a, most = 15.0   // where you walked farthest for nothing
            for x in a..<b { for y in x + 1...b where extra(x, y) > most { i = x; j = y; most = extra(x, y) } }
            // Positions that went more than twice as far as you walked are drift: hidden, as before.
            let path = (i..<j).reduce(0) { $0 + distance(points[chain[$1].i], points[chain[$1 + 1].i]) }
            guard j > i, path <= 2 * (walked[j - r.a] - walked[i - r.a]) else { return a < b ? [(a, b)] : [] }
            var turns = [i], far = i, up = 0.0   // up: +1 along the way, -1 against it
            for k in i + 1...j {
                let d = at[k] - at[far]
                if up == 0 { up = d < 0 ? -1 : 1 }
                if d * up >= 0 { far = k } else if abs(d) >= max(15, 2 * chain[k].sigma) { turns.append(far); far = k; up = -up }
            }
            turns.append(j)
            return cut(a, i) + zip(turns, turns.dropFirst()).filter { extra($0, $1) <= 15 } + cut(j, b)
        }
        let out = cut(r.a, r.b - 1)
        return out.count == 1 && out[0] == (r.a, r.b - 1) || r.b - r.a == 1 ? [r] : out.filter { abs(at[$1] - at[$0]) >= 40 }.map { (r.way, $0, $1 + 1) }
    }

    static func along(_ c: Candidate, _ g: RoadGraph) -> Double {
        let l = g.lens[g.index[c.wayId]!]
        return l[..<c.segment].reduce(0, +) + c.t * l[c.segment]
    }

    /// A fix too vague to draw: rough, over 30 m, or over 15 m without the speed GPS gives when it sees the sky.
    static func poor(_ p: FilteredPoint) -> Bool { p.kind == .rough || p.hAcc > (p.speed < 0 ? 15 : 30) }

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
