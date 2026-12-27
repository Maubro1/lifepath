import Foundation

public enum WayKind: String, Sendable { case foot, road, rail, tram, ferry, cycle }

public enum StopKind: String, Sendable { case bus, tram, rail, ferry }

public struct Stop: Sendable, Equatable {
    public var id: Int64
    public var kind: StopKind
    public var lat: Double, lon: Double
    public init(id: Int64, kind: StopKind, lat: Double, lon: Double) { self.id = id; self.kind = kind; self.lat = lat; self.lon = lon }
}

public struct Way: Sendable, Equatable {
    public var id: Int64
    public var kind: WayKind
    public var name: String?
    public var oneway: Bool
    public var nodes: [Int64]
    public var coords: [(lat: Double, lon: Double)]
    public var countable: Bool   // a street for Streets walked
    public init(id: Int64, kind: WayKind, name: String?, oneway: Bool, nodes: [Int64], coords: [(lat: Double, lon: Double)], countable: Bool = true) {
        self.id = id; self.kind = kind; self.name = name; self.oneway = oneway; self.nodes = nodes; self.coords = coords; self.countable = countable
    }
    public static func == (a: Way, b: Way) -> Bool {
        a.id == b.id && a.kind == b.kind && a.name == b.name && a.oneway == b.oneway && a.nodes == b.nodes && a.countable == b.countable
            && a.coords.count == b.coords.count && zip(a.coords, b.coords).allSatisfy { $0.lat == $1.lat && $0.lon == $1.lon }
    }
}

extension Way {
    /// The way's geometry from `fromM` to `toM` metres along it (partial end segments included), in that direction: reversed when `toM < fromM`.
    /// A closed way (a roundabout, a pond path) can be gone round either way: the node where its list happens to start is
    /// no wall (a bike path drawn all the way round a roundabout, 16 Nov 2026). One-way: forward. Otherwise the way round
    /// the stretch's `fixes` follow more closely, and with no fixes the shorter one.
    public func slice(fromM: Double, toM: Double, near fixes: [(lat: Double, lon: Double)] = []) -> [(lat: Double, lon: Double)] {
        guard nodes.count > 2, nodes.first == nodes.last else { return straight(fromM: fromM, toM: toM) }
        let total = zip(coords, coords.dropFirst()).map { Geo.distance($0.lat, $0.lon, $1.lat, $1.lon) }.reduce(0, +)
        let forward = toM >= fromM ? straight(fromM: fromM, toM: toM) : straight(fromM: fromM, toM: total) + straight(fromM: 0, toM: toM).dropFirst()
        if oneway { return forward }
        let back = toM < fromM ? straight(fromM: fromM, toM: toM) : straight(fromM: fromM, toM: 0) + straight(fromM: total, toM: toM).dropFirst()
        func length(_ s: [(lat: Double, lon: Double)]) -> Double { zip(s, s.dropFirst()).map { Geo.distance($0.lat, $0.lon, $1.lat, $1.lon) }.reduce(0, +) }
        // The whole way round also passes every fix of a short stretch, so its length counts too: 10 m too long or short weighs
        // as 1 m off the fixes (a few metres of a park path were drawn as 2 km around the park).
        func miss(_ s: [(lat: Double, lon: Double)]) -> Double {
            guard !fixes.isEmpty else { return length(s) }
            let off = fixes.map { Transit.distance(FilteredPoint(t: .distantPast, lat: $0.lat, lon: $0.lon, rawLat: $0.lat, rawLon: $0.lon, hAcc: 0, speed: 0, kind: .moving), to: s) }.reduce(0, +)
            return off / Double(fixes.count) + 0.1 * abs(length(s) - length(fixes))
        }
        return miss(forward) <= miss(back) ? forward : back
    }

