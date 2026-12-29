import Foundation

/// Where a city's name belongs: where its named streets lie closest together. The middle of its borders is often a forest or another
/// village (owner, 29 Dec 2026); in cities whose streets were all there this came to 0.4 to 2.8 km from the old centre, that middle to 14 km.
public enum CityCentre {
    static let spread = 500.0   // metres a street counts around itself

    /// `weights`: how much lies on every tile whose streets are known. `ways`: the streets on a tile. nil: too little of the city is known.
    public static func find(_ city: Area, weights: [Tile: Double], ways: (Tile) -> [Way]) -> (lat: Double, lon: Double)? {
        let b = city.bounds, low = Tile(lat: b.minLat, lon: b.minLon), high = Tile(lat: b.maxLat, lon: b.maxLon)
        func middle(_ t: Tile) -> (lat: Double, lon: Double) { ((Double(t.y) + 0.5) * 0.018, (Double(t.x) + 0.5) * 0.03) }
        var inside = (low.x...high.x).flatMap { x in (low.y...high.y).map { Tile(x: x, y: $0) } }.filter { let m = middle($0); return city.contains(lat: m.lat, lon: m.lon) }
        if inside.isEmpty { inside = [Tile(lat: (b.minLat + b.maxLat) / 2, lon: (b.minLon + b.maxLon) / 2)] }   // smaller than a tile
        guard Double(inside.filter { weights[$0] != nil }.count) >= 0.65 * Double(inside.count) else { return nil }
        func around(_ t: Tile) -> [Tile] { (-1...1).flatMap { x in (-1...1).map { Tile(x: t.x + x, y: t.y + $0) } } }
        func score(_ t: Tile) -> Double {
            around(t).reduce(0) { $0 + (weights[$1] ?? 0) / Double(1 << (abs($1.x - t.x) + abs($1.y - t.y))) }
        }
        let best = inside.map { (t: $0, score: score($0)) }.max { $0.score < $1.score }!.t
        let m = middle(best), east = 111_320 * cos(m.lat * .pi / 180)
        var seen = Set<Int64>(), parts: [(x: Double, y: Double, m: Double)] = []   // metres from the middle of that tile
        for w in around(best).flatMap(ways) where w.name != nil && [.road, .foot, .cycle].contains(w.kind) && seen.insert(w.id).inserted {
            guard let first = w.coords.first, city.contains(lat: first.lat, lon: first.lon) else { continue }
            let line = w.coords.map { (x: ($0.lon - m.lon) * east, y: ($0.lat - m.lat) * 111_320) }
            for (p, q) in zip(line, line.dropFirst()) { parts.append(((p.x + q.x) / 2, (p.y + q.y) / 2, hypot(q.x - p.x, q.y - p.y))) }
        }
        // Uphill to where the streets are densest (mean shift).
        var x = 0.0, y = 0.0
        for _ in 0..<25 {
            var sx = 0.0, sy = 0.0, all = 0.0
            for p in parts {
                let w = p.m * exp(-((p.x - x) * (p.x - x) + (p.y - y) * (p.y - y)) / (2 * spread * spread))
                sx += w * p.x; sy += w * p.y; all += w
            }
            guard all > 0 else { return nil }
            let moved = hypot(sx / all - x, sy / all - y)
            x = sx / all; y = sy / all
            if moved < 5 { break }
        }
        return (m.lat + y / 111_320, m.lon + x / east)
    }
}
