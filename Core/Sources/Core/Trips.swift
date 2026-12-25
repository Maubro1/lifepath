import Foundation

public struct Trip: Sendable, Equatable {
    public var points: [FilteredPoint]
    public var start: Date
    public var end: Date
    public var distance: Double  // m
    public var movingTime: TimeInterval
}

public enum Trips {
    static let coarse = Quality.balanced.accuracyCeiling   // m: a worse fix says nothing about jumps, distance or the track
    /// Moving and rough points; a still point, a gap > maxGap or a jump > maxJump between precise points ends a trip (a rough
    /// point can be a kilometre off, so it never counts as a jump); trips with < 2 points are dropped.
    /// A still point first trims the run's slow settling tail (within 30 m of it and within 5 m of the fix before it), then ends the trip at its position.
    /// Pottering is no trip: a run between two rests at the same spot (at most 30 min after the first) that never leaves it,
    /// within max(50 m, the rest's radius + 30 m), is dropped. In the owner's history that was 129 of 224 "trips": wake-ups
    /// at home at night and wandering inside a shop.
    /// GPS running past a stop and sliding back is no movement (see `settled`). A train ride inside a run becomes a trip of its own (see `rides`).
    public static func split(_ points: [FilteredPoint], maxGap: TimeInterval = 600, maxJump: Double = 500) -> [Trip] {
        let (done, open, _) = cut(points, maxGap: maxGap, maxJump: maxJump)
        return done + open
    }

    /// The finished trips, those of the run still open at the end, and where that run starts in `points`.
    private static func cut(_ points: [FilteredPoint], maxGap: TimeInterval, maxJump: Double) -> (done: [Trip], open: [Trip], from: Int) {
        var trips: [Trip] = []
        var run: [FilteredPoint] = [], from = points.count
        var rest: FilteredPoint?   // the last still point
        func flush() {
            defer { run = [] }
            guard run.count >= 2 else { return }
            trips += rides(run).map(trip)
        }
        for (i, q) in points.enumerated() where !contradicted(points, i) {
            var p = q
            if p.kind == .moving, p.hAcc > coarse { p.kind = .rough }   // battery saving stored kilometre-wide fixes as moving (30 Nov: one train ride became four trips)
            guard p.kind != .still else {
                defer { rest = p }
                run = settled(run, after: rest)
                if let a = rest, let first = run.first, first.t.timeIntervalSince(a.t) <= 1800 {
                    let r = max(50, a.hAcc + 30)
                    if Geo.distance(a.lat, a.lon, p.lat, p.lon) <= r, run.allSatisfy({ Geo.distance(a.lat, a.lon, $0.lat, $0.lon) <= r }) {
                        run = []; continue
                    }
                }
                let lastFix = run.last  // gap/jump are judged from the real last fix, not the trimmed one
                while run.count > 1, let last = run.last,
                      Geo.distance(last.lat, last.lon, p.lat, p.lon) <= 30,
                      Geo.distance(last.lat, last.lon, run[run.count - 2].lat, run[run.count - 2].lon) <= 5 {
                    run.removeLast()
                }
                // Kind .moving so the end fix counts as movement; skipped across a gap/jump like any other fix.
                if let last = lastFix, p.t.timeIntervalSince(last.t) <= maxGap, Geo.distance(last.lat, last.lon, p.lat, p.lon) <= maxJump {
                    var end = p; end.kind = p.hAcc > coarse ? .rough : .moving
                    end.rawLat = p.lat; end.rawLon = p.lon   // a corrected rest keeps its wrong raw position, and lines are smoothed from raw ones
                    run.append(end)
                }
                flush(); continue
            }
            if let last = run.last,
               p.t.timeIntervalSince(last.t) > maxGap
                || (p.kind == .moving && last.kind == .moving && Geo.distance(last.lat, last.lon, p.lat, p.lon) > maxJump) {
                run = settled(run, after: rest)
                flush()
            }
            if run.isEmpty { from = i }
            run.append(p)
        }
        if run.isEmpty { from = points.count }
        let done = trips
        trips = []; run = settled(run, after: rest)
        flush()
        return (done, trips, from)
    }