    private func straight(fromM: Double, toM: Double) -> [(lat: Double, lon: Double)] {
        let lo = min(fromM, toM), hi = max(fromM, toM)
        var out: [(lat: Double, lon: Double)] = [], at = 0.0
        for i in 0..<max(0, coords.count - 1) {
            let a = coords[i], b = coords[i + 1], len = Geo.distance(a.lat, a.lon, b.lat, b.lon), end = at + len, start = at
            func point(_ m: Double) -> (lat: Double, lon: Double) {
                let t = len == 0 ? 0 : (m - start) / len
                return (a.lat + t * (b.lat - a.lat), a.lon + t * (b.lon - a.lon))
            }
            if end >= lo && start <= hi {
                if out.isEmpty { out.append(point(max(lo, start))) }
                out.append(point(min(hi, end)))
            }
            at = end
        }
        return toM < fromM ? out.reversed() : out
    }
}

/// A 0.03° x 0.018° tile (about 2 km), the unit of street downloads.
public struct Tile: Sendable, Hashable {
    public var x: Int, y: Int
    public init(x: Int, y: Int) { self.x = x; self.y = y }
    public init(lat: Double, lon: Double) { self.init(x: Int((lon / 0.03).rounded(.down)), y: Int((lat / 0.018).rounded(.down))) }
    public var bounds: (minLat: Double, minLon: Double, maxLat: Double, maxLon: Double) {
        (Double(y) * 0.018, Double(x) * 0.03, Double(y + 1) * 0.018, Double(x + 1) * 0.03)
    }
}

public enum OSM {
    private struct Doc: Decodable {
        struct El: Decodable {
            struct P: Decodable { var lat: Double; var lon: Double }
            struct Box: Decodable {
                var minlat, minlon, maxlat, maxlon: Double
                func holds(_ lat: Double, _ lon: Double) -> Bool { lat >= minlat && lat <= maxlat && lon >= minlon && lon <= maxlon }
                func holds(_ b: Box) -> Bool { holds(b.minlat, b.minlon) && holds(b.maxlat, b.maxlon) }
            }
            struct M: Decodable { var type: String; var ref: Int64?; var role: String?; var geometry: [P]?; var lat: Double?; var lon: Double? }
            var type: String; var id: Int64; var lat: Double?; var lon: Double?; var nodes: [Int64]?; var geometry: [P]?; var tags: [String: String]?
            var members: [M]?
            var bounds: Box?
        }
        var elements: [El]
    }

    static func kind(_ t: [String: String]) -> WayKind? {
        if let h = t["highway"] {
            if h == "cycleway" || (["path", "footway", "track"].contains(h) && t["bicycle"] == "designated") { return .cycle }
            return ["footway", "path", "pedestrian", "steps", "track", "living_street"].contains(h) ? .foot : .road
        }
        switch t["railway"] {
        case "rail", "light_rail", "subway": return .rail
        case "tram": return .tram
        default: return t["route"] == "ferry" ? .ferry : nil
        }
    }

    /// A street for Streets walked: foot, cycle and road ways, without motorways, driveways, sidewalks, crossings and private ways.
    static func countable(_ t: [String: String], _ kind: WayKind) -> Bool {
        guard [.foot, .cycle, .road].contains(kind) else { return false }
        if ["motorway", "motorway_link", "trunk_link", "service", "construction", "proposed", "platform", "raceway", "bus_guideway",
            "busway", "corridor", "elevator", "escape"].contains(t["highway"] ?? "") || t["motorroad"] == "yes" { return false }
        if ["sidewalk", "crossing"].contains(t["footway"] ?? "") || t["cycleway"] == "crossing" || t["path"] == "crossing" { return false }
        if ["private", "no"].contains(t["access"] ?? "") || t["foot"] == "no" { return ["yes", "designated", "permissive"].contains(t["foot"] ?? "") }
        return true
    }

    /// What a stored tile contains: 1 = ways only, 2 = plus stops and cycle ways, 3 = plus street flags.
    public static let version = 3

    static func stopKind(_ t: [String: String]) -> StopKind? {
        if t["highway"] == "bus_stop" { return .bus }
        if t["railway"] == "tram_stop" { return .tram }
        if t["railway"] == "station" || t["railway"] == "halt" { return .rail }
        return t["amenity"] == "ferry_terminal" ? .ferry : nil
    }

