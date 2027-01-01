import Foundation

/// One trip simplified for drawing when zoomed out; coords are (lat, lon, speed).
public struct TripLine: Sendable, Equatable {
    public var start: Date
    public var end: Date
    public var minLat, maxLat, minLon, maxLon, distance: Double
    public var coords: [(lat: Double, lon: Double, speed: Double)]
    public var topSpeed: Double   // m/s, `TripLines.topSpeed`; -1 unknown (a line cached before it existed)

    public init(start: Date, end: Date, minLat: Double, maxLat: Double, minLon: Double, maxLon: Double,
                distance: Double, coords: [(lat: Double, lon: Double, speed: Double)], topSpeed: Double = -1) {
        self.start = start; self.end = end
        self.minLat = minLat; self.maxLat = maxLat; self.minLon = minLon; self.maxLon = maxLon
        self.distance = distance; self.coords = coords; self.topSpeed = topSpeed
    }

    /// The parts that went along streets, without its `rides` on tracks or water: where each began and ended, in order, nil at the trip's own
    /// start or end. Those and motorways have no street name, so a ride there gave its passes to the street beside it (owner, 27 Dec: street
    /// names along the train rides). A line keeps no times, so each ride is cut where the line passes nearest to its two ends.
    public func onStreets(rides: [(from: (lat: Double, lon: Double)?, to: (lat: Double, lon: Double)?)]) -> [[(lat: Double, lon: Double)]] {
        guard coords.count >= 2 else { return [] }
        // The best place for every end at once, each at or after the one before: the way back passes the same spots.
        var best = [Double](repeating: 0, count: coords.count), back: [[Int]] = []
        for (n, end) in rides.flatMap({ [$0.from, $0.to] }).enumerated() {
            var least = Double.infinity, at = 0, from: [Int] = []
            for i in coords.indices {
                if best[i] < least || (n % 2 == 1 && best[i] == least) { least = best[i]; at = i }   // equally near: a ride begins late, ends early
                from.append(at)
                best[i] = least + (end.map { Geo.distance($0.lat, $0.lon, coords[i].lat, coords[i].lon) } ?? (i == (n % 2 == 0 ? 0 : coords.count - 1) ? 0 : 1e9))
            }
            back.append(from)
        }
        var i = best.indices.min { best[$0] < best[$1] }!, cuts: [Int] = []
        for from in back.reversed() { cuts.append(i); i = from[i] }
        cuts.reverse()
        var off = coords.indices.dropLast().map { min(coords[$0].speed, coords[$0 + 1].speed) > 25 }   // 90 km/h
        for k in stride(from: 0, to: cuts.count, by: 2) { for i in cuts[k]..<cuts[k + 1] { off[i] = true } }
        var out: [[(lat: Double, lon: Double)]] = []
        for i in off.indices where !off[i] {
            if i == 0 || off[i - 1] { out.append([(coords[i].lat, coords[i].lon)]) }
            out[out.count - 1].append((coords[i + 1].lat, coords[i + 1].lon))
        }
        return out
    }

    public static func == (a: TripLine, b: TripLine) -> Bool {
        a.start == b.start && a.end == b.end && a.minLat == b.minLat && a.maxLat == b.maxLat
            && a.minLon == b.minLon && a.maxLon == b.maxLon && a.distance == b.distance && a.topSpeed == b.topSpeed
            && a.coords.count == b.coords.count
            && zip(a.coords, b.coords).allSatisfy { $0.lat == $1.lat && $0.lon == $1.lon && $0.speed == $1.speed }
    }
}

public enum TripLines {
    public static let tolerance: Double = 3  // m: detail kept in the cache; the map thins by Visvalingam area per zoom
    public static let version = 13   // 13: guesses from the masts during a long stay; 12: speeds from the way covered where the phone gave none; a new version rebuilds the cache once; 3: top speed per trip; 4: pottering is no trip; 5: rough fixes smoothed; 6: roundabouts the short way; 7: no out-and-back jumps; 8: train rides are trips of their own; 9: rides cut short by an app opening restored; 10: a rest filled in during a ride no longer cuts it; 11: nor one moved onto the ride, and a gap before a ride is part of it, and GPS sliding back to a stop is left out

