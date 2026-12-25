// Turns OpenStreetMap elements into LifePath's map blocks with the app's own code (Core), so a downloaded map says exactly what
// the servers would have said. Run by maps/build.py, which reads the source file and writes the database.
import Core
import Foundation

#if os(Windows)
_ = _setmode(0, 0x8000); _ = _setmode(1, 0x8000)   // plain bytes, for trying it out on the PC
#endif

struct Failed: Error { var why: String }

/// One result: a line of JSON, then `n` bytes.
struct Head: Codable {
    var table: String
    var id: Int64?, x: Int?, y: Int?, partial: Bool?
    var level: Int?, name: String?, streets: Int?
    var box: [Double]?      // minLat, minLon, maxLat, maxLon
    var tiles: [[Int]]?     // of a route
    var show: Bool?         // check: list what is in it
    var n: Int?
}

func write(_ head: Head, _ data: Data = Data()) throws {
    var h = head
    h.n = data.count
    let e = JSONEncoder()
    e.outputFormatting = .sortedKeys
    try FileHandle.standardOutput.write(contentsOf: e.encode(h) + [10] + data)
}

/// Standard input in lines and counted bytes.
struct Input {
    var buffer = Data(), at = 0
    mutating func more() throws -> Bool {
        guard let d = try FileHandle.standardInput.read(upToCount: 1 << 22), !d.isEmpty else { return false }
        buffer = Data(buffer[(buffer.startIndex + at)...]) + d; at = 0
        return true
    }
    mutating func line() throws -> Data? {
        var from = 0
        while true {
            let rest = buffer[(buffer.startIndex + at)...]
            if let end = rest[(rest.startIndex + from)...].firstIndex(of: 10) {
                at = end - buffer.startIndex + 1
                return Data(rest[..<end])
            }
            from = rest.count
            guard try more() else {
                if from > 0 { throw Failed(why: "input stops in the middle of a line") }
                return nil
            }
        }
    }
    mutating func bytes(_ n: Int) throws -> Data {
        while buffer.count - at < n { guard try more() else { throw Failed(why: "input stops in the middle of a block") } }
        defer { at += n }
        return Data(buffer[(buffer.startIndex + at)..<(buffer.startIndex + at + n)])
    }
}

typealias Point = (lat: Double, lon: Double)

/// Every tile a line passes through, also between two far-apart points.
func tiles(_ line: [Point]) -> Set<Tile> {
    var out = Set(line.map { Tile(lat: $0.lat, lon: $0.lon) })
    for (a, b) in zip(line, line.dropFirst()) {
        let s = Tile(lat: a.lat, lon: a.lon), e = Tile(lat: b.lat, lon: b.lon)
        if s == e { continue }
        for x in min(s.x, e.x)...max(s.x, e.x) {
            let side = Tile(x: x, y: 0).bounds
            // Latitude where the line enters and leaves this column.
            func lat(_ lon: Double) -> Double {
                a.lon == b.lon ? a.lat : a.lat + (b.lat - a.lat) * min(1, max(0, (lon - a.lon) / (b.lon - a.lon)))
            }
            let p = s.x == e.x ? s.y : Tile(lat: lat(side.minLon), lon: a.lon).y
            let q = s.x == e.x ? e.y : Tile(lat: lat(side.maxLon), lon: a.lon).y
            for y in min(p, q)...max(p, q) { out.insert(Tile(x: x, y: y)) }
        }
    }
    return out
}