    /// Ways and stops from Overpass JSON made with `out body geom`; elements that are not mapped travel ways or stops are dropped.
    public static func parse(_ data: Data) throws -> (ways: [Way], stops: [Stop]) {
        let els = try JSONDecoder().decode(Doc.self, from: data).elements
        let stops: [Stop] = els.compactMap { e in
            guard e.type == "node", let tags = e.tags, let k = stopKind(tags), let lat = e.lat, let lon = e.lon else { return nil }
            return Stop(id: e.id, kind: k, lat: lat, lon: lon)
        }
        let ways: [Way] = els.compactMap { e in
            guard e.type == "way", let tags = e.tags, let kind = kind(tags), let nodes = e.nodes, let geo = e.geometry,
                  nodes.count >= 2, nodes.count == geo.count else { return nil }
            // shortcut: oneway=-1 (against the drawn direction) is read as two-way, upgrade if it shows in matches
            let oneway = kind == .road && (["yes", "1", "true"].contains(tags["oneway"] ?? "") || tags["junction"] == "roundabout")
            return Way(id: e.id, kind: kind, name: tags["name"], oneway: oneway, nodes: nodes, coords: geo.map { ($0.lat, $0.lon) },
                       countable: countable(tags, kind))
        }
        return (ways, stops)
    }

    /// Borders touching a tile: cities and finer admin areas as tags only (their shapes come once each from `areaGeometryQuery`), place areas drawn as ways with their shape.
    public static func areaIndexQuery(minLat: Double, minLon: Double, maxLat: Double, maxLon: Double) -> String {
        let b = "(\(minLat),\(minLon),\(maxLat),\(maxLon))"
        return "[out:json][timeout:60];(rel[\"boundary\"=\"administrative\"][\"admin_level\"~\"^(8|9|10|11)$\"]\(b);rel[\"boundary\"=\"place\"][\"place\"~\"^(suburb|quarter|neighbourhood)$\"]\(b););out tags;way[\"place\"~\"^(suburb|quarter|neighbourhood)$\"]\(b);out tags geom;"
    }

    /// What the app asks for a tile: `areaIndexQuery`; what holds the tile's middle, as no border crosses a tile deep inside a city, at every
    /// level a country may draw its cities; and the cities and towns around, which tell which of those borders is one (`cityBorders`).
    public static func areaQuery(minLat: Double, minLon: Double, maxLat: Double, maxLon: Double) -> String {
        let middle = "\((minLat + maxLat) / 2),\((minLon + maxLon) / 2)"
        return areaIndexQuery(minLat: minLat, minLon: minLon, maxLat: maxLat, maxLon: maxLon)
            + "is_in(\(middle))->.a;(rel(pivot.a)[\"boundary\"=\"administrative\"][\"admin_level\"~\"^[2-8]$\"];"
            + "rel[\"boundary\"=\"administrative\"][\"admin_level\"~\"^[4-8]$\"](\(minLat),\(minLon),\(maxLat),\(maxLon)););out tags bb;"
            + "(node[\"place\"=\"city\"](around:70000,\(middle));node[\"place\"=\"town\"](around:25000,\(middle)););out;"
    }

    /// What truly holds each of these points, a count after each (`parseAreas`, `doubts`).
    public static func pointsQuery(_ points: [(lat: Double, lon: Double)]) -> String {
        "[out:json][timeout:60];" + points.map {
            "is_in(\($0.lat),\($0.lon))->.a;rel(pivot.a)[\"boundary\"=\"administrative\"][\"admin_level\"~\"^[4-8]$\"];out tags bb;out count;"
        }.joined()
    }

    private struct CityBorder { var id: Int64; var lat: Double; var lon: Double; var doubt: Bool }

