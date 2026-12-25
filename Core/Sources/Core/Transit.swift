import Foundation

/// One public-transport line in one direction, from an OSM route relation: its stops in order and its track.
public struct Route: Sendable, Equatable {
    public struct Stop: Sendable, Equatable {
        public var id: Int64
        public var lat: Double, lon: Double
        public init(id: Int64, lat: Double, lon: Double) { self.id = id; self.lat = lat; self.lon = lon }
    }
    public var id: Int64
    public var mode: TravelMode
    public var stops: [Stop]
    public var path: [(lat: Double, lon: Double)]

    public init(id: Int64, mode: TravelMode, stops: [Stop], path: [(lat: Double, lon: Double)]) {
        self.id = id; self.mode = mode; self.stops = stops; self.path = path
    }

    public static func == (a: Route, b: Route) -> Bool {
        a.id == b.id && a.mode == b.mode && a.stops == b.stops && a.path.count == b.path.count
            && zip(a.path, b.path).allSatisfy { $0.lat == $1.lat && $0.lon == $1.lon }
    }

    /// OSM `route=` values LifePath snaps to, and the mode each means.
    public static func mode(_ route: String) -> TravelMode? {
        switch route {
        case "train", "subway", "light_rail", "monorail": .train
        case "tram": .tram
        case "bus", "trolleybus": .bus
        case "ferry": .boat
        default: nil
        }
    }
}

/// Snaps a ride to the line it was on (stage 7 spec, section 3): its first and last fixes lie near two stops of one route
/// relation, boarding before alighting (which settles the direction), and its fixes follow that route's track between them.
public enum Transit {
    /// Stop radius by mode: stations are big, bus stops small. Train: 250 m got all 24 rail rides of 16-30 Nov 2026 right, 150 m
    /// missed two; 350 m and more picked the next tram stop more often.
    static func radius(_ m: TravelMode) -> Double { m == .train ? 250 : m == .bus ? 40 : 80 }
    /// How close fixes must follow the track.
    static func tolerance(_ m: TravelMode) -> Double { m == .train || m == .boat ? 60 : 30 }

    public static func match(_ piece: [FilteredPoint], routes: [Route]) -> (route: Route, from: Int, to: Int, path: [(lat: Double, lon: Double)])? {
        guard let first = piece.first, let last = piece.last else { return nil }
        var best: (route: Route, from: Int, to: Int, path: [(lat: Double, lon: Double)], passed: Int, length: Double)?
        var tied = false
        let moving = piece.filter { $0.kind == .moving }
        let ridden = zip(moving, moving.dropFirst()).map { Geo.distance($0.lat, $0.lon, $1.lat, $1.lon) }.reduce(0) { $0 + ($1 > 200 ? 1.5 * $1 : $1) }
        for r in routes where r.stops.count >= 2 && r.path.count >= 2 {
            let rad = radius(r.mode)
            func nearest(_ p: FilteredPoint) -> Int? {
                // The first and last fix are often a few steps from the stop: twice as far, see `vague`.
                let reach = r.mode == .bus ? 2 * rad : rad
                return r.stops.indices.filter { Geo.distance(p.lat, p.lon, r.stops[$0].lat, r.stops[$0].lon) <= reach }
                    .min { Geo.distance(p.lat, p.lon, r.stops[$0].lat, r.stops[$0].lon) < Geo.distance(p.lat, p.lon, r.stops[$1].lat, r.stops[$1].lon) }
            }
            guard let i = nearest(first), let j = nearest(last), i < j else { continue }
            let a = vertex(r.path, near: r.stops[i]), b = vertex(r.path, near: r.stops[j])
            guard a < b else { continue }
            let slice = Array(r.path[a...b])
            // Boarded or alighted past `rad` of a stop: only a ride that follows the track nearly all the way was this bus.
            let vague = r.mode == .bus && (Geo.distance(first.lat, first.lon, r.stops[i].lat, r.stops[i].lon) > rad
                                           || Geo.distance(last.lat, last.lon, r.stops[j].lat, r.stops[j].lon) > rad)
            // Fixes along the way follow the track; with no fixes between the stations (a metro) the stations decide. Fixes inside
            // the end stations say nothing about the track: 27 s standing in Utrecht Centraal, 95 m off the route's stop, outvoted a
            // ride's good fixes (2026-11-24).
            let precise = piece.filter { p in p.kind == .moving && ![r.stops[i], r.stops[j]].contains { Geo.distance(p.lat, p.lon, $0.lat, $0.lon) <= rad } }
            let near = precise.filter { distance($0, to: slice) <= tolerance(r.mode) }.count
            guard precise.isEmpty || Double(near) >= (vague ? 0.8 : 0.7) * Double(precise.count) else { continue }
            // Rough fixes lie about 200 m off the right track (median, at most 240 m over 17 rides) and kilometres off a detour between
            // the same stations, which otherwise ties with it.
            let rough = piece.filter { $0.kind == .rough }.map { distance($0, to: slice) }.sorted()
            if rough.count >= 5, rough[rough.count / 2] > 1500 { continue }
            let passed = r.stops[(i + 1)..<j].filter { s in piece.contains { Geo.distance($0.lat, $0.lon, s.lat, s.lon) <= rad } }.count
            let length = zip(slice, slice.dropFirst()).map { Geo.distance($0.lat, $0.lon, $1.lat, $1.lon) }.reduce(0, +)
            // A bus may be sent round a closed road, which makes the ride longer than its line, but it never leaves a part of the line out:
            // a drive that shares most of a line would be drawn round the loops it never took. (Fixes beside the track prove nothing:
            // inside a bus GPS can drift far off while claiming to be good.) Steps over 200 m are GPS gaps, perhaps round a bend.
            if r.mode == .bus, length > 1.1 * ridden + 200 { continue }
            if let b = best {
                if passed > b.passed { best = (r, i, j, slice, passed, length); tied = false }
                else if passed == b.passed && abs(length - b.length) > 0.1 * b.length { tied = true }   // a different track: unsure
            } else { best = (r, i, j, slice, passed, length) }
        }
        guard let best, !tied else { return nil }
        return (best.route, best.from, best.to, best.path)
    }

