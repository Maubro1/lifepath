import XCTest
import GRDB
import Core
@testable import Diary

/// With a small made-up map near Vienna.
final class MapFileTests: XCTestCase {
    private func tempPath() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("map-\(UUID().uuidString).sqlite").path
    }
    private func way(_ id: Int64, name: String? = nil, lat: Double = 48.2, nodes: [Int64]? = nil) -> Way {
        Way(id: id, kind: .foot, name: name, oneway: false, nodes: nodes ?? [id * 10, id * 10 + 1], coords: [(lat, 16.3), (lat + 0.5, 16.301)])
    }
    private func packed(_ d: Data) throws -> Data { try (d as NSData).compressed(using: .zlib) as Data }

    private let whole = Tile(lat: 48.2, lon: 16.3), edge = Tile(x: 600, y: 2678), empty = Tile(x: 601, y: 2678)
    private var line: Route {
        Route(id: 5, mode: .tram, stops: [Route.Stop(id: 1, lat: 48.2, lon: 16.3), Route.Stop(id: 2, lat: 48.2, lon: 16.302)], path: [(48.2, 16.3), (48.2, 16.302)])
    }
    private var town: Area {
        Area(id: 9, level: 8, name: "Vienna", rings: [[(48, 16), (48, 17), (49, 17), (49, 16), (48, 16)]], holes: [])
    }

    private func makeMap(format: String = "1", tileData: Data? = nil) throws -> String {
        let path = tempPath()
        let tile = try tileData ?? packed(MapPack.encode(ways: [way(1, name: "Lane")], stops: [Stop(id: 3, kind: .tram, lat: 48.2, lon: 16.3)]))
        let route = try packed(MapPack.encode(line)), area = try packed(MapPack.encode(town))
        try DatabaseQueue(path: path).write { db in
            try db.execute(sql: """
                CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
                CREATE TABLE tile(x INTEGER, y INTEGER, partial INTEGER NOT NULL, data BLOB, PRIMARY KEY(x,y)) WITHOUT ROWID;
                CREATE TABLE route(id INTEGER PRIMARY KEY, data BLOB);
                CREATE TABLE routeTile(x INTEGER, y INTEGER, route INTEGER, PRIMARY KEY(x,y,route)) WITHOUT ROWID;
                CREATE TABLE area(id INTEGER PRIMARY KEY, level INTEGER, name TEXT, streets INTEGER, minLat REAL, minLon REAL, maxLat REAL, maxLon REAL, data BLOB);
                INSERT INTO meta VALUES ('region', 'at'), ('date', '2026-01-05');
                """)
            try db.execute(sql: "INSERT INTO meta VALUES ('format', ?)", arguments: [format])
            try db.execute(sql: "INSERT INTO tile VALUES (?,?,0,?), (?,?,1,?), (?,?,0,NULL)",
                           arguments: [self.whole.x, self.whole.y, tile, self.edge.x, self.edge.y, tile, self.empty.x, self.empty.y])
            try db.execute(sql: "INSERT INTO route VALUES (5, ?)", arguments: [route])
            try db.execute(sql: "INSERT INTO routeTile VALUES (?,?,5)", arguments: [self.whole.x, self.whole.y])
            try db.execute(sql: "INSERT INTO area VALUES (9, 8, 'Vienna', NULL, 48, 16, 49, 17, ?)", arguments: [area])
        }
        return path
    }

    func testReadsWholeTilesOnly() throws {
        let map = try MapFile(path: makeMap())
        XCTAssertEqual(map.region, "at"); XCTAssertEqual(map.date, "2026-01-05")
        XCTAssertNoThrow(try map.check())
        XCTAssertEqual(try map.tile(whole)?.ways, [way(1, name: "Lane")])
        XCTAssertEqual(try map.tile(whole)?.stops.map(\.id), [3])
        XCTAssertEqual(try map.tile(empty)?.ways, [])                 // land without streets is known, not missing
        XCTAssertNil(try map.tile(edge))                              // cut by the region's edge: ask the servers
        XCTAssertNil(try map.tile(Tile(x: 0, y: 0)))
        XCTAssertEqual(try map.areas(whole), [town])
        XCTAssertEqual(try map.areaNames(minLat: 48.5, maxLat: 48.6, minLon: 16.5, maxLon: 16.6).map(\.name), ["Vienna"])
        XCTAssertTrue(try map.areaNames(minLat: 50, maxLat: 51, minLon: 16, maxLon: 17).isEmpty)
        XCTAssertNil(try map.areas(edge))
    }

    func testRoutesServeBothEnds() throws {
        let map = try MapFile(path: makeMap())
        XCTAssertEqual(try map.routes(from: (48.2, 16.3), to: (48.2, 16.302)), [line])
        XCTAssertEqual(try map.routes(from: (48.2, 16.3), to: (48.2037, 16.302)), [])   // 411 m from the line
        XCTAssertNil(try map.routes(from: (48.2, 16.3), to: (10, 10)))                  // an end outside the region
    }

    func testDamagedAndForeignFilesAreRefused() throws {
        XCTAssertThrowsError(try MapFile(path: makeMap(tileData: Data([1, 2, 3]))).check())
        XCTAssertThrowsError(try MapFile(path: makeMap(format: "2")))
        let junk = tempPath()
        try Data("not a map".utf8).write(to: URL(fileURLWithPath: junk))
        XCTAssertThrowsError(try MapFile(path: junk))
        XCTAssertThrowsError(try MapFile(path: tempPath()))   // no file
    }

    func testStoredWayInUseKeepsItsShape() throws {
        let diary = try Diary(path: tempPath()), t = Date(timeIntervalSince1970: 100)
        let precise = Way(id: 4, kind: .foot, name: nil, oneway: false, nodes: [40, 41], coords: [(48.2000001, 16.3000004), (48.7000001, 16.3010004)])
        try diary.saveTile(whole, ways: [way(1), way(2), way(3), precise], stops: [], version: 1)
        let stretch = MatchedStretch(seq: 0, wayId: 1, fromM: 0, toM: 20, confidence: 1, start: t, end: t + 60)
        try diary.saveMatches(tripStart: t, [stretch], modes: [], hits: [SegmentHit(wayId: 2, seg: 0, bike: false)])
        // The next tile brings the same ways in other shapes, and one only rounded.
        try diary.saveTile(empty, ways: [way(1, name: "New", lat: 48.3), way(2, lat: 48.3), way(3, lat: 48.3), way(4)], stops: [], version: 1)
        let got = try diary.ways(ids: [1, 2, 3, 4])
        XCTAssertEqual(got.map { $0.coords[0].lat }, [48.2, 48.2, 48.3, 48.2000001])   // matched, walked, unused, same shape
        XCTAssertEqual(got[0].name, "New")
    }

    func testStoredRouteInUseKeepsItsTrack() throws {
        let diary = try Diary(path: tempPath()), t = Date(timeIntervalSince1970: 100)
        var moved = line
        moved.path = [(48.2, 16.3), (48.21, 16.301), (48.2, 16.302)]
        try diary.saveRoutes([line], tile: nil)
        try diary.saveMatches(tripStart: t, [MatchedStretch(seq: 0, wayId: -5, fromM: 0, toM: 20, confidence: 1, start: t, end: t + 60)], modes: [])
        try diary.saveRoutes([moved], tile: nil)
        XCTAssertEqual(try diary.routes(ids: [5]), [line])
        try diary.saveMatches(tripStart: t, [], modes: [])
        try diary.saveRoutes([moved], tile: nil)
        XCTAssertEqual(try diary.routes(ids: [5]), [moved])
    }

    func testCountableWaysKeepOneNameTogether() throws {
        let diary = try Diary(path: tempPath())
        let names: [String?] = ["B", nil, "A", "B", nil, "A", "B", "C"]
        try diary.saveTile(whole, ways: names.enumerated().map { (i, n) -> Way in way(Int64(i + 1), name: n) }, stops: [], version: 1)
        var batches: [[Int64]] = []
        try diary.countableWays(batch: 1) { batches.append($0.map(\.id)) }
        XCTAssertEqual(batches, [[2], [5], [3, 6], [1, 4, 7], [8]])
        batches = []
        try Diary(path: tempPath()).countableWays { batches.append($0.map(\.id)) }
        XCTAssertTrue(batches.isEmpty)
    }

    func testMapArrivedLetsRidesAskAgain() throws {
        let diary = try Diary(path: tempPath())
        for (k, v) in [("ride 1,2,3,4", "1"), ("streetsRetryAt", "9"), ("streetsBackoff", "60"), ("linkFrom", "500"), ("matcherVersion", "x")] { try diary.setMeta(k, v) }
        try diary.mapArrived()
        for k in ["ride 1,2,3,4", "streetsRetryAt", "streetsBackoff"] { XCTAssertNil(try diary.meta(k)) }
        XCTAssertEqual(try diary.meta("linkFrom"), "0")
        XCTAssertEqual(try diary.meta("matcherVersion"), "x")
    }

    func testRestoredTripsLookInThisPhonesMaps() throws {
        let path = tempPath()
        let old = try Diary(path: path)
        try old.setMeta("mapFiles", "at 2026-01-05")
        let diary = try Diary(path: tempPath())
        try diary.setMeta("mapFiles", "at 2026-01-05")
        _ = try diary.merge(backupAt: path)
        XCTAssertNil(try diary.meta("mapFiles"))
    }

    func testHasTripsInBox() throws {
        let diary = try Diary(path: tempPath()), t = Date(timeIntervalSince1970: 100)
        try diary.saveTripLines([TripLine(start: t, end: t + 60, minLat: 48.2, maxLat: 48.3, minLon: 16.3, maxLon: 16.4, distance: 1, coords: [])], replacingFrom: .distantPast)
        XCTAssertTrue(try diary.hasTrips(minLat: 48.25, maxLat: 50, minLon: 16, maxLon: 17))
        XCTAssertFalse(try diary.hasTrips(minLat: 40, maxLat: 41, minLon: 16, maxLon: 17))
    }
}