    /// The borders that are a city, wherever a country draws them: every city and town is also a point with a name, and its border is the finest
    /// that holds the point and has its name; for a city also one with its name in it (Greater London, City of Edinburgh). No list of cities or
    /// countries (owner, 27 Dec 2026): tried on 140 cities and villages, only Jakarta came out as its central district.
    /// `holding`: the borders that truly hold each point in doubt, in order; without it the boxes tell.
    private static func cityBorders(_ borders: [Doc.El], _ points: [Doc.El], _ holding: [[Doc.El]]?, _ admin: (Doc.El) -> Int) -> [CityBorder] {
        func names(_ e: Doc.El) -> [String] {
            ["name", "name:en"].compactMap { e.tags?[$0] }.map { n in
                n.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
            }.filter { !$0.isEmpty }
        }
        let all = borders.filter { (2...8).contains(admin($0)) && $0.bounds != nil }.map { (e: $0, names: names($0)) }
        var truth = (holding ?? [])[...]
        func border(_ p: Doc.El, _ among: [(e: Doc.El, names: [String])]) -> CityBorder? {
            let mine = names(p), city = p.tags?["place"] == "city"
            let same = among.filter { !Set($0.names).isDisjoint(with: mine) }
            let found = !same.isEmpty || !city ? same : among.filter { b in
                admin(b.e) > 3 && b.names.contains { b in mine.contains { n in
                    " \(b) ".contains(" \(n) ") || n.count > 1 && !n.contains { $0.isASCII && $0.isLetter } && b.contains(n)   // no spaces between Chinese words
                } }
            }
            guard let b = found.max(by: { (admin($0.e), $0.e.id) < (admin($1.e), $1.e.id) })?.e, let lat = p.lat, let lon = p.lon else { return nil }
            return CityBorder(id: b.id, lat: lat, lon: lon, doubt: same.isEmpty || (4..<8).contains(admin(b)))
        }
        return points.compactMap { p in
            guard let lat = p.lat, let lon = p.lon, let b = border(p, all.filter { $0.e.bounds!.holds(lat, lon) }) else { return nil }
            guard b.doubt, let holds = truth.popFirst() else { return b }
            return border(p, holds.map { ($0, names($0)) })
        }
    }

    public static func areaGeometryQuery(ids: [Int64]) -> String {
        "[out:json][timeout:90];rel(id:\(ids.map(String.init).joined(separator: ",")));out geom;"   // not "out tags geom": that leaves the members, and so every shape, out
    }

    /// Areas with a shape, and the relations whose shape still has to be fetched, with their level (`Area`) and name: hand them on as `known`
    /// with the shapes, as only the first answer tells which are cities. `doubts`: points of cities whose border is not sure: seen from the
    /// village beside it, the province of Groningen is the finest that holds Groningen, and the box of the London Borough of Lambeth holds the
    /// middle of London. Ask `pointsQuery` and parse again with its answer as `holding`.
    public static func parseAreas(_ data: Data, known: [Int64: AreaLabel]? = nil, holding: Data? = nil) throws
        -> (areas: [Area], missing: [Int64: AreaLabel], doubts: [(lat: Double, lon: Double)]) {
        var areas: [Area] = [], missing: [Int64: AreaLabel] = [:]
        let elements = try JSONDecoder().decode(Doc.self, from: data).elements
        func admin(_ e: Doc.El) -> Int { e.tags?["boundary"] == "administrative" ? Int(e.tags?["admin_level"] ?? "") ?? 0 : 12 }
        // Boxes come with the second mention of a border.
        var boxed: [Int64: Doc.El] = [:]
        for e in elements where e.type == "relation" && (boxed[e.id] == nil || e.bounds != nil) { boxed[e.id] = e }
        let borders = Array(boxed.values)
        let truth = try holding.map { try JSONDecoder().decode(Doc.self, from: $0).elements.split(omittingEmptySubsequences: false) { $0.type == "count" }.map(Array.init) }
        let found = cityBorders(borders, elements.filter { $0.type == "node" && $0.tags?["place"] != nil }, truth, admin), cities = Set(found.map(\.id))
        let whole = borders.filter { cities.contains($0.id) && admin($0) < 8 }
        // Where no border has a city's or town's name: the finest one, so every village has its municipality.
        let finest = elements.filter { $0.type == "relation" }.map(admin).filter((4...8).contains).max()
        func level(_ e: Doc.El) -> Int? {
            let own = admin(e)
            guard own <= 8 else { return own }
            if cities.contains(e.id) { return own == 8 ? 8 : 7 }
            guard own > 3 else { return nil }
            return own == finest || whole.contains { w in admin(w) < own && boxed[e.id]?.bounds.map { w.bounds?.holds($0) ?? false } ?? false } ? 8 : nil
        }
        for e in elements {
            guard let t = e.tags, var name = t["name"] else { continue }
            // A name in another script only where the map has no English one.
            if let english = t["name:en"], !name.unicodeScalars.contains(where: { $0.properties.isAlphabetic && $0.value < 0x250 }) { name = english }
            if e.type == "relation" {
                guard let label = known.map({ $0[e.id] }) ?? level(e).map({ AreaLabel(level: $0, name: name) }) else { continue }
                guard let members = e.members else { missing[e.id] = label; continue }
                let r = Areas.assemble(members.compactMap { m in
                    m.type == "way" ? m.geometry.map { (m.role ?? "outer", $0.map { ($0.lat, $0.lon) }) } : nil
                })
                if !r.outer.isEmpty { areas.append(Area(id: e.id, level: label.level, name: label.name, rings: r.outer, holes: r.inner)) }
            } else if e.type == "way", t["place"] != nil, let g = e.geometry, g.count >= 4,
                      g.first!.lat == g.last!.lat, g.first!.lon == g.last!.lon {
                areas.append(Area(id: -e.id, level: 12, name: name, rings: [g.map { ($0.lat, $0.lon) }], holes: []))
            }
        }
        return (areas, missing, found.filter(\.doubt).map { ($0.lat, $0.lon) })
    }

