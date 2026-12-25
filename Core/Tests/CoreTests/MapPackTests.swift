import XCTest
@testable import Core

final class MapPackTests: XCTestCase {
    let ways = [
        Way(id: 900_000_000_123, kind: .cycle, name: "Ünter Straße", oneway: false, nodes: [12_000_000_001, 7, 12_000_000_001],
            coords: [(48.2, 16.37), (48.200001, 16.369999), (48.2, 16.37)]),
        Way(id: 5, kind: .road, name: nil, oneway: true, nodes: [7, 8], coords: [(48.2, 16.37), (-48.21, -16.38)], countable: false),
        Way(id: 6, kind: .ferry, name: "", oneway: false, nodes: [1, 2], coords: [(0, 0), (90, 180)], countable: false),
    ]
    let stops = [Stop(id: 40, kind: .ferry, lat: 48.21, lon: 16.4), Stop(id: 3, kind: .bus, lat: 48.2, lon: 16.3)]
    let route = Route(id: 77, mode: .tram, stops: [.init(id: 9, lat: 48.2, lon: 16.3), .init(id: 2, lat: 48.3, lon: 16.4)],
                      path: [(48.2, 16.3), (48.25, 16.31), (48.3, 16.4)])
    let area = Area(id: -31, level: 12, name: "Neubau", rings: [[(48.2, 16.3), (48.3, 16.3), (48.3, 16.4), (48.2, 16.3)]],
                    holes: [[(48.21, 16.31), (48.22, 16.31), (48.22, 16.32), (48.21, 16.31)]])

    func testRoundTrip() throws {
        let t = try MapPack.decodeTile(MapPack.encode(ways: ways, stops: stops))
        XCTAssertEqual(t.ways, ways.sorted { $0.id < $1.id })
        XCTAssertEqual(t.stops, stops.sorted { $0.id < $1.id })
        XCTAssertEqual(MapPack.encode(ways: ways, stops: stops), MapPack.encode(ways: ways.reversed(), stops: stops.reversed()))
        XCTAssertEqual(try MapPack.decodeRoute(MapPack.encode(route)), route)
        XCTAssertEqual(try MapPack.decodeArea(MapPack.encode(area)), area)
        let fine = Way(id: 1, kind: .foot, name: nil, oneway: false, nodes: [1, 2], coords: [(48.12345678, 16), (48, 16)])
        XCTAssertEqual(try MapPack.decodeTile(MapPack.encode(ways: [fine], stops: [])).ways[0].coords[0].lat, 48.123457)
    }

    func testEmptyTile() throws {
        let t = try MapPack.decodeTile(MapPack.encode(ways: [], stops: []))
        XCTAssertTrue(t.ways.isEmpty && t.stops.isEmpty)
    }

    func testDamagedBytesThrow() {
        let tile = MapPack.encode(ways: ways, stops: stops), r = MapPack.encode(route), a = MapPack.encode(area)
        for n in 0..<tile.count { XCTAssertThrowsError(try MapPack.decodeTile(tile.prefix(n))) }
        for n in 0..<r.count { XCTAssertThrowsError(try MapPack.decodeRoute(r.prefix(n))) }
        for n in 0..<a.count { XCTAssertThrowsError(try MapPack.decodeArea(a.prefix(n))) }
        for i in tile.indices { var d = tile; d[i] ^= 0x91; XCTAssertThrowsError(try MapPack.decodeTile(d)) }
        XCTAssertThrowsError(try MapPack.decodeTile(tile + [0]))
        // Wrong bytes under a right checksum must never crash either.
        var seed: UInt64 = 1
        for _ in 0..<20_000 {
            var d = [UInt8](tile.dropLast(4))
            for _ in 0..<3 { seed = seed &* 6_364_136_223_846_793_005 &+ 1; d[Int(seed >> 33) % d.count] = UInt8(truncatingIfNeeded: seed >> 40) }
            let sum = d.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
            let data = Data(d + [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: sum >> $0) })
            _ = try? MapPack.decodeTile(data); _ = try? MapPack.decodeRoute(data); _ = try? MapPack.decodeArea(data)
        }
    }
}