    /// A ride's fixes between `start` and `end`, led by the last precise fix before it and followed by the first after it (where
    /// you stood on the platform): a ride's own first and last fixes are often rough and hundreds of metres off, so `match`
    /// found no station at the ends (a Utrecht-Rotterdam ride starting with a "1.2 km" fix 2 km from any stop, 2026-11-24).
    public static func anchored(_ points: [FilteredPoint], from start: Date, to end: Date) -> [FilteredPoint] {
        let ride = points.filter { $0.t >= start && $0.t <= end && $0.kind != .still }
        let lead = points.last { $0.t < start && $0.kind != .rough }, tail = points.first { $0.t > end && $0.kind != .rough }
        return (lead.map { [$0] } ?? []) + ride + (tail.map { [$0] } ?? [])
    }

    /// The path vertex closest to a stop.
    static func vertex(_ path: [(lat: Double, lon: Double)], near s: Route.Stop) -> Int {
        path.indices.min { Geo.distance(path[$0].lat, path[$0].lon, s.lat, s.lon) < Geo.distance(path[$1].lat, path[$1].lon, s.lat, s.lon) }!
    }

    /// Metres from a fix to a polyline (local flat projection around the fix).
    static func distance(_ p: FilteredPoint, to line: [(lat: Double, lon: Double)]) -> Double { distance((lat: p.lat, lon: p.lon), to: line) }
    static func distance(_ p: (lat: Double, lon: Double), to line: [(lat: Double, lon: Double)]) -> Double {
        let k = cos(p.lat * .pi / 180), m = 111_320.0
        func xy(_ c: (lat: Double, lon: Double)) -> (x: Double, y: Double) { ((c.lon - p.lon) * m * k, (c.lat - p.lat) * m) }
        var best = Double.infinity
        for (a, b) in zip(line, line.dropFirst()) {
            let u = xy(a), v = xy(b), dx = v.x - u.x, dy = v.y - u.y, len2 = dx * dx + dy * dy
            let t = len2 == 0 ? 0 : min(1, max(0, -(u.x * dx + u.y * dy) / len2))
            best = min(best, ((u.x + t * dx) * (u.x + t * dx) + (u.y + t * dy) * (u.y + t * dy)).squareRoot())
        }
        return line.count == 1 ? Geo.distance(p.lat, p.lon, line[0].lat, line[0].lon) : best
    }