    /// The run without GPS settling. Under a station roof GPS can run on after the train stopped, then slide back within a
    /// minute; and GPS that just woke starts beside where you are and slides there. What tells: up to a minute at reported speeds
    /// under 2 m/s, yet moving faster than any walk (3 m/s and 30 m of doubt), back to where you were less than a minute before, or to the
    /// rest before the run. Everything between is left out. Accuracy says nothing here: those fixes report 7 to 20 m.
    static func settled(_ run: [FilteredPoint], after rest: FilteredPoint?) -> [FilteredPoint] {
        func far(_ a: FilteredPoint, _ b: FilteredPoint) -> Double { Geo.distance(a.lat, a.lon, b.lat, b.lon) }
        let good = run.indices.filter { run[$0].kind == .moving && run[$0].hAcc <= 50 }
        var gone = Set<Int>(), n = 0   // n: position in `good`
        while n < good.count {
            let a = run[good[n]]
            var known = 0, last: Int?
            for m in good.indices[(n + 1)...] {
                let b = run[good[m]], dt = b.t.timeIntervalSince(a.t)
                if dt > 60 || b.speed >= 2 { break }
                if b.speed >= 0 { known += 1 }
                if known >= 3, far(a, b) > 3 * dt + 30 { last = m }
            }
            guard let last else { n += 1; continue }
            let b = run[good[last]], near = far(a, b) / 3
            let before = good[..<n].filter { a.t.timeIntervalSince(run[$0].t) <= 60 }.min { far(run[$0], b) < far(run[$1], b) }
            if let k = before, far(run[k], b) <= near { gone.formUnion((k + 1)..<good[last]) }
            else if let rest, rest.hAcc <= 50, a.t.timeIntervalSince(run[0].t) <= 60, far(rest, b) <= near { gone.formUnion(0..<good[last]) }
            else { n += 1; continue }
            n = last
        }
        return gone.isEmpty ? run : run.indices.filter { !gone.contains($0) }.map { run[$0] }
    }

    /// A rest that the fixes within 10 s on both sides contradict: you moved faster than 3 m/s, or were over 100 m away. A phone clock
    /// set by hand can fill in a rest every 5 min, right through later rides. `RestCheck` may have moved such a rest onto the fix before
    /// it: then what tells is that you went on, over 50 m within a minute on both sides and over 100 m in all.
    // shortcut: a rest at the very edge of a read chunk has no neighbour to judge it by and still cuts; upgrade if one ever shows
    static func contradicted(_ p: [FilteredPoint], _ i: Int) -> Bool {
        guard p[i].kind == .still, i > 0, i + 1 < p.count else { return false }
        let a = p[i - 1], b = p[i + 1], s = p[i]
        guard a.kind == .moving, b.kind == .moving, s.t.timeIntervalSince(a.t) <= 10, b.t.timeIntervalSince(s.t) <= 10 else { return false }
        func away(_ q: FilteredPoint) -> Bool { q.hAcc <= 50 && Geo.distance(q.lat, q.lon, s.lat, s.lon) > 100 + s.hAcc + q.hAcc }
        if (a.speed > 3 && b.speed > 3) || (away(a) && away(b)) { return true }
        /// The farthest precise fix from `q` within a minute, up to the next rest.
        func onward(_ q: FilteredPoint, _ side: some Sequence<FilteredPoint>) -> FilteredPoint? {
            side.prefix { $0.kind != .still && abs($0.t.timeIntervalSince(s.t)) <= 60 }.filter { $0.kind == .moving && $0.hAcc <= 50 }
                .max { Geo.distance($0.lat, $0.lon, q.lat, q.lon) < Geo.distance($1.lat, $1.lon, q.lat, q.lon) }
        }
        guard let u = onward(a, p[..<i].lazy.reversed()), let v = onward(b, p[(i + 1)...].lazy) else { return false }
        return Geo.distance(u.lat, u.lon, a.lat, a.lon) > 50 && Geo.distance(v.lat, v.lon, b.lat, b.lon) > 50 && Geo.distance(u.lat, u.lon, v.lat, v.lon) > 100
    }

    /// `split` over time-ordered chunks: trips that may run on past the chunk stay in `carry` for the next call; `split(carry)` finishes.
    public static func split(chunk: [FilteredPoint], carry: inout [FilteredPoint], maxGap: TimeInterval = 600, maxJump: Double = 500) -> [Trip] {
        let all = carry + chunk
        let (done, open, from) = cut(all, maxGap: maxGap, maxJump: maxJump)
        carry = []
        guard let last = all.last else { return done }
        guard last.kind != .still else { carry = [last]; return done + open }   // the next chunk starts after this rest
        // The open run starts fresh after a flush, so re-splitting it with the next chunk gives the same trips as one pass;
        // the rest before it travels along, so pottering is judged the same way.
        carry = (all[..<from].last { $0.kind == .still }.map { [$0] } ?? []) + all[from...]
        return done
    }

    static func trip(_ run: [FilteredPoint]) -> Trip {
        var distance = 0.0, time = 0.0
        for (a, b) in zip(run, run.dropFirst()) { time += b.t.timeIntervalSince(a.t) }
        let precise = run.filter { $0.kind != .rough }   // a rough point can be a kilometre off: distance runs precise to precise
        for (a, b) in zip(precise, precise.dropFirst()) { distance += Geo.distance(a.lat, a.lon, b.lat, b.lon) }
        return Trip(points: run, start: run[0].t, end: run[run.count - 1].t, distance: distance, movingTime: time)
    }

