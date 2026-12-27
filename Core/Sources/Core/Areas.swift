import Foundation

/// A city or a part of one, from OSM. `level` is LifePath's own (`OSM.parseAreas`): 8 a municipality, 7 a city drawn above that level (London),
/// both also for one inside another 7, a borough; 9 and up the smaller parts: 12 for place boundaries and place areas.
public struct Area: Sendable, Equatable {
    public var id: Int64          // relation id; a closed way is stored as -way id, an official Dutch district as minus its code
    public var level: Int
    public var name: String
    public let rings: [[(lat: Double, lon: Double)]]   // outer rings, closed
    public let holes: [[(lat: Double, lon: Double)]]   // inner rings, closed

    public init(id: Int64, level: Int, name: String, rings: [[(lat: Double, lon: Double)]], holes: [[(lat: Double, lon: Double)]]) {
        self.id = id; self.level = level; self.name = name; self.rings = rings; self.holes = holes
        let all = rings.joined()
        middle = Self.middle(rings.max { $0.count < $1.count } ?? [])
        func shoelace(_ r: [(lat: Double, lon: Double)]) -> Double {
            abs(zip(r, r.dropFirst()).map { $0.lon * $1.lat - $1.lon * $0.lat }.reduce(0, +)) / 2
        }
        size = rings.map(shoelace).reduce(0, +) - holes.map(shoelace).reduce(0, +)
        bounds = (all.map(\.lat).min() ?? 0, all.map(\.lat).max() ?? 0, all.map(\.lon).min() ?? 0, all.map(\.lon).max() ?? 0)
    }

    public static func == (a: Area, b: Area) -> Bool {
        func same(_ x: [[(lat: Double, lon: Double)]], _ y: [[(lat: Double, lon: Double)]]) -> Bool {
            x.count == y.count && zip(x, y).allSatisfy { $0.count == $1.count && zip($0, $1).allSatisfy { $0.lat == $1.lat && $0.lon == $1.lon } }
        }
        return a.id == b.id && a.level == b.level && a.name == b.name && same(a.rings, b.rings) && same(a.holes, b.holes)
    }

    public let bounds: (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double)   // of the outer rings

    public let middle: (lat: Double, lon: Double)   // surely inside, where a corner lies on the border with the next one

    /// Halfway the widest stretch across the ring at half its height.
    private static func middle(_ r: [(lat: Double, lon: Double)]) -> (lat: Double, lon: Double) {
        guard let low = r.map(\.lat).min(), let high = r.map(\.lat).max() else { return (0, 0) }
        let lat = (low + high) / 2
        let x = zip(r, r.dropFirst()).filter { ($0.lat > lat) != ($1.lat > lat) }.map { $0.lon + ($1.lon - $0.lon) * (lat - $0.lat) / ($1.lat - $0.lat) }.sorted()
        let spans = stride(from: 0, to: x.count - 1, by: 2).map { (x[$0], x[$0 + 1]) }
        return spans.max { $0.1 - $0.0 < $1.1 - $1.0 }.map { (lat, ($0.0 + $0.1) / 2) } ?? r[0]
    }

    /// Even-odd test over all rings: inside an outer ring and not inside a hole.
    public func contains(lat: Double, lon: Double) -> Bool {
        guard lat >= bounds.minLat, lat <= bounds.maxLat, lon >= bounds.minLon, lon <= bounds.maxLon else { return false }
        func inside(_ r: [(lat: Double, lon: Double)]) -> Bool {
            var c = false, j = r.count - 1
            for i in r.indices {
                if (r[i].lat > lat) != (r[j].lat > lat),
                   lon < (r[j].lon - r[i].lon) * (lat - r[i].lat) / (r[j].lat - r[i].lat) + r[i].lon { c.toggle() }
                j = i
            }
            return c
        }
        return (rings + holes).filter(inside).count % 2 == 1
    }

    /// Size for picking the smallest containing area: shoelace in degrees² (outer minus holes).
    let size: Double
}

public struct AreaLabel: Sendable, Equatable {
    public var level: Int
    public var name: String
    public init(level: Int, name: String) { self.level = level; self.name = name }
}