    /// Public-transport routes (train, metro, tram, bus, ferry) passing within 400 m of both ends of one ride, with their shapes: a
    /// handful of lines in one small request, instead of every route of every tile along the way (138 for one tile of central
    /// Utrecht, which the public server kept refusing, 2026-11-24). Only the two places travel, rounded to about 100 m, never the track.
    public static func rideRoutesQuery(from a: (lat: Double, lon: Double), to b: (lat: Double, lon: Double)) -> String {
        let f = "[\"type\"=\"route\"][\"route\"~\"^(train|subway|light_rail|monorail|tram|bus|trolleybus|ferry)$\"]"
        func near(_ p: (lat: Double, lon: Double)) -> String { "around:400,\((p.lat * 1e3).rounded() / 1e3),\((p.lon * 1e3).rounded() / 1e3)" }
        return "[out:json][timeout:60];rel(\(near(a)))\(f)->.a;rel(\(near(b)))\(f)->.b;rel.a.b;out geom;"
    }


    /// Routes with their stops in order and their track joined end to end (oriented from the first stop), and the ids of
    /// relations whose shape still has to be fetched.
    public static func parseRoutes(_ data: Data) throws -> (routes: [Route], missing: [Int64]) {
        var routes: [Route] = [], missing: [Int64] = []
        for e in try JSONDecoder().decode(Doc.self, from: data).elements where e.type == "relation" {
            guard let mode = (e.tags?["route"]).flatMap(Route.mode), let members = e.members else { continue }
            let ways = members.filter { $0.type == "way" }.compactMap(\.geometry)
            guard !ways.isEmpty || members.contains(where: { $0.lat != nil }) else { missing.append(e.id); continue }
            func stops(_ roles: (String) -> Bool) -> [Route.Stop] {
                members.compactMap { m in
                    guard m.type == "node", let r = m.role, roles(r), let lat = m.lat, let lon = m.lon, let id = m.ref else { return nil }
                    return Route.Stop(id: id, lat: lat, lon: lon)
                }
            }
            var list = stops { $0.hasPrefix("stop") }
            if list.isEmpty { list = stops { $0.hasPrefix("platform") } }
            // Ways in member order, each turned to continue from the end so far.
            var path: [(lat: Double, lon: Double)] = []
            func same(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double)) -> Bool { a.lat == b.lat && a.lon == b.lon }
            for (k, w) in ways.enumerated() {
                var c = w.map { (lat: $0.lat, lon: $0.lon) }
                guard k > 0, let end = path.last else { path = c; continue }
                if k == 1, !same(end, c[0]), !same(end, c[c.count - 1]), same(path[0], c[0]) || same(path[0], c[c.count - 1]) {
                    path.reverse()   // the first way pointed away from the second
                }
                // Turn each way to continue from the tail; a way that does not touch it is turned by its nearer end.
                let tail = path[path.count - 1]
                func d(_ p: (lat: Double, lon: Double)) -> Double { Geo.distance(tail.lat, tail.lon, p.lat, p.lon) }
                if same(tail, c[c.count - 1]) || (!same(tail, c[0]) && d(c[c.count - 1]) < d(c[0])) { c.reverse() }
                path += same(tail, c[0]) ? Array(c.dropFirst()) : c
            }
            if let s = list.first, let a = path.first, let z = path.last,
               Geo.distance(s.lat, s.lon, z.lat, z.lon) < Geo.distance(s.lat, s.lon, a.lat, a.lon) { path.reverse() }
            if list.count >= 2 && path.count >= 2 { routes.append(Route(id: e.id, mode: mode, stops: list, path: path)) }
        }
        return (routes, missing)
    }

    public static func query(minLat: Double, minLon: Double, maxLat: Double, maxLon: Double) -> String {
        let b = "(\(minLat),\(minLon),\(maxLat),\(maxLon))"
        return "[out:json][timeout:60];(way[\"highway\"]\(b);way[\"railway\"~\"^(rail|light_rail|subway|tram)$\"]\(b);way[\"route\"=\"ferry\"]\(b);node[\"highway\"=\"bus_stop\"]\(b);node[\"railway\"~\"^(tram_stop|station|halt)$\"]\(b);node[\"amenity\"=\"ferry_terminal\"]\(b););out body geom;"
    }
}