    /// A run cut around its train rides (owner, 30 Nov: "label the part between the station where the high top speeds started and
    /// the station where they ended; everything outside of that is a different trip"). A ride is a stretch moving faster than
    /// 40 km/h (over a minute's mean) for at least 2 min, with the slower hops (over 25 km/h) within 5 min around it, from the last moment at walking pace or slower before it (the platform)
    /// to the first one after it; rides with less than 5 min between them are one ride (stops along the line). The walk before,
    /// between or after becomes its own trip only when it goes somewhere (150 m from the ride's end) at foot or bike speed
    /// (top under 25 km/h), so a car leaving town never splits, nor does shuffling on the platform. Pieces share their boundary
    /// point. Points only, no map data: every reader of the diary cuts a run the same way.
    // shortcut: a walk to a car, then 2 min faster than 40 km/h, splits like a train ride; harmless (walk and drive become
    // separate trips), upgrade with mapped stations if a ride ever splits wrongly
    static func rides(_ p: [FilteredPoint]) -> [[FilteredPoint]] {
        let pace = paces(p)
        func mean(_ i: Int) -> Double {   // over a minute around the point
            var sum = 0.0, n = 0.0, j = i
            while j > 0, p[i].t.timeIntervalSince(p[j - 1].t) <= 30 { j -= 1 }
            while j < p.count, p[j].t.timeIntervalSince(p[i].t) <= 30 { if pace[j] >= 0 { sum += pace[j]; n += 1 }; j += 1 }
            return n > 0 ? sum / n : -1
        }
        let means = p.indices.map(mean)
        var groups: [[Int]] = []
        for i in p.indices where means[i] > 25 / 3.6 {
            if let g = groups.last?.last, p[i].t.timeIntervalSince(p[g].t) <= 300 { groups[groups.count - 1].append(i) } else { groups.append([i]) }
        }
        groups = groups.filter { g in
            let fast = g.filter { means[$0] > 40 / 3.6 }
            return fast.count > 1 && p[fast[fast.count - 1]].t.timeIntervalSince(p[fast[0]].t) >= 120
        }
        guard !groups.isEmpty else { return [p] }
        let slow = { (i: Int) in pace[i] >= 0 && pace[i] < 2 }
        var bounds: [(s: Int, e: Int)] = []
        for g in groups {
            let floor = bounds.last?.e ?? 0
            // A minute's mean runs on for some seconds while standing: the ride itself is from its first to its last moving point.
            let a = g.first { !slow($0) } ?? g[0], b = g.last { !slow($0) } ?? g[g.count - 1]
            let e = ((b + 1)..<p.count).first(where: slow) ?? p.count - 1
            if floor > a { bounds[bounds.count - 1].e = e; continue }   // no stop since the last fast stretch: the same ride
            var s = (floor..<a).last(where: slow) ?? floor
            // GPS that woke less than a minute before the ride: the gap before it belongs to the ride, as nobody saw a walk there.
            if s > floor, let g = ((floor + 1)...s).last(where: { p[$0 - 1].kind == .moving && p[$0].kind == .moving && MapMatcher.dropout(p[$0 - 1], p[$0]) && p[s].t.timeIntervalSince(p[$0].t) <= 60 }) { s = g - 1 }
            bounds.append((s, e))
        }
        // A piece outside the rides counts as a walk when it goes somewhere at foot or bike speed.
        func walk(_ a: Int, _ b: Int, from c: Int) -> Bool {
            guard b > a else { return false }
            let piece = Array(p[a...b])
            return TripLines.topSpeed(piece) < 25 / 3.6
                && piece.contains { $0.kind != .rough && Geo.distance($0.lat, $0.lon, p[c].lat, p[c].lon) >= 150 }
        }
        var cuts: [Int] = []
        if walk(0, bounds[0].s, from: bounds[0].s) { cuts.append(bounds[0].s) }
        for k in 0..<(bounds.count - 1) where walk(bounds[k].e, bounds[k + 1].s, from: bounds[k].e) {
            cuts += [bounds[k].e, bounds[k + 1].s]
        }
        if let last = bounds.last, walk(last.e, p.count - 1, from: last.e) { cuts.append(last.e) }
        var out: [[FilteredPoint]] = [], from = 0
        for c in cuts where c > from && c < p.count - 1 { out.append(Array(p[from...c])); from = c }
        out.append(Array(p[from...]))
        return out
    }

    /// Speed at each point (m/s, -1 unknown), as `TripLines.topSpeed` reads it: Doppler despiked by its neighbours, a rough run
    /// at its end-to-end speed, and precise points without Doppler at their speed over up to 30 s.
    static func paces(_ p: [FilteredPoint]) -> [Double] {
        var v = [Double](repeating: -1, count: p.count), i = 0
        while i < p.count {
            if p[i].kind != .rough, p[i].speed >= 0 {
                let s = p[max(i - 1, 0)...min(i + 1, p.count - 1)].filter { $0.kind != .rough && $0.speed >= 0 }.map(\.speed).sorted()
                v[i] = s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
                i += 1; continue
            }
            var j = i
            if p[i].kind == .rough {
                while j + 1 < p.count, p[j + 1].kind == .rough { j += 1 }
            } else {
                while j + 1 < p.count, p[j + 1].kind != .rough, p[j + 1].speed < 0, p[j].t.timeIntervalSince(p[i].t) < 30 { j += 1 }
            }
            let dt = p[j].t.timeIntervalSince(p[i].t)
            if j > i, dt > 0 { for k in i...j { v[k] = Geo.distance(p[i].lat, p[i].lon, p[j].lat, p[j].lon) / dt } }
            i = j + 1
        }
        return v
    }
}