public enum Areas {
    /// Joins member ways end to end into closed rings, reversing as needed; chains that never close are dropped.
    public static func assemble(_ members: [(role: String, coords: [(lat: Double, lon: Double)])])
        -> (outer: [[(lat: Double, lon: Double)]], inner: [[(lat: Double, lon: Double)]]) {
        func rings(_ parts: [[(lat: Double, lon: Double)]]) -> [[(lat: Double, lon: Double)]] {
            func same(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double)) -> Bool { a.lat == b.lat && a.lon == b.lon }
            var left = parts.filter { $0.count >= 2 }, out: [[(lat: Double, lon: Double)]] = []
            while !left.isEmpty {
                var ring = left.removeFirst()
                while !same(ring.first!, ring.last!) {
                    guard let k = left.firstIndex(where: { same($0.first!, ring.last!) || same($0.last!, ring.last!) }) else { break }
                    let next = left.remove(at: k)
                    ring += (same(next.first!, ring.last!) ? next : next.reversed()).dropFirst()
                }
                if ring.count >= 4 && same(ring.first!, ring.last!) { out.append(ring) }
            }
            return out
        }
        return (rings(members.filter { $0.role != "inner" }.map(\.coords)), rings(members.filter { $0.role == "inner" }.map(\.coords)))
    }

    /// The city holding the point, the parts of it holding the point, smallest first, and the smallest of those; the city itself when there is none.
    public static func locate(lat: Double, lon: Double, in areas: [Area]) -> (city: Area?, neighbourhood: Area?, parts: [Area]) {
        let holding = areas.filter { $0.contains(lat: lat, lon: lon) }.sorted { $0.size < $1.size }
        guard let city = holding.last(where: { $0.level == 7 }) ?? holding.first(where: { $0.level == 8 }) else { return (nil, nil, []) }
        // shortcut: a part counts as inside its city when its bounding box is, upgrade to a polygon test if borders overlap oddly
        // A kilometre of room: official districts follow the city's border as another map draws it.
        let b = city.bounds, room = 0.01
        let parts = holding.prefix { $0.id != city.id }.filter { a in
            let x = a.bounds
            return x.minLat >= b.minLat - room && x.maxLat <= b.maxLat + room && x.minLon >= b.minLon - room && x.maxLon <= b.maxLon + room
        }
        return (city, parts.first ?? city, parts)
    }

    /// The cities: a borough of London is a part of London.
    public static func cities(in areas: [Area]) -> [Area] {
        let all = areas.filter { $0.level <= 8 }.map { (area: $0, size: $0.size) }, whole = all.filter { $0.area.level == 7 }
        return all.filter { a in !whole.contains { $0.size > a.size && $0.area.contains(lat: a.area.middle.lat, lon: a.area.middle.lon) } }.map(\.area)
    }

    /// Everything drawn inside a city.
    public static func parts(of city: Area, in areas: [Area]) -> [Area] {
        let size = city.size
        return areas.filter { $0.id != city.id && city.contains(lat: $0.middle.lat, lon: $0.middle.lon) && $0.size < size }
    }

    /// The districts of a city: its largest parts that lie in no other part. Countries number them differently, so only where they lie counts.
    /// A part that fills more than half the city is the town itself (Utrecht in Utrecht, beside three villages): the parts inside it instead.
    /// So is the only one there is (Rotterdam in Rotterdam, beside a harbour larger than itself), and one that a single part fills: New York
    /// County is Manhattan. One that is the whole city again is no district either.
    public static func districts(of city: Area, in areas: [Area]) -> [Area] {
        var left = parts(of: city, in: areas).map { (area: $0, size: $0.size) }
        func inside(_ a: (area: Area, size: Double), _ b: (area: Area, size: Double)) -> Bool {
            (b.size, a.area.id) > (a.size, b.area.id) && b.area.contains(lat: a.area.middle.lat, lon: a.area.middle.lon)
        }
        while true {
            let top = left.filter { a in !left.contains { inside(a, $0) } }
            guard let town = top.first(where: { t in
                let within = left.filter { inside($0, t) }
                return t.size > 0.85 * city.size || within.count > 1 && (t.size > city.size / 2 || top.count == 1) || within.contains { $0.size > 0.85 * t.size }
            }) else { return top.map(\.area) }
            left.removeAll { $0.area.id == town.area.id }
        }
    }

    /// The smallest parts of a city or a district, those that hold no other part; none when it is a single one.
    public static func neighbourhoods(of area: Area, in areas: [Area]) -> [Area] {
        let all = parts(of: area, in: areas).map { (area: $0, size: $0.size) }
        let fine = all.filter { a in !all.contains { b in (a.size, b.area.id) > (b.size, a.area.id) && a.area.contains(lat: b.area.middle.lat, lon: b.area.middle.lon) } }
        return fine.count > 1 ? fine.map(\.area) : []
    }

    /// Whether most of a city shows no districts: fewer than 4 in 5 of its streets (`total` per area) lie in one. The town itself is none.
    public static func lacksDistricts(_ city: Area, in areas: [Area], total: [Int64: Int]) -> Bool {
        let own = districts(of: city, in: areas).filter { $0.size <= city.size / 2 }
        return own.reduce(0) { $0 + (total[$1.id] ?? 0) } * 5 < (total[city.id] ?? 0) * 4
    }
}