    /// A ride stretch: its fixes, whether a walk touches it on each side, whether it may join the piece before it (no stay,
    /// no long walk and under 3 h between them), and the last precise fix before it and the first after it (`lead`, `tail`:
    /// where you stood on the platform; a ride's own first and last fixes are often rough and hundreds of metres off).
    /// `stoodBefore`, `stoodAfter`: the same, but where you last (or first) stood still (`stood`), for when GPS woke in a train already moving.
    public struct Piece: Sendable {
        public var points: [FilteredPoint]
        public var walkBefore, walkAfter, joins: Bool
        public var lead, tail, stoodBefore, stoodAfter: FilteredPoint?
        public init(points: [FilteredPoint], walkBefore: Bool, walkAfter: Bool, joins: Bool, lead: FilteredPoint? = nil, tail: FilteredPoint? = nil,
                    stoodBefore: FilteredPoint? = nil, stoodAfter: FilteredPoint? = nil) {
            self.points = points; self.walkBefore = walkBefore; self.walkAfter = walkAfter; self.joins = joins; self.lead = lead; self.tail = tail
            self.stoodBefore = stoodBefore; self.stoodAfter = stoodAfter
        }
    }

    /// The last of these precise fixes (time order) where you stood: a rest, or a minute within 60 m. Reversed points give the first one.
    public static func stood(_ points: [FilteredPoint]) -> FilteredPoint? {
        points.indices.reversed().first { i in
            let p = points[i]
            guard p.kind != .still else { return true }
            var j = i
            while j > 0, Geo.distance(points[j - 1].lat, points[j - 1].lon, p.lat, p.lon) <= 60 {
                j -= 1
                if abs(p.t.timeIntervalSince(points[j].t)) >= 60 { return true }
            }
            return false
        }.map { points[$0] }
    }

