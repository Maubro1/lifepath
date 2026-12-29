import Core
import Foundation
import GRDB

extension Diary {
    /// Every street of a town by how near it is to being walked.
    public func town(_ city: Area, bike: Bool) throws -> TownStreets {
        let b = city.bounds, pad = 0.002
        let ways = try self.ways(minLat: b.minLat - pad, maxLat: b.maxLat + pad, minLon: b.minLon - pad, maxLon: b.maxLon + pad)
        let hits = try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT wayId, seg, bike FROM segmentHit WHERE wayId IN (SELECT id FROM way WHERE maxLat >= ? AND minLat <= ? AND maxLon >= ? AND minLon <= ?)",
                             arguments: [b.minLat - pad, b.maxLat + pad, b.minLon - pad, b.maxLon + pad]).map { SegmentHit(wayId: $0["wayId"], seg: $0["seg"], bike: $0["bike"]) }
        }
        return TownStreets(ways: ways, hits: hits, areas: try areas(minLat: b.minLat, maxLat: b.maxLat, minLon: b.minLon, maxLon: b.maxLon), area: city.id, bike: bike)
    }

    /// The streets around a spot with where you walked or cycled; nil when the street map there isn't on the phone.
    public func around(lat: Double, lon: Double, radius: Double) throws -> Around? {
        let dLat = radius / PlaceGrid.mPerLat, dLon = dLat / max(cos(lat * .pi / 180), 0.05)
        let box = (lat - dLat, lat + dLat, lon - dLon, lon + dLon)
        let ways = try self.ways(minLat: box.0, maxLat: box.1, minLon: box.2, maxLon: box.3)
        guard ways.contains(where: \.countable) else { return nil }
        // The pieces of street already counted as walked: by bus or car none are.
        let hits = try pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT DISTINCT wayId, seg FROM segmentHit WHERE wayId IN (SELECT id FROM way WHERE maxLat >= ? AND minLat <= ? AND maxLon >= ? AND minLon <= ?)
                """, arguments: [box.0, box.1, box.2, box.3]).map { (way: $0["wayId"] as Int64, seg: $0["seg"] as Int) }
        }
        let segs = Dictionary(grouping: hits, by: \.way).mapValues { $0.map(\.seg).sorted() }
        var trail: [[(lat: Double, lon: Double)]] = []
        for w in ways {
            guard let s = segs[w.id] else { continue }
            let length = zip(w.coords, w.coords.dropFirst()).reduce(0) { $0 + Geo.distance($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon) }
            let unit = length / Double(Coverage.segments(length))
            var i = 0
            while i < s.count {   // pieces next to each other in one go
                var j = i
                while j + 1 < s.count, s[j + 1] == s[j] + 1 { j += 1 }
                trail.append(w.slice(fromM: Double(s[i]) * unit, toM: min(Double(s[j] + 1) * unit, length)))
                i = j + 1
            }
        }
        var gone: [(lat: Double, lon: Double, day: Int)] = []
        for l in try tripLines(minLat: box.0, maxLat: box.1, minLon: box.2, maxLon: box.3, from: .distantPast, to: .distantFuture) {
            let day = Int(l.start.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: l.start))) / 86_400
            for (a, b) in zip(l.coords, l.coords.dropFirst()) {
                let n = min(200, max(1, Int(Geo.distance(a.lat, a.lon, b.lat, b.lon) / 50)))
                for k in 0..<n { let f = Double(k) / Double(n); gone.append((a.lat + (b.lat - a.lat) * f, a.lon + (b.lon - a.lon) * f, day)) }
            }
        }
        return Around(ways: ways, trail: trail, gone: gone, lat: lat, lon: lon, radius: radius)
    }

    /// The ways you usually go from a spot, over the last two years.
    public func usualWays(lat: Double, lon: Double, now: Date = Date()) throws -> [UsualWays] {
        let from = now.addingTimeInterval(-2 * 366 * 86_400)
        return Journeys.usual(home: (lat, lon), stays: try stays(from: from).map { ($0.span, $0.placeId) },
                              lines: try tripLines(from: from, to: now).map { l in (l.start, l.end, l.coords.map { (lat: $0.lat, lon: $0.lon) }) })
    }
}