    /// Where an incremental rebuild restarts: the newest line's start, or, when a train ride cut its run into trips that share their
    /// boundary points, the start of that whole run. Restarting halfway replaced a full ride with its last minutes (v0.9.24).
    /// A line that ended up to 10 s before counts along: the rest between them can still turn out to be none (`Trips.contradicted`).
    public static func restart(_ lines: [(start: Date, end: Date)]) -> Date? {
        guard var from = lines.max(by: { $0.end < $1.end })?.start else { return nil }
        while let before = lines.first(where: { $0.end <= from && from.timeIntervalSince($0.end) <= 10 && $0.start < from }) { from = before.start }
        return from
    }

    /// Trips cut from one run (they share boundary points), grouped: a run is saved in one step, because an app closed between its
    /// pieces would leave a journey whose newest piece hides that the others are missing.
    public static func journeys(_ trips: [Trip]) -> [[Trip]] {
        trips.reduce(into: []) { out, t in
            if let last = out.last?.last, last.end == t.start { out[out.count - 1].append(t) } else { out.append([t]) }
        }
    }

    /// Lines in time order, each running on to where the next piece of its journey starts: pieces are smoothed and snapped apart,
    /// so a walk would stop short of the train line it leads to. Within 2 s there was no rest between them either.
    public static func joined(_ lines: [TripLine]) -> [TripLine] {
        var out = lines
        for i in out.indices.dropLast() where (0...2).contains(out[i + 1].start.timeIntervalSince(out[i].end)) {
            if let a = out[i].coords.last, let b = out[i + 1].coords.first, (a.lat, a.lon) != (b.lat, b.lon) { out[i].coords.append((b.lat, b.lon, a.speed)) }
        }
        return out
    }

    /// The trip's top speed (m/s): the highest mean speed it held for 15 s, so a one-second GPS spike cannot decide it while a
    /// bus or car reaching 50 km/h between lights still counts (Huss et al. 2014: a high speed percentile splits walk/bike from
    /// motorised best); -1 when no speed is known. Each point counts for the time to the next one (at most 30 s), so
    /// distance-spaced walking points and per-second vehicle points weigh alike. Doppler speeds are despiked by the median of
    /// each point and its precise neighbours; a run of rough points (trains) counts at its end-to-end speed, and so does each
    /// 30 s of a run of precise points without Doppler (iOS gives none indoors and LifePath keeps none above 20 m accuracy).
    public static func topSpeed(_ p: [FilteredPoint]) -> Double {
        func weight(_ k: Int) -> Double { k + 1 < p.count ? min(max(p[k + 1].t.timeIntervalSince(p[k].t), 0), 30) : 0 }
        var v: [(speed: Double, w: Double)] = []
        var i = 0
        while i < p.count {
            if p[i].kind == .rough {
                var j = i
                while j + 1 < p.count, p[j + 1].kind == .rough { j += 1 }
                let dt = p[j].t.timeIntervalSince(p[i].t)
                if dt > 0 { v.append((Geo.distance(p[i].lat, p[i].lon, p[j].lat, p[j].lon) / dt, dt)) }
                i = j + 1
                continue
            }
            if p[i].speed < 0 {
                var j = i
                while j + 1 < p.count, p[j + 1].kind != .rough, p[j + 1].speed < 0, p[j].t.timeIntervalSince(p[i].t) < 30 { j += 1 }
                let dt = p[j].t.timeIntervalSince(p[i].t)
                if j > i, dt > 0 { v.append((Geo.distance(p[i].lat, p[i].lon, p[j].lat, p[j].lon) / dt, dt)) }
                i = max(j, i + 1)
                continue
            }
            if p[i].speed >= 0 {
                let s = p[max(i - 1, 0)...min(i + 1, p.count - 1)].filter { $0.kind != .rough && $0.speed >= 0 }.map(\.speed).sorted()
                v.append((s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2, weight(i)))
            }
            i += 1
        }
        let total = v.reduce(0) { $0 + $1.w }
        guard total > 0 else { return -1 }
        let span = min(15, total)   // a trip shorter than 15 s: its mean
        var best = 0.0
        for a in v.indices where v[a].w > 0 {   // windows start at a point and run on in time order
            var left = span, sum = 0.0
            for x in v[a...] where left > 0 { let w = min(x.w, left); sum += x.speed * w; left -= w }
            if left <= 1e-9 { best = max(best, sum / span) }
        }
        return best
    }