public struct Candidate: Sendable {
    public var wayId: Int64
    public var segment: Int
    public var t: Double
    public var lat: Double, lon: Double
    public var distance: Double
}

public struct RoadGraph: Sendable {
    static let cell = 25.0
    let ways: [Way]
    let index: [Int64: Int]
    let lens: [[Double]]
    var grid: [PlaceCell: [Int]] = [:]  // cell -> (way index << 16 | segment), see seg(_:)
    var edges: [Int64: [(to: Int64, len: Double, against: Bool, way: Int, seg: Int)]] = [:]  // against: backwards on a one-way road

    // shortcut: a way has < 65536 segments, and metres per degree of longitude are those at 52°N (PlaceGrid); upgrade for far-away travel
    public init(ways: [Way]) {
        self.ways = ways
        index = Dictionary(ways.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { $1 })
        lens = ways.map { w in (0..<w.nodes.count - 1).map { Geo.distance(w.coords[$0].lat, w.coords[$0].lon, w.coords[$0 + 1].lat, w.coords[$0 + 1].lon) } }
        for (wi, w) in ways.enumerated() {
            for i in 0..<w.nodes.count - 1 {
                edges[w.nodes[i], default: []].append((w.nodes[i + 1], lens[wi][i], false, wi, i))
                edges[w.nodes[i + 1], default: []].append((w.nodes[i], lens[wi][i], w.oneway, wi, i))
                let a = Self.metres(w.coords[i]), b = Self.metres(w.coords[i + 1])
                for cx in Self.span(a.x, b.x) { for cy in Self.span(a.y, b.y) {
                    grid[PlaceCell(x: cx, y: cy), default: []].append(wi << 16 | i)
                } }
            }
        }
    }

    static func metres(_ c: (lat: Double, lon: Double)) -> (x: Double, y: Double) { (c.lon * PlaceGrid.mPerLon, c.lat * PlaceGrid.mPerLat) }
    static func span(_ a: Double, _ b: Double) -> ClosedRange<Int> { Int((min(a, b) / cell).rounded(.down))...Int((max(a, b) / cell).rounded(.down)) }

    /// Segments within `radius` metres of the point, nearest first, one candidate (the closest position) per segment.
    public func candidates(lat: Double, lon: Double, radius: Double) -> [Candidate] {
        let p = Self.metres((lat, lon))
        var seen = Set<Int>(), out: [Candidate] = []
        for cx in Self.span(p.x - radius, p.x + radius) { for cy in Self.span(p.y - radius, p.y + radius) {
            for s in grid[PlaceCell(x: cx, y: cy)] ?? [] where seen.insert(s).inserted {
                let w = ways[Int(s >> 16)], i = Int(s & 0xFFFF)
                let a = Self.metres(w.coords[i]), b = Self.metres(w.coords[i + 1])
                let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
                let t = l2 == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
                let d = ((a.x + t * dx - p.x) * (a.x + t * dx - p.x) + (a.y + t * dy - p.y) * (a.y + t * dy - p.y)).squareRoot()
                guard d <= radius else { continue }
                out.append(Candidate(wayId: w.id, segment: i, t: t,
                                     lat: w.coords[i].lat + t * (w.coords[i + 1].lat - w.coords[i].lat),
                                     lon: w.coords[i].lon + t * (w.coords[i + 1].lon - w.coords[i].lon), distance: d))
            }
        } }
        return out.sorted { $0.distance < $1.distance }
    }

