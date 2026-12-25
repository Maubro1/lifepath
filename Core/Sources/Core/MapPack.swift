import Foundation

/// The bytes inside a downloadable map file: one block per tile, route and area, before compression. Written by maps/ on GitHub, read by
/// the app. Whole numbers of variable length, each value as the difference from the one before, one kind of value at a time (packs best).
/// Coordinates are rounded to 1e-6 degrees (11 cm). A block ends in a checksum, so damaged or cut-off bytes throw instead of drawing nonsense.
public enum MapPack {
    /// `meta.format` of the file and `format` of index.json; a reader refuses any other.
    public static let format = 1
    public struct Damaged: Error {}

    /// Ways and stops come back in id order, so the same map always gives the same bytes.
    public static func encode(ways: [Way], stops: [Stop]) -> Data {
        let ways = ways.sorted { $0.id < $1.id }, stops = stops.sorted { $0.id < $1.id }
        var w = Writer()
        w.strings([ways.map(\.kind.rawValue), stops.map(\.kind.rawValue), ways.map { $0.name ?? "" }].joined())
        w.count(ways.count); w.count(stops.count)
        w.deltas(ways.map(\.id))
        for way in ways { w.count(w.index[way.kind.rawValue]! << 2 | (way.oneway ? 2 : 0) | (way.countable ? 1 : 0)) }
        for way in ways { w.count(way.name.map { w.index[$0]! + 1 } ?? 0) }
        for way in ways { w.count(way.nodes.count) }
        w.deltas(ways.flatMap(\.nodes))
        w.coords(ways.flatMap(\.coords))
        w.deltas(stops.map(\.id))
        for stop in stops { w.count(w.index[stop.kind.rawValue]!) }
        w.coords(stops.map { ($0.lat, $0.lon) })
        return w.finish()
    }

    public static func decodeTile(_ data: Data) throws -> (ways: [Way], stops: [Stop]) {
        var r = try Reader(data)
        let text = try r.strings(), n = try r.count(), m = try r.count()
        let ids = try r.deltas(n)
        let flags = try r.counts(n), names = try r.counts(n), sizes = try r.counts(n)
        guard sizes.allSatisfy({ $0 >= 2 }) else { throw Damaged() }
        let total = try sum(sizes), nodes = try r.deltas(total), coords = try r.coords(total)
        var ways: [Way] = [], at = 0
        ways.reserveCapacity(n)
        for i in 0..<n {
            let end = at + sizes[i]
            guard let kind = WayKind(rawValue: try string(text, flags[i] >> 2)) else { throw Damaged() }
            let name = names[i] == 0 ? nil : try string(text, names[i] - 1)
            ways.append(Way(id: ids[i], kind: kind, name: name, oneway: flags[i] & 2 != 0, nodes: Array(nodes[at..<end]),
                            coords: Array(coords[at..<end]), countable: flags[i] & 1 != 0))
            at = end
        }
        let stopIds = try r.deltas(m), kinds = try r.counts(m), places = try r.coords(m)
        let stops = try (0..<m).map { (i: Int) throws -> Stop in
            guard let kind = StopKind(rawValue: try string(text, kinds[i])) else { throw Damaged() }
            return Stop(id: stopIds[i], kind: kind, lat: places[i].lat, lon: places[i].lon)
        }
        try r.end()
        return (ways, stops)
    }

    public static func encode(_ route: Route) -> Data {
        var w = Writer()
        w.strings([route.mode.rawValue])
        w.deltas([route.id])
        w.count(route.stops.count); w.count(route.path.count)
        w.deltas(route.stops.map(\.id))
        w.coords(route.stops.map { ($0.lat, $0.lon) })
        w.coords(route.path)
        return w.finish()
    }

    public static func decodeRoute(_ data: Data) throws -> Route {
        var r = try Reader(data)
        guard let mode = TravelMode(rawValue: try string(r.strings(), 0)) else { throw Damaged() }
        let id = try r.deltas(1)[0], n = try r.count(), m = try r.count()
        let ids = try r.deltas(n), places = try r.coords(n), path = try r.coords(m)
        try r.end()
        return Route(id: id, mode: mode, stops: (0..<n).map { Route.Stop(id: ids[$0], lat: places[$0].lat, lon: places[$0].lon) }, path: path)
    }

    public static func encode(_ area: Area) -> Data {
        var w = Writer()
        w.strings([area.name])
        w.deltas([area.id])
        w.count(area.level); w.count(area.rings.count); w.count(area.holes.count)
        for ring in area.rings + area.holes { w.count(ring.count); w.coords(ring) }
        return w.finish()
    }