/// Input lines: one letter for what it is, then Overpass-style JSON. O: the region's outline, W: ways and stops, A: borders, R: routes.
func build() async throws {
    struct Outline: Decodable { var outer: [[[Double]]]; var holes: [[[Double]]] }
    enum Parsed: Sendable { case ways([Way], [Stop]), areas([Area]), routes([Route]) }
    var input = Input(), region: Area?
    var ways: [Way] = [], stops: [Stop] = [], areas: [Area] = [], routes: [Route] = []
    var open = true
    while open {
        // A few chunks at a time, side by side, kept in order.
        var chunk: [Data] = []
        while chunk.count < 8 {
            guard let l = try input.line() else { open = false; break }
            if l.first == UInt8(ascii: "O") {
                let o = try JSONDecoder().decode(Outline.self, from: Data(l.dropFirst()))
                func rings(_ r: [[[Double]]]) -> [[Point]] { r.map { $0.map { ($0[0], $0[1]) } } }
                region = Area(id: 0, level: 0, name: "", rings: rings(o.outer), holes: rings(o.holes))
            } else { chunk.append(l) }
        }
        let parsed = try await withThrowingTaskGroup(of: (Int, Parsed).self) { group in
            for (i, l) in chunk.enumerated() {
                group.addTask {
                    let json = Data(l.dropFirst())
                    switch l.first {
                    case UInt8(ascii: "W"): let p = try OSM.parse(json); return (i, .ways(p.ways, p.stops))
                    case UInt8(ascii: "A"): return (i, .areas(try OSM.parseAreas(json).areas))
                    case UInt8(ascii: "R"): return (i, .routes(try OSM.parseRoutes(json).routes))
                    default: throw Failed(why: "unknown input line")
                    }
                }
            }
            return try await group.reduce(into: [(Int, Parsed)]()) { $0.append($1) }.sorted { $0.0 < $1.0 }.map(\.1)
        }
        for p in parsed {
            switch p {
            case .ways(let w, let s): ways += w; stops += s
            case .areas(let a): areas += a
            case .routes(let r): routes += r
            }
        }
    }
    guard let region else { throw Failed(why: "no outline") }
    ways.sort { $0.id < $1.id }

    // Which tiles the region holds: all it touches, and those its edge passes through are partial.
    var edge = Set<Tile>()
    for ring in region.rings + region.holes { edge.formUnion(tiles(ring)) }
    var inside: [Tile: (ways: [Int], stops: [Int])] = [:]
    let low = Tile(lat: region.bounds.minLat, lon: region.bounds.minLon), high = Tile(lat: region.bounds.maxLat, lon: region.bounds.maxLon)
    var box = [Double.infinity, .infinity, -.infinity, -.infinity]
    for x in low.x...high.x { for y in low.y...high.y {
        let t = Tile(x: x, y: y), b = t.bounds
        if edge.contains(t) { inside[t] = ([], []); continue }
        guard region.contains(lat: (b.minLat + b.maxLat) / 2, lon: (b.minLon + b.maxLon) / 2) else { continue }
        inside[t] = ([], [])
        box = [min(box[0], b.minLat), min(box[1], b.minLon), max(box[2], b.maxLat), max(box[3], b.maxLon)]
    } }
    for (i, w) in ways.enumerated() { for t in tiles(w.coords) { inside[t]?.ways.append(i) } }
    for (i, s) in stops.enumerated() { inside[Tile(lat: s.lat, lon: s.lon)]?.stops.append(i) }
    try write(Head(table: "region", box: box))
    for (t, has) in inside.sorted(by: { ($0.key.x, $0.key.y) < ($1.key.x, $1.key.y) }) {
        try write(Head(table: "tile", x: t.x, y: t.y, partial: edge.contains(t)),
                  MapPack.encode(ways: has.ways.map { ways[$0] }, stops: has.stops.map { stops[$0] }))
    }
    inside = [:]
    for r in routes.sorted(by: { $0.id < $1.id }) {
        let near = tiles(r.path).union(r.stops.map { Tile(lat: $0.lat, lon: $0.lon) })
        try write(Head(table: "route", id: r.id, tiles: near.map { [$0.x, $0.y] }.sorted { ($0[0], $0[1]) < ($1[0], $1[1]) }), MapPack.encode(r))
    }

    // Streets per border, by the app's own count (`Coverage.progress`), a square of about 15 km at a time: every street whole, with
    // every border near it.
    let streets = ways.filter(\.countable)
    ways = []
    var squares: [Tile: [Way]] = [:]
    for (i, root) in Coverage.groups(streets).enumerated() {
        let t = Tile(lat: streets[root].coords[0].lat, lon: streets[root].coords[0].lon)
        squares[Tile(x: t.x / 8, y: t.y / 8), default: []].append(streets[i])
    }
    let borders = areas
    let totals = await withTaskGroup(of: [AreaProgress].self) { group in
        for part in squares.values {
            group.addTask {
                let lat = part.flatMap { $0.coords.map(\.lat) }, lon = part.flatMap { $0.coords.map(\.lon) }
                let s = lat.min()!, n = lat.max()!, w = lon.min()!, e = lon.max()!
                let near = borders.filter { $0.bounds.maxLat >= s && $0.bounds.minLat <= n && $0.bounds.maxLon >= w && $0.bounds.minLon <= e }
                return Coverage.progress(ways: part, hits: [], areas: near, bike: false).areas
            }
        }
        var sum: [Int64: Int] = [:]
        for await p in group { for a in p { sum[a.areaId, default: 0] += a.total } }
        return sum
    }
    for a in areas.sorted(by: { $0.id < $1.id }) {
        // Streets past the region's edge are not in the source: no total then.
        let whole = a.rings.joined().allSatisfy { region.contains(lat: $0.lat, lon: $0.lon) }
        let b = a.bounds
        try write(Head(table: "area", id: a.id, level: a.level, name: a.name, streets: whole ? totals[a.id] ?? 0 : nil,
                       box: [b.minLat, b.minLon, b.maxLat, b.maxLon]), MapPack.encode(a))
    }
}