    /// Shortest distance along the network in metres (partial segments included), nil beyond `limit` or when unreachable.
    /// `oneway: false` lets walkers go against one-way roads.
    public func routeDistance(from a: Candidate, to b: Candidate, limit: Double, oneway: Bool = true) -> Double? {
        guard let ai = index[a.wayId], let bi = index[b.wayId] else { return nil }
        let aw = ways[ai], bw = ways[bi], al = lens[ai][a.segment], bl = lens[bi][b.segment]
        let aOne = oneway && aw.oneway, bOne = oneway && bw.oneway
        if ai == bi && a.segment == b.segment {
            let d = (b.t - a.t) * al
            if d >= 0 || !aOne { return abs(d) <= limit ? abs(d) : nil }
        }
        var dist: [Int64: Double] = [:], heap = MinHeap()
        func push(_ n: Int64, _ d: Double) {
            if d <= limit, d < dist[n, default: .infinity] { dist[n] = d; heap.push(d, n) }
        }
        push(aw.nodes[a.segment + 1], (1 - a.t) * al)
        if !aOne { push(aw.nodes[a.segment], a.t * al) }
        var tail: [Int64: Double] = [bw.nodes[b.segment]: b.t * bl]
        if !bOne { tail[bw.nodes[b.segment + 1]] = min(tail[bw.nodes[b.segment + 1]] ?? .infinity, (1 - b.t) * bl) }
        var best = Double.infinity
        while let (d, n) = heap.pop(), d < best {
            if d > dist[n]! { continue }
            if let t = tail[n] { best = min(best, d + t) }
            for e in edges[n] ?? [] where !(oneway && e.against) { push(e.to, d + e.len) }
        }
        return best <= limit ? best : nil
    }

    /// The ways along the shortest route between candidates on two ways, each with the metres it is used from and to: `a`'s way
    /// from `a` to where the route leaves it, the ways in between, `b`'s way from where the route joins it to `b`.
    func route(from a: Candidate, to b: Candidate, limit: Double, oneway: Bool) -> [(way: Int64, fromM: Double, toM: Double)]? {
        guard let ai = index[a.wayId], let bi = index[b.wayId] else { return nil }
        let aw = ways[ai], bw = ways[bi], al = lens[ai][a.segment], bl = lens[bi][b.segment]
        func at(_ w: Int, _ node: Int) -> Double { lens[w][..<node].reduce(0, +) }
        if ai == bi, a.segment == b.segment, b.t >= a.t || !(oneway && aw.oneway) {   // no node between them
            let u = at(ai, a.segment) + a.t * al, v = at(ai, a.segment) + b.t * al
            return abs(v - u) <= limit ? [(a.wayId, u, v)] : nil
        }
        var dist: [Int64: Double] = [:], from: [Int64: (node: Int64, way: Int, a: Int, b: Int)] = [:], heap = MinHeap()
        dist[aw.nodes[a.segment + 1]] = (1 - a.t) * al; heap.push((1 - a.t) * al, aw.nodes[a.segment + 1])
        if !(oneway && aw.oneway), a.t * al < dist[aw.nodes[a.segment], default: .infinity] {
            dist[aw.nodes[a.segment]] = a.t * al; heap.push(a.t * al, aw.nodes[a.segment])
        }
        let ends = [(node: b.segment, len: b.t * bl)] + (oneway && bw.oneway ? [] : [(node: b.segment + 1, len: (1 - b.t) * bl)])
        var best = limit, last: Int?
        while let (d, n) = heap.pop(), d < best {
            if d > dist[n]! { continue }
            for e in ends where bw.nodes[e.node] == n && d + e.len <= best { best = d + e.len; last = e.node }
            for e in edges[n] ?? [] where !(oneway && e.against) && d + e.len < dist[e.to, default: .infinity] {
                dist[e.to] = d + e.len; heap.push(d + e.len, e.to)
                let up = ways[e.way].nodes[e.seg] == n
                from[e.to] = (n, e.way, up ? e.seg : e.seg + 1, up ? e.seg + 1 : e.seg)
            }
        }
        guard let last else { return nil }
        var out = [(way: b.wayId, fromM: at(bi, last), toM: at(bi, b.segment) + b.t * bl)], n = bw.nodes[last]
        func add(_ way: Int, _ a: Int, _ b: Int) {   // backwards: one way's edges join into one piece
            if out[0].way == ways[way].id, abs(out[0].fromM - at(way, b)) < 0.01 { out[0].fromM = at(way, a) }
            else { out.insert((ways[way].id, at(way, a), at(way, b)), at: 0) }
        }
        while let f = from[n] { add(f.way, f.a, f.b); n = f.node }
        let start = at(ai, a.segment) + a.t * al, node = n == aw.nodes[a.segment + 1] ? a.segment + 1 : a.segment
        if out[0].way == a.wayId, abs(out[0].fromM - at(ai, node)) < 0.01 { out[0].fromM = start }
        else { out.insert((a.wayId, start, at(ai, node)), at: 0) }
        return out
    }

