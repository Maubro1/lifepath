import Core
import Foundation
import GRDB

/// A downloaded map of one region (made by maps/ on GitHub), only ever read. The diary keeps its own copy of the tiles your trips need, so
/// deleting or replacing this file never changes a trip.
public final class MapFile: Sendable {
    public let region: String, date: String
    private let queue: DatabaseQueue

    public init(path: String) throws {
        var c = Configuration()
        c.readonly = true
        queue = try DatabaseQueue(path: path, configuration: c)
        let meta = try queue.read { db in
            Dictionary(try Row.fetchAll(db, sql: "SELECT key, value FROM meta").map { r -> (String, String) in (r["key"], r["value"]) },
                       uniquingKeysWith: { a, _ in a })
        }
        guard meta["format"] == String(MapPack.format), let region = meta["region"], let date = meta["date"] else { throw CocoaError(.fileReadCorruptFile) }
        self.region = region; self.date = date
    }

    /// Reads tiles from all over the region; throws when one is damaged or there are none.
    public func check() throws {
        let tiles = try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT x, y FROM tile WHERE partial = 0").map { Tile(x: $0["x"], y: $0["y"]) }
        }
        guard !tiles.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        for i in stride(from: 0, to: tiles.count, by: max(1, tiles.count / 20)) { _ = try tile(tiles[i]) }
    }

    /// Everything on a tile; nil outside the region and where its edge cuts the tile.
    public func tile(_ t: Tile) throws -> (ways: [Way], stops: [Stop])? {
        let row = try queue.read { db in
            try Row.fetchOne(db, sql: "SELECT data FROM tile WHERE x = ? AND y = ? AND partial = 0", arguments: [t.x, t.y])
        }
        guard let row else { return nil }
        let packed: Data? = row["data"]
        guard let data = packed else { return ([], []) }
        return try MapPack.decodeTile(Self.inflate(data))
    }

    /// The borders touching a tile; nil where the file does not hold the whole tile.
    public func areas(_ t: Tile) throws -> [Area]? {
        let b = t.bounds
        return try queue.read { db in
            guard try Self.complete(db, t) else { return nil }
            return try Data.fetchAll(db, sql: "SELECT data FROM area WHERE maxLat >= ? AND minLat <= ? AND maxLon >= ? AND minLon <= ? ORDER BY id",
                                     arguments: [b.minLat, b.maxLat, b.minLon, b.maxLon]).map { try MapPack.decodeArea(Self.inflate($0)) }
        }
    }

    /// The areas touching a box, without reading their shapes.
    public func areaNames(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) throws -> [AreaName] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, level, name, minLat, maxLat, minLon, maxLon FROM area WHERE maxLat >= ? AND minLat <= ? AND maxLon >= ? AND minLon <= ? ORDER BY id",
                             arguments: [minLat, maxLat, minLon, maxLon]).map {
                AreaName(id: $0["id"], level: $0["level"], name: $0["name"], minLat: $0["minLat"], maxLat: $0["maxLat"], minLon: $0["minLon"], maxLon: $0["maxLon"])
            }
        }
    }

    /// Where the name of a city goes (`CityCentre`); nil when it isn't in this file.
    public func centre(of id: Int64) throws -> (lat: Double, lon: Double)? {
        guard let data = try queue.read({ db in try Data.fetchOne(db, sql: "SELECT data FROM area WHERE id = ?", arguments: [id]) }) else { return nil }
        let city = try MapPack.decodeArea(Self.inflate(data)), b = city.bounds
        let a = Tile(lat: b.minLat, lon: b.minLon), z = Tile(lat: b.maxLat, lon: b.maxLon)
        // How many bytes a tile takes says how much lies on it, without reading it.
        let weights: [Tile: Double] = try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT x, y, length(data) AS n FROM tile WHERE partial = 0 AND x BETWEEN ? AND ? AND y BETWEEN ? AND ?", arguments: [a.x - 1, z.x + 1, a.y - 1, z.y + 1])
                .reduce(into: [Tile: Double]()) { out, r in
                    let n: Double? = r["n"]
                    out[Tile(x: r["x"], y: r["y"])] = n ?? 0
                }
        }
        return CityCentre.find(city, weights: weights) { t in (try? tile(t))?.ways ?? [] }
    }

    /// The public-transport routes with a stop within 400 m of both ends of a ride, as the servers are asked (`Transit` needs one within
    /// 250 m); nil when the file does not hold the whole tile of both ends.
    public func routes(from p: (lat: Double, lon: Double), to q: (lat: Double, lon: Double)) throws -> [Route]? {
        let found: [Route]? = try queue.read { db in
            guard try Self.complete(db, Tile(lat: p.lat, lon: p.lon)), try Self.complete(db, Tile(lat: q.lat, lon: q.lon)) else { return nil }
            let ids = try Self.routesNear(db, p).intersection(Self.routesNear(db, q))
            return try ids.sorted().compactMap { id in
                try Data.fetchOne(db, sql: "SELECT data FROM route WHERE id = ?", arguments: [id]).map { try MapPack.decodeRoute(Self.inflate($0)) }
            }
        }
        return found?.filter { r in
            [p, q].allSatisfy { e in r.stops.contains { Geo.distance(e.lat, e.lon, $0.lat, $0.lon) <= 400 } }
        }
    }

    private static func complete(_ db: Database, _ t: Tile) throws -> Bool {
        try Row.fetchOne(db, sql: "SELECT 1 FROM tile WHERE x = ? AND y = ? AND partial = 0", arguments: [t.x, t.y]) != nil
    }

    private static func routesNear(_ db: Database, _ p: (lat: Double, lon: Double)) throws -> Set<Int64> {
        let dLat = 400 / 111_320.0, dLon = 400 / (111_320 * cos(p.lat * .pi / 180))
        let a = Tile(lat: p.lat - dLat, lon: p.lon - dLon), b = Tile(lat: p.lat + dLat, lon: p.lon + dLon)
        return try Int64.fetchSet(db, sql: "SELECT route FROM routeTile WHERE x BETWEEN ? AND ? AND y BETWEEN ? AND ?", arguments: [a.x, b.x, a.y, b.y])
    }

    /// Raw deflate, as the file holds it.
    private static func inflate(_ data: Data) throws -> Data { try (data as NSData).decompressed(using: .zlib) as Data }
}