    /// Per point: whether the phone's speed explains how far it lies from the one before, as a GPS jump's never does.
    /// At walking pace only: on wheels the speed would explain nearly any jump.
    static func walked(_ p: [FilteredPoint], _ at: [(lat: Double, lon: Double)]) -> [Bool] {
        p.indices.map { i in
            guard i > 0, p[i].kind == .moving else { return false }
            let v = max(p[i].speed, p[i - 1].speed), dt = p[i].t.timeIntervalSince(p[i - 1].t)
            return (0.5...2.5).contains(v) && Geo.distance(at[i - 1].lat, at[i - 1].lon, at[i].lat, at[i].lon) <= 1.5 * v * dt + 5
        }
    }

    /// Every point's speed. Where the phone gave none (tunnels, rough fixes): how far the line `at` got in the 30 s on both sides, 2 min for a
    /// rough fix. The trip's median used to fill in: standing on a platform then made the whole train ride 0 km/h.
    public static func speeds(_ p: [FilteredPoint], _ at: [(lat: Double, lon: Double)]) -> [Double] {
        p.indices.map { i in
            if p[i].speed >= 0 { return p[i].speed }
            let half: TimeInterval = p[i].kind == .rough ? 120 : 30
            var a = i, b = i
            while a > 0, a == i || p[i].t.timeIntervalSince(p[a - 1].t) <= half { a -= 1 }
            while b < p.count - 1, b == i || p[b + 1].t.timeIntervalSince(p[i].t) <= half { b += 1 }
            let dt = p[b].t.timeIntervalSince(p[a].t)
            return dt > 0 ? Geo.distance(at[a].lat, at[a].lon, at[b].lat, at[b].lon) / dt : 0
        }
    }

    /// The points as recorded, thinned.
    public static func make(_ trip: Trip) -> TripLine {
        let p = trip.points
        let pts = p.map { (lat: $0.lat, lon: $0.lon) }, speed = speeds(p, pts), clean = Simplify.dropSpikes(pts, walked: walked(p, pts))   // out-and-back jumps first
        let kept = Simplify.douglasPeucker(clean.map { pts[$0] }, tolerance: tolerance).map { clean[$0] }
        let lats = p.map(\.lat), lons = p.map(\.lon)
        return TripLine(start: trip.start, end: trip.end,
                        minLat: lats.min()!, maxLat: lats.max()!, minLon: lons.min()!, maxLon: lons.max()!,
                        distance: trip.distance,
                        coords: kept.map { (p[$0].lat, p[$0].lon, speed[$0]) }, topSpeed: topSpeed(p))
    }

    /// Whether two precise fixes are one stay: within 50 m, or no farther than 0.1 m/s over the time between, as GPS indoors wanders and you walk
    /// to the other side of a building, while the masts in between can't tell the two apart either.
    private static func oneStay(_ a: FilteredPoint, _ b: FilteredPoint, _ rough: ArraySlice<FilteredPoint>) -> Bool {
        Geo.distance(a.lat, a.lon, b.lat, b.lon) <= max(50, min(0.1 * b.t.timeIntervalSince(a.t), rough.map(\.hAcc).min() ?? 0))
    }