    /// `routeDistance` from `a` to each target with one search: same rules, same results.
    public func routeDistances(from a: Candidate, to targets: [Candidate], limit: Double, oneway: Bool = true) -> [Double?] {
        var out = [Double?](repeating: nil, count: targets.count)
        guard let ai = index[a.wayId] else { return out }
        let aw = ways[ai], al = lens[ai][a.segment], aOne = oneway && aw.oneway
        var tail: [Int64: [(k: Int, len: Double)]] = [:], open: [Int] = []
        for (k, b) in targets.enumerated() {
            guard let bi = index[b.wayId] else { continue }
            let bw = ways[bi], bl = lens[bi][b.segment]
            if ai == bi && a.segment == b.segment {
                let d = (b.t - a.t) * al
                if d >= 0 || !aOne { out[k] = abs(d) <= limit ? abs(d) : nil; continue }
            }
            tail[bw.nodes[b.segment], default: []].append((k, b.t * bl))
            if !(oneway && bw.oneway) { tail[bw.nodes[b.segment + 1], default: []].append((k, (1 - b.t) * bl)) }
            open.append(k)
        }
        guard !open.isEmpty else { return out }
        var dist: [Int64: Double] = [:], heap = MinHeap(), best = [Double](repeating: .infinity, count: targets.count)
        func push(_ n: Int64, _ d: Double) {
            if d <= limit, d < dist[n, default: .infinity] { dist[n] = d; heap.push(d, n) }
        }
        push(aw.nodes[a.segment + 1], (1 - a.t) * al)
        if !aOne { push(aw.nodes[a.segment], a.t * al) }
        while let (d, n) = heap.pop(), open.contains(where: { d < best[$0] }) {
            if d > dist[n]! { continue }
            for t in tail[n] ?? [] { best[t.k] = min(best[t.k], d + t.len) }
            for e in edges[n] ?? [] where !(oneway && e.against) { push(e.to, d + e.len) }
        }
        for k in open where best[k] <= limit { out[k] = best[k] }
        return out
    }
}

/// Binary min-heap of (distance, node); stale entries are skipped by the caller.
struct MinHeap {
    var a: [(Double, Int64)] = []
    mutating func push(_ d: Double, _ n: Int64) {
        a.append((d, n)); var i = a.count - 1
        while i > 0, a[(i - 1) / 2].0 > a[i].0 { a.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 }
    }
    mutating func pop() -> (Double, Int64)? {
        guard let top = a.first else { return nil }
        a.swapAt(0, a.count - 1); a.removeLast()
        var i = 0
        while true {
            var m = i
            for c in [2 * i + 1, 2 * i + 2] where c < a.count && a[c].0 < a[m].0 { m = c }
            if m == i { return top }
            a.swapAt(i, m); i = m
        }
    }
}