    public static func decodeArea(_ data: Data) throws -> Area {
        var r = try Reader(data)
        let name = try string(r.strings(), 0), id = try r.deltas(1)[0], level = try r.count(), n = try r.count(), m = try r.count()
        try r.room(n); try r.room(m)
        func ring() throws -> [(lat: Double, lon: Double)] { try r.coords(r.count()) }
        let rings = try (0..<n).map { _ in try ring() }, holes = try (0..<m).map { _ in try ring() }
        try r.end()
        return Area(id: id, level: level, name: name, rings: rings, holes: holes)
    }

    private static func string(_ text: [String], _ i: Int) throws -> String {
        guard text.indices.contains(i) else { throw Damaged() }
        return text[i]
    }

    private static func sum(_ sizes: [Int]) throws -> Int {
        try sizes.reduce(0) { a, b in
            let (s, over) = a.addingReportingOverflow(b)
            if over { throw Damaged() }
            return s
        }
    }

    /// FNV-1a.
    private static func checksum(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        bytes.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 }
    }

    private struct Writer {
        var bytes: [UInt8] = []
        var index: [String: Int] = [:]   // place of each text in the block's list

        mutating func raw(_ value: UInt64) {
            var v = value
            while v > 127 { bytes.append(UInt8(v & 127) | 128); v >>= 7 }
            bytes.append(UInt8(v))
        }
        mutating func count(_ n: Int) { raw(UInt64(n)) }
        mutating func deltas(_ values: [Int64]) {
            var last: Int64 = 0
            for v in values {
                let d = v &- last
                raw(UInt64(bitPattern: (d << 1) ^ (d >> 63)))   // small negative numbers stay short too
                last = v
            }
        }
        mutating func coords(_ c: [(lat: Double, lon: Double)]) {
            deltas(c.map { Int64(($0.lat * 1e6).rounded()) })
            deltas(c.map { Int64(($0.lon * 1e6).rounded()) })
        }
        mutating func strings(_ all: some Sequence<String>) {
            var list: [String] = []
            for s in all where index[s] == nil { index[s] = list.count; list.append(s) }
            count(list.count)
            for s in list { count(s.utf8.count); bytes += Array(s.utf8) }
        }
        func finish() -> Data {
            let sum = MapPack.checksum(bytes[...])
            return Data(bytes + [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: sum >> $0) })
        }
    }

    private struct Reader {
        let bytes: [UInt8]
        let stop: Int
        var at = 0

        init(_ data: Data) throws {
            bytes = [UInt8](data)
            stop = bytes.count - 4
            guard stop >= 0 else { throw Damaged() }
            let sum = bytes[stop...].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            guard sum == MapPack.checksum(bytes[..<stop]) else { throw Damaged() }
        }

        mutating func raw() throws -> UInt64 {
            var v: UInt64 = 0, shift: UInt64 = 0
            while true {
                guard at < stop, shift < 64 else { throw Damaged() }
                let b = bytes[at]
                at += 1
                v |= UInt64(b & 127) << shift
                if b < 128 { return v }
                shift += 7
            }
        }
        mutating func count() throws -> Int {
            guard let n = Int(exactly: try raw()) else { throw Damaged() }
            return n
        }
        /// Every value takes at least one byte: a wrong count can't ask for more memory than the block has values.
        func room(_ n: Int) throws { guard n <= stop - at else { throw Damaged() } }
        mutating func counts(_ n: Int) throws -> [Int] {
            try room(n)
            return try (0..<n).map { _ in try count() }
        }
        mutating func deltas(_ n: Int) throws -> [Int64] {
            try room(n)
            var last: Int64 = 0
            return try (0..<n).map { _ in
                let z = try raw()
                last = last &+ (Int64(bitPattern: z >> 1) ^ -Int64(bitPattern: z & 1))
                return last
            }
        }
        mutating func coords(_ n: Int) throws -> [(lat: Double, lon: Double)] {
            let lat = try deltas(n), lon = try deltas(n)
            guard lat.allSatisfy({ (-90_000_000...90_000_000).contains($0) }),
                  lon.allSatisfy({ (-180_000_000...180_000_000).contains($0) }) else { throw Damaged() }
            return (0..<n).map { (lat: Double(lat[$0]) / 1e6, lon: Double(lon[$0]) / 1e6) }
        }
        mutating func strings() throws -> [String] {
            let n = try count()
            try room(n)
            return try (0..<n).map { _ in
                let size = try count()
                try room(size)
                defer { at += size }
                guard let s = String(validating: bytes[at..<(at + size)], as: UTF8.self) else { throw Damaged() }
                return s
            }
        }
        func end() throws { guard at == stop else { throw Damaged() } }
    }
}