    /// iOS's accuracy holds for about two fixes in three. Back at the spot afterwards, one in three may lie up to twice as far; at a trip's end,
    /// where nothing proves you came back, none may.
    private static func fits(_ rough: ArraySlice<FilteredPoint>, _ spot: FilteredPoint, both: Bool) -> Bool {
        let off = rough.map { Geo.distance($0.lat, $0.lon, spot.lat, spot.lon) / max($0.hAcc, 1) }, over = off.filter { $0 > 1 }.count
        return over == 0 || (both && 3 * over <= off.count && off.allSatisfy { $0 <= 2 })
    }

    /// Rough fixes that tell nothing: guesses from the phone masts with one same spot before and after them (`oneStay`), or at the trip's end,
    /// none farther from that spot than it says it may be off (`fits`). Drawn, they are a long line out of the place where you stood. Only the line
    /// leaves them out, and only off the matched tracks: they can also be the first metres of a train.
    static func guesses(_ p: [FilteredPoint]) -> Set<Int> {
        var out = Set<Int>(), a: FilteredPoint?, from = 0   // the last precise fix, and the first rough one after it
        for i in 0...p.count {
            let b = i < p.count ? p[i] : nil
            if let b, b.kind == .rough { continue }
            if from < i, let spot = a ?? b, a == nil || b == nil || oneStay(a!, b!, p[from..<i]),
               fits(p[from..<i], spot, both: a != nil && b != nil) { out.formUnion(from..<i) }
            a = b; from = i + 1
        }
        return p.count - out.count >= 2 ? out : []
    }

    /// A street piece as it leaves the recorded path: from its point nearest to `p`, at most 40 m on. Matched by the fixes but joined to
    /// the smoothed path, it would run past the place where the two part and come back.
    static func from(_ p: (lat: Double, lon: Double), _ street: [(lat: Double, lon: Double)]) -> [(lat: Double, lon: Double)] {
        var best = Double.infinity, out = street, gone = 0.0
        for i in street.indices.dropLast() where gone < 40 {
            let a = street[i], b = street[i + 1], len = Geo.distance(a.lat, a.lon, b.lat, b.lon), kx = cos(a.lat * .pi / 180)
            let dx = (b.lon - a.lon) * kx, dy = b.lat - a.lat, l2 = dx * dx + dy * dy
            let on = l2 > 0 ? ((p.lon - a.lon) * kx * dx + (p.lat - a.lat) * dy) / l2 : 0
            let f = max(0, min(1, on, (40 - gone) / max(len, 0.01)))
            let q = (lat: a.lat + f * dy, lon: a.lon + f * (b.lon - a.lon)), d = Geo.distance(p.lat, p.lon, q.lat, q.lon)
            if d < best - 0.5 { best = d; out = [q] + street[(i + 1)...] }
            gone += len
        }
        return out
    }