    /// Rides cut into pieces by signal gaps or long station stops, linked back together: consecutive pieces that joined
    /// match one route between two stations (`match`), each end settled at its station, and every gap passable by train.
    /// Returns, per piece of each ride (one piece or more), its share of the route's track; a share runs on to the next piece,
    /// so gaps are drawn too.
    public static func link(_ pieces: [Piece], routes: [Route]) -> [(piece: Int, stretch: MatchedStretch, mode: TravelMode)] {
        var out: [(piece: Int, stretch: MatchedStretch, mode: TravelMode)] = [], i = 0
        while i < pieces.count {
            // From the piece alone on: one the trip snapped on a station blip, or not at all, gets another chance here.
            var j = i, found = false
            while !found, j < pieces.count, j - i <= 8, j == i || pieces[j].joins {
                defer { if !found { j += 1 } }
                let plain = pieces[i...j].flatMap(\.points)
                // A platform on the far side of a joined piece belongs to that piece, or one piece would claim the whole ride.
                func own(before p: FilteredPoint?) -> FilteredPoint? { p.flatMap { i > 0 && pieces[i].joins && $0.t <= pieces[i - 1].points.last!.t ? nil : $0 } }
                func own(after p: FilteredPoint?) -> FilteredPoint? { p.flatMap { j + 1 < pieces.count && pieces[j + 1].joins && $0.t >= pieces[j + 1].points[0].t ? nil : $0 } }
                var lead = own(before: pieces[i].lead), tail = own(after: pieces[j].tail)
                func anchored() -> [FilteredPoint] { (lead.map { [$0] } ?? []) + plain + (tail.map { [$0] } ?? []) }
                var ride = match(anchored(), routes: routes) ?? (lead != nil || tail != nil ? match(plain, routes: routes) : nil)
                if ride == nil {
                    // GPS woke past the platform, in the moving train: the ride starts (or ends) where you last stood.
                    let a = own(before: pieces[i].stoodBefore), z = own(after: pieces[j].stoodAfter), near = (lead, tail)
                    for ends in [(a ?? near.0, near.1), (near.0, z ?? near.1), (a ?? near.0, z ?? near.1)] where ride == nil {
                        (lead, tail) = ends
                        ride = match(anchored(), routes: routes)
                    }
                }
                guard let m = ride else { continue }
                let r = m.route, rad = radius(r.mode)
                // A station passed at speed is a blip: an end counts when a walk touches it or the fixes stay there 30 s.
                func dwell(_ ps: [FilteredPoint], _ s: Route.Stop) -> Bool {
                    let t = ps.filter { Geo.distance($0.lat, $0.lon, s.lat, s.lon) <= rad }.map(\.t)
                    guard let first = t.min(), let last = t.max() else { return false }
                    return last.timeIntervalSince(first) >= 30
                }
                // Standing on the platform before or after the ride settles that end too.
                func at(_ p: FilteredPoint?, _ s: Route.Stop) -> Bool { p.map { Geo.distance($0.lat, $0.lon, s.lat, s.lon) <= rad } ?? false }
                guard pieces[i].walkBefore || at(lead, r.stops[m.from]) || dwell(pieces[i].points, r.stops[m.from]),
                      pieces[j].walkAfter || at(tail, r.stops[m.to]) || dwell(pieces[j].points, r.stops[m.to]) else { continue }
                // Metres along the matched track to a fix (its nearest vertex).
                var cum = [0.0]
                for (a, b) in zip(m.path, m.path.dropFirst()) { cum.append(cum[cum.count - 1] + Geo.distance(a.lat, a.lon, b.lat, b.lon)) }
                func along(_ p: FilteredPoint) -> Double {
                    cum[m.path.indices.min { Geo.distance(m.path[$0].lat, m.path[$0].lon, p.lat, p.lon) < Geo.distance(m.path[$1].lat, m.path[$1].lon, p.lat, p.lon) }!]
                }
                // Across each gap the train moves on along the track, at most 320 km/h (rough fixes get 1.5 km of slack).
                let passable = (i..<j).allSatisfy { k in
                    let a = pieces[k].points.last!, b = pieces[k + 1].points.first!
                    let d = along(b) - along(a)
                    return d >= -300 && d <= 89 * b.t.timeIntervalSince(a.t) + 1500
                }
                guard passable else { continue }
                found = true
                let base = stretch(r, from: m.from, to: m.to, start: plain[0].t, end: plain[plain.count - 1].t).fromM, end = base + cum[cum.count - 1]
                var from = base
                for k in i...j {
                    let to = k == j ? end : min(end, max(from, base + along(pieces[k + 1].points[0])))
                    let share = MatchedStretch(seq: 0, wayId: -r.id, fromM: from, toM: to, confidence: 1, start: pieces[k].points[0].t, end: pieces[k].points.last!.t)
                    out.append((k, share, r.mode))
                    from = to
                }
            }
            i = found ? j + 1 : i + 1
        }
        return out
    }

