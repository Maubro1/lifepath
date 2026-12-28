import Foundation

/// The ways you usually go between one place and a neighbourhood you often go to, there and back together.
public struct UsualWays: Sendable {
    public struct Way: Sendable {
        public var lines: [[(lat: Double, lon: Double)]]
        public var last: Date
        public var count: Int { lines.count }
    }
    public var home, to: (lat: Double, lon: Double)
    public var placeId: Int64?         // the spot you went to most, there
    public var ways: [Way]             // most used first
    public var count: Int { ways.reduce(0) { $0 + $1.count } }
}

public enum Journeys {
    static let farther = 1200.0, together = 1000.0   // m: a journey is at least this far; ends this close are one neighbourhood
    static let near = 80.0, apart = 0.35             // the same way: no more than this share further off than that
    public static let least = 5

    /// `stays` and `lines` in time order. Journeys with a hole of over 400 m in their line are left out: which way they went isn't known.
    public static func usual(home: (lat: Double, lon: Double), stays: [(span: Span, placeId: Int64?)], lines: [(start: Date, end: Date, coords: [(lat: Double, lon: Double)])]) -> [UsualWays] {
        struct Trip { var other: (lat: Double, lon: Double); var placeId: Int64?; var coords: [(lat: Double, lon: Double)]; var at: Date }
        func atHome(_ s: Span) -> Bool { Geo.distance(s.lat, s.lon, home.lat, home.lon) < 150 }
        var trips: [Trip] = [], k = 0
        for (a, b) in zip(stays, stays.dropFirst()) {
            let out = atHome(a.span), o = out ? b : a
            guard out != atHome(b.span), Geo.distance(o.span.lat, o.span.lon, home.lat, home.lon) >= farther, b.span.start.timeIntervalSince(a.span.end) < 4 * 3600 else { continue }
            while k < lines.count, lines[k].end <= a.span.end { k += 1 }
            var path = [(lat: a.span.lat, lon: a.span.lon)], whole = true, i = k
            while i < lines.count, lines[i].start < b.span.start {
                guard let first = lines[i].coords.first else { i += 1; continue }
                if Geo.distance(path.last!.lat, path.last!.lon, first.lat, first.lon) > 400 { whole = false }
                path += lines[i].coords; i += 1
            }
            guard whole, path.count > 1, Geo.distance(path.last!.lat, path.last!.lon, b.span.lat, b.span.lon) <= 400 else { continue }
            trips.append(Trip(other: (o.span.lat, o.span.lon), placeId: o.placeId, coords: path, at: b.span.start))
        }
        var out: [UsualWays] = []
        while trips.count >= least {
            // The spot with the most journeys to and from its surroundings goes first.
            let sizes = trips.map { t in trips.reduce(0) { $0 + (Geo.distance($1.other.lat, $1.other.lon, t.other.lat, t.other.lon) <= together ? 1 : 0) } }
            let best = sizes.indices.max { sizes[$0] < sizes[$1] }!
            guard sizes[best] >= least else { break }
            let to = trips[best].other
            func here(_ t: Trip) -> Bool { Geo.distance(t.other.lat, t.other.lon, to.lat, to.lon) <= together }
            let mine = trips.filter(here)
            trips.removeAll(where: here)
            var ways: [(middle: [(lat: Double, lon: Double)], way: UsualWays.Way)] = []
            for t in mine {
                // The first and last bit differ with the door you go to; what is between tells the way.
                let m = sampled(t.coords).filter { Geo.distance($0.lat, $0.lon, home.lat, home.lon) > together / 2 && Geo.distance($0.lat, $0.lon, to.lat, to.lon) > min(700, 0.35 * Geo.distance(home.lat, home.lon, to.lat, to.lon)) }
                guard m.count > 3 else { continue }
                if let w = ways.firstIndex(where: { off(m, $0.middle) < apart && off($0.middle, m) < apart }) {
                    ways[w].way.lines.append(t.coords); ways[w].way.last = max(ways[w].way.last, t.at)
                } else { ways.append((m, UsualWays.Way(lines: [t.coords], last: t.at))) }
            }
            guard ways.reduce(0, { $0 + $1.way.count }) >= least else { continue }
            let ids = Dictionary(grouping: mine.compactMap(\.placeId), by: { $0 }).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }
            out.append(UsualWays(home: home, to: to, placeId: ids?.key, ways: ways.map(\.way).sorted { ($0.count, $0.last) > ($1.count, $1.last) }))
        }
        return out
    }

    /// One point every 30 m or so.
    private static func sampled(_ c: [(lat: Double, lon: Double)]) -> [(lat: Double, lon: Double)] {
        var out = [c[0]]
        for q in c.dropFirst() {
            let p = out.last!, d = Geo.distance(p.lat, p.lon, q.lat, q.lon), n = Int(d / 30)
            guard n > 0 else { continue }
            for i in 1...n { let f = Double(i) * 30 / d; out.append((p.lat + (q.lat - p.lat) * f, p.lon + (q.lon - p.lon) * f)) }
        }
        return out
    }

    /// The share of `a` further than `near` from `b`.
    private static func off(_ a: [(lat: Double, lon: Double)], _ b: [(lat: Double, lon: Double)]) -> Double {
        let kx = PlaceGrid.mPerLat * cos(a[0].lat * .pi / 180) / near, ky = PlaceGrid.mPerLat / near
        struct Cell: Hashable { var x, y: Int }
        var cells: [Cell: [(x: Double, y: Double)]] = [:]
        for p in b { let x = p.lon * kx, y = p.lat * ky; cells[Cell(x: Int(x.rounded(.down)), y: Int(y.rounded(.down))), default: []].append((x, y)) }
        var far = 0
        for p in a {
            let x = p.lon * kx, y = p.lat * ky, i = Int(x.rounded(.down)), j = Int(y.rounded(.down))
            var hit = false
            for u in i - 1...i + 1 where !hit { for v in j - 1...j + 1 where !hit { hit = cells[Cell(x: u, y: v)]?.contains { hypot($0.x - x, $0.y - y) < 1 } ?? false } }
            if !hit { far += 1 }
        }
        return Double(far) / Double(a.count)
    }
}