/// Every block of a finished file reads back and gives the same bytes again; prints what is in it, with the ways of the tiles to `show`.
func check() throws {
    struct Shown: Encodable { var x: Int, y: Int, ways: [Int64], within: [Int64], stops: [Int64] }
    struct Found: Encodable { var counts: [String: Int]; var shown: [Shown] }
    var input = Input(), ids = Set<Int64>(), stops = Set<Int64>(), found = Found(counts: [:], shown: [])
    while let l = try input.line() {
        let h = try JSONDecoder().decode(Head.self, from: l), data = try input.bytes(h.n ?? 0)
        func same(_ again: Data) throws { if again != data { throw Failed(why: "block changes when read and written: \(h)") } }
        found.counts[h.table, default: 0] += 1
        switch h.table {
        case "tile":
            let t = try MapPack.decodeTile(data), x = h.x ?? 0, y = h.y ?? 0, b = Tile(x: x, y: y).bounds
            try same(MapPack.encode(ways: t.ways, stops: t.stops))
            for w in t.ways where ids.insert(w.id).inserted {
                found.counts["\(w.kind)", default: 0] += 1
                if w.countable { found.counts["countable", default: 0] += 1 }
            }
            stops.formUnion(t.stops.map(\.id))
            if h.show == true {
                let e = 1e-6   // rounding may carry a point on the edge over it
                let within = t.ways.filter { $0.coords.contains { $0.lat > b.minLat + e && $0.lat < b.maxLat - e && $0.lon > b.minLon + e && $0.lon < b.maxLon - e } }
                found.shown.append(Shown(x: x, y: y, ways: t.ways.map(\.id), within: within.map(\.id), stops: t.stops.map(\.id)))
            }
        case "route":
            let r = try MapPack.decodeRoute(data)
            try same(MapPack.encode(r))
            guard r.id == h.id else { throw Failed(why: "route under a wrong number") }
            found.counts["route \(r.mode)", default: 0] += 1
        case "area":
            let a = try MapPack.decodeArea(data)
            try same(MapPack.encode(a))
            guard a.id == h.id, a.level == h.level, a.name == h.name else { throw Failed(why: "border under a wrong number") }
            found.counts["area \(a.level)", default: 0] += 1
        default: throw Failed(why: "unknown block")
        }
    }
    found.counts["ways"] = ids.count; found.counts["stops"] = stops.count
    print(String(decoding: try JSONEncoder().encode(found), as: UTF8.self))
}

switch CommandLine.arguments.dropFirst().first {
case "queries":   // what the app asks the servers for: build.py picks by the same words
    print(OSM.query(minLat: 0, minLon: 0, maxLat: 0, maxLon: 0))
    print(OSM.areaIndexQuery(minLat: 0, minLon: 0, maxLat: 0, maxLon: 0))
    print(OSM.rideRoutesQuery(from: (0, 0), to: (0, 0)))
case "build": try await build()
case "check": try check()
default: throw Failed(why: "usage: pack queries | build | check")
}