    /// The trip as the map draws it: smoothed points (rough ones too), and every confident matched stretch drawn along its street, rail or
    /// ferry line (solid even when the fixes were rough); vertices borrow the nearest fix's speed. Then simplified like `make`.
    public static func snapped(_ trip: Trip, smoothed: [Date: (lat: Double, lon: Double)], matches: [MatchedStretch],
                               ways: [Int64: Way], modes: [ModeStretch] = []) -> TripLine {
        let p = trip.points
        // Rough fixes too: the smoother weighs a lone one (iOS's "2 km" fix in a tram) almost to nothing, so drawing it raw
        // put a 700 m spike on the line (21 Nov 2026); a long rough run keeps its shape through its own consistency.
        var coords = p.map { q in smoothed[q.t] ?? (lat: q.lat, lon: q.lon) }
        var speeds = speeds(p, coords), real = walked(p, coords)
        let at = Dictionary(p.enumerated().map { ($1.t, $0) }, uniquingKeysWith: { a, _ in a })
        var idle = guesses(p)
        var nc: [(lat: Double, lon: Double)] = [], ns: [Double] = [], nr: [Bool] = [], next = 0, piece = 0, past = 0.0   // piece: where the last street begins in nc; past: metres of ways drawn past the fixes
        func recorded(_ r: Range<Int>) -> Bool {   // the path as recorded between two streets
            let kept = r.filter { !idle.contains($0) }
            guard let first = kept.first else { return false }
            if nc.count - piece > 1 {
                let end = Array(from(coords[first], nc[piece...].reversed()).reversed()), n = nc.count - piece - end.count
                nc.removeLast(n); ns.removeLast(n); nr.removeLast(n)
                nc[nc.count - 1] = end[end.count - 1]
            }
            for i in kept { nc.append(coords[i]); ns.append(speeds[i]); nr.append(real[i]) }
            return true
        }
        let sure = matches.filter { $0.confidence >= MapMatcher.confident }.sorted { ($0.start, $0.seq) < ($1.start, $1.seq) }
        // A jump nobody can make on foot: the fixes in it are left out, so the line goes straight on where you were again.
        for l in MapMatcher.leaps(p, p.indices.filter { p[$0].kind != .still }, MapMatcher.modesAt(p, modes))
        where !sure.contains(where: { $0.start < $0.end && $0.end > p[l.i].t && $0.start < p[l.j].t }) { idle.formUnion((l.i + 1)..<l.j) }
        for (k, m) in sure.enumerated() {
            guard let first = at[m.start], let last = at[m.end], first >= next, first <= last, let way = ways[m.wayId] else { continue }
            var street = way.slice(fromM: m.fromM, toM: m.toM, near: Array(coords[first...last]))
            // Two stretches that meet at a corner: the line turns on the corner, not through the fixes beside it.
            // Unless you went off and came back to it in between: over 40 m farther than by way of the corner.
            func off(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double)) -> Double { Geo.distance(a.lat, a.lon, b.lat, b.lon) }
            var joined = false
            if next > 0, let l = nc.last, let s = street.first, off(l, s) <= 1 {
                let went = (next..<max(next, first + 1)).reduce(0.0) { $0 + (real[$1] ? off(coords[$1 - 1], coords[$1]) : 0) }
                joined = went <= max(off(coords[next - 1], l) + off(l, coords[first]), past) + 40
            }
            if !joined, recorded(next..<first), let l = nc.last { street = from(l, street) }
            piece = nc.count
            past = m.start == m.end ? past + zip(street, street.dropFirst()).reduce(0.0) { $0 + off($1.0, $1.1) } : 0
            // Up a street and back down it (`MapMatcher.legs`) is walked too.
            let turned = (k > 0 && sure[k - 1].wayId == m.wayId && sure[k - 1].end == m.start) || (k + 1 < sure.count && sure[k + 1].wayId == m.wayId && sure[k + 1].start == m.end)
            nr += [Bool](repeating: turned, count: street.count)
            var j = first   // vertices run in travel order, so the nearest fix only moves forward
            for v in street {
                while j < last, Geo.distance(v.lat, v.lon, coords[j + 1].lat, coords[j + 1].lon) < Geo.distance(v.lat, v.lon, coords[j].lat, coords[j].lon) { j += 1 }
                nc.append(v); ns.append(speeds[j])
            }
            // A way too short to hold a fix is timed at the next stretch's first fix: that fix belongs to the next stretch.
            next = k + 1 < sure.count && sure[k + 1].start == m.end ? last : last + 1
        }
        _ = recorded(next..<p.count)
        coords = nc; speeds = ns; real = nr
        guard next > 0 || !smoothed.isEmpty else { return make(trip) }
        let clean = Simplify.dropSpikes(coords, walked: real)   // out-and-back jumps first
        let kept = Simplify.douglasPeucker(clean.map { coords[$0] }, tolerance: tolerance).map { clean[$0] }
        let lats = coords.map(\.lat), lons = coords.map(\.lon)
        return TripLine(start: trip.start, end: trip.end, minLat: lats.min()!, maxLat: lats.max()!, minLon: lons.min()!, maxLon: lons.max()!,
                        distance: trip.distance, coords: kept.map { (coords[$0].lat, coords[$0].lon, speeds[$0]) }, topSpeed: topSpeed(p))
    }
}