    /// The ride `k` of a trip on its track, with its ends where it really began and ended. `before`, `after`: the last precise fix before
    /// it and the first after it; nil keeps that end. Two things move an end:
    /// - Rough fixes between the stop where you last stood and the ride are the ride's. Underground, GPS comes back with the train on
    ///   its way, and its first metres would be drawn as a run beside the rails, then again on them.
    /// - The map has one spot per stop, but a train is 100-300 m long: the ride ends beside the fix where the walk takes over, or the
    ///   lines of the two would end apart along the track.
    /// A walk that is taken whole ends before it starts: drop it after the last ride.
    public static func placed(_ s: MatchedStretch, on r: Route, _ modes: inout [ModeStretch], _ k: Int, _ trip: [FilteredPoint],
                              before: FilteredPoint?, after: FilteredPoint?) -> MatchedStretch {
        let foot: Set<TravelMode> = [.walk, .run, .bike], points = trip.filter { $0.kind != .still }
        func at(_ p: FilteredPoint, _ metre: Double) -> Bool {
            var m = 0.0
            for (a, b) in zip(r.path, r.path.dropFirst()) {
                let l = Geo.distance(a.lat, a.lon, b.lat, b.lon)
                if l > 0, m + l >= metre - 1 {
                    let f = min(1, max(0, (metre - m) / l))
                    return Geo.distance(p.lat, p.lon, a.lat + f * (b.lat - a.lat), a.lon + f * (b.lon - a.lon)) <= radius(r.mode)
                }
                m += l
            }
            return false
        }
        /// The metre on the track beside a fix, within a train's length of the stop.
        func beside(_ p: FilteredPoint, _ stop: Double) -> Double {
            let reach = r.mode == .train ? 200.0 : 60, k = cos(p.lat * .pi / 180)
            var best = (at: stop, off: 60.0), m = 0.0
            for (a, b) in zip(r.path, r.path.dropFirst()) {
                let l = Geo.distance(a.lat, a.lon, b.lat, b.lon)
                defer { m += l }
                guard l > 0, m + l >= stop - reach, m <= stop + reach else { continue }
                let dx = (b.lon - a.lon) * k, dy = b.lat - a.lat
                let f = (((p.lon - a.lon) * k * dx + (p.lat - a.lat) * dy) / (dx * dx + dy * dy)) * l
                let at = min(max(f, 0, stop - reach - m), l, stop + reach - m), c = (lat: a.lat + at / l * (b.lat - a.lat), lon: a.lon + at / l * (b.lon - a.lon))
                let off = Geo.distance(p.lat, p.lon, c.lat, c.lon)
                if off < best.off { best = (m + at, off) }
            }
            return best.at
        }
        func end(_ p: FilteredPoint?, _ outside: FilteredPoint?, _ stop: Double) -> Double {
            guard let p, let outside else { return stop }
            let b = beside(outside, stop)
            // Nothing precise from the ride itself: where the walk stopped, if that is clear.
            guard p.kind == .moving else { return outside.hAcc <= 30 ? b : stop }
            // The last fix elsewhere: GPS woke in the moving ride, and that is not where you got in.
            guard abs(p.t.timeIntervalSince(outside.t)) <= 30 || Geo.distance(p.lat, p.lon, outside.lat, outside.lon) <= 100 else { return stop }
            let a = beside(p, stop)
            return abs(a - stop) < abs(b - stop) ? a : b   // GPS often runs past the platform for a moment
        }
        if before != nil, let n = points.lastIndex(where: { $0.t < modes[k].start && $0.kind != .rough }), points[n + 1].t < modes[k].start, at(points[n], s.fromM) {
            let taken = modes.indices.filter { $0 < k && modes[$0].end > points[n].t }
            if taken.allSatisfy({ foot.contains(modes[$0].mode) }) {
                for q in taken { modes[q].end = points[n].t }
                modes[k].start = points[n + 1].t
            }
        }
        if after != nil, let n = points.firstIndex(where: { $0.t > modes[k].end && $0.kind != .rough }), points[n - 1].t > modes[k].end, at(points[n], s.toM) {
            let taken = modes.indices.filter { $0 > k && modes[$0].start < points[n].t }
            if taken.allSatisfy({ foot.contains(modes[$0].mode) }) {
                for q in taken { modes[q].start = points[n].t }
                modes[k].end = points[n - 1].t
            }
        }
        let ride = points.filter { $0.t >= modes[k].start && $0.t <= modes[k].end }
        var s = s
        s.start = modes[k].start; s.end = modes[k].end
        let from = end(ride.first, before, s.fromM), to = end(ride.last, after, s.toM)
        if from < to { s.fromM = from; s.toM = to }
        return s
    }

    /// The matched ride as a stretch on the route's track (way id = -relation id), from stop `i` to stop `j`.
    public static func stretch(_ r: Route, from i: Int, to j: Int, start: Date, end: Date) -> MatchedStretch {
        func along(_ v: Int) -> Double {
            // `1...v` would trap for a ride from the line's first stop
            zip(r.path[..<v], r.path.dropFirst().prefix(v)).map { Geo.distance($0.lat, $0.lon, $1.lat, $1.lon) }.reduce(0, +)
        }
        return MatchedStretch(seq: 0, wayId: -r.id, fromM: along(vertex(r.path, near: r.stops[i])), toM: along(vertex(r.path, near: r.stops[j])),
                              confidence: 1, start: start, end: end)
    }
}
