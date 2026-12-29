import Foundation

/// Where a city's name belongs: the middle of the patch where the most different streets lie together (owner's idea, 29 Dec 2026). The middle
/// of its borders is often a forest or another village. In eight cities it came to 0.03 to 0.5 km from the old centre, that middle to 0.6 to 14.
public enum CityCentre {
    private struct Cell: Hashable { var x, y: Int }
    static let cell = 100.0, spread = 2.0, patch = 0.8   // metres; cells a street counts around itself; share of the densest spot

    /// `weights`: how much lies on every tile whose streets are known. `ways`: the streets on a tile.
    /// nil unless nearly the whole city is known: its centre could be in the part that isn't.
    public static func find(_ city: Area, weights: [Tile: Double], ways: (Tile) -> [Way]) -> (lat: Double, lon: Double)? {
        let b = city.bounds, low = Tile(lat: b.minLat, lon: b.minLon), high = Tile(lat: b.maxLat, lon: b.maxLon)
        let tiles = (low.x...high.x).flatMap { x in (low.y...high.y).map { Tile(x: x, y: $0) } }.filter { t in
            [0.02, 0.5, 0.98].contains { i in [0.02, 0.5, 0.98].contains { j in city.contains(lat: (Double(t.y) + i) * 0.018, lon: (Double(t.x) + j) * 0.03) } }
        }
        guard !tiles.isEmpty, Double(tiles.filter { weights[$0] != nil }.count) >= 0.9 * Double(tiles.count) else { return nil }
        func around(_ t: Tile) -> [Tile] { (-1...1).flatMap { x in (-1...1).map { Tile(x: t.x + x, y: t.y + $0) } } }
        func score(_ t: Tile) -> Double {
            around(t).reduce(0) { $0 + (weights[$1] ?? 0) / Double(1 << (abs($1.x - t.x) + abs($1.y - t.y))) }
        }
        // Only the streets around the three fullest tiles are read, each away from the others.
        var full: [Tile] = []
        for (t, _) in tiles.map({ ($0, score($0)) }).sorted(by: { ($0.1, $0.0.x, $0.0.y) > ($1.1, $1.0.x, $1.0.y) }) where full.count < 3 {
            if !full.contains(where: { abs($0.x - t.x) <= 1 && abs($0.y - t.y) <= 1 }) { full.append(t) }
        }
        let east = 111_320 * cos(b.minLat * .pi / 180)
        var seen = Set<Int64>(), names: [String: [Cell: Double]] = [:]   // metres of a street in every cell
        for w in Set(full.flatMap(around)).flatMap(ways) where [.road, .foot, .cycle].contains(w.kind) {
            guard let name = w.name, seen.insert(w.id).inserted, let first = w.coords.first, city.contains(lat: first.lat, lon: first.lon) else { continue }
            for (p, q) in zip(w.coords, w.coords.dropFirst()) {
                let m = hypot((q.lon - p.lon) * east, (q.lat - p.lat) * 111_320), parts = max(1, (m / cell).rounded(.up))
                for i in 0..<Int(parts) {
                    let f = (Double(i) + 0.5) / parts, x = (p.lon + f * (q.lon - p.lon) - b.minLon) * east, y = (p.lat + f * (q.lat - p.lat) - b.minLat) * 111_320
                    names[name, default: [:]][Cell(x: Int((x / cell).rounded(.down)), y: Int((y / cell).rounded(.down))), default: 0] += m / parts
                }
            }
        }
        var streets: [Cell: Double] = [:], density: [Cell: Double] = [:]   // every name counts once in all, however long the street
        for cells in names.values {
            let all = cells.values.reduce(0, +)
            if all > 0 { for (c, m) in cells { streets[c, default: 0] += m / all } }
        }
        for (c, n) in streets {
            for x in -6...6 { for y in -6...6 { density[Cell(x: c.x + x, y: c.y + y), default: 0] += n * exp(-Double(x * x + y * y) / (2 * spread * spread)) } }
        }
        guard let top = density.max(by: { ($0.value, $0.key.x, $0.key.y) < ($1.value, $1.key.x, $1.key.y) }) else { return nil }
        var inside: Set<Cell> = [top.key], todo = [top.key]
        while let c = todo.popLast() {
            for n in [Cell(x: c.x + 1, y: c.y), Cell(x: c.x - 1, y: c.y), Cell(x: c.x, y: c.y + 1), Cell(x: c.x, y: c.y - 1)]
            where (density[n] ?? 0) >= patch * top.value && inside.insert(n).inserted { todo.append(n) }
        }
        let x = Double(inside.reduce(0) { $0 + $1.x }) / Double(inside.count) + 0.5, y = Double(inside.reduce(0) { $0 + $1.y }) / Double(inside.count) + 0.5
        return (b.minLat + y * cell / 111_320, b.minLon + x * cell / east)
    }
}
