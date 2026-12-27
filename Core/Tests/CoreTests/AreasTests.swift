import XCTest
@testable import Core

final class AreasTests: XCTestCase {
    typealias C = (lat: Double, lon: Double)

    func square(_ lat: Double, _ lon: Double, _ size: Double) -> [C] {
        [(lat, lon), (lat, lon + size), (lat + size, lon + size), (lat + size, lon), (lat, lon)]
    }

    func area(_ id: Int64, _ level: Int, _ ring: [C], holes: [[C]] = []) -> Area {
        Area(id: id, level: level, name: "a\(id)", rings: [ring], holes: holes)
    }

    func testAssembleOutOfOrderReversedWays() {
        // A 1x1 square cut into four ways; two reversed, order shuffled.
        let a: [C] = [(0, 0), (0, 1)], b: [C] = [(0, 1), (1, 1)], c: [C] = [(1, 1), (1, 0)], d: [C] = [(1, 0), (0, 0)]
        let r = Areas.assemble([("outer", c), ("outer", Array(a.reversed())), ("outer", d), ("outer", Array(b.reversed()))])
        XCTAssertEqual(r.outer.count, 1)
        XCTAssertEqual(r.outer[0].count, 5)
        XCTAssertTrue(r.outer[0].first! == r.outer[0].last!)
        XCTAssertTrue(r.inner.isEmpty)
    }

    func testUnclosedChainDropped() {
        let r = Areas.assemble([("outer", [(0, 0), (0, 1)]), ("outer", [(0, 1), (1, 1)])])
        XCTAssertTrue(r.outer.isEmpty)
    }

    func testHoleExcluded() {
        let a = area(1, 8, square(0, 0, 10), holes: [square(4, 4, 2)])
        XCTAssertTrue(a.contains(lat: 1, lon: 1))
        XCTAssertFalse(a.contains(lat: 5, lon: 5))
        XCTAssertFalse(a.contains(lat: 11, lon: 1))
    }

    func testLocatePicksSmallest() {
        let city = area(1, 8, square(0, 0, 10)), big = area(2, 10, square(1, 1, 6)), small = area(3, 12, square(2, 2, 2))
        let r = Areas.locate(lat: 3, lon: 3, in: [big, small, city])
        XCTAssertEqual(r.city?.id, 1)
        XCTAssertEqual(r.neighbourhood?.id, 3)
        XCTAssertEqual(Areas.locate(lat: 6, lon: 6, in: [big, small, city]).neighbourhood?.id, 2)
    }

    func testNoNeighbourhoodFallsBackToCity() {
        let city = area(1, 8, square(0, 0, 10))
        let r = Areas.locate(lat: 3, lon: 3, in: [city])
        XCTAssertEqual(r.city?.id, 1)
        XCTAssertEqual(r.neighbourhood?.id, 1)
        XCTAssertNil(Areas.locate(lat: 30, lon: 3, in: [city]).city)
    }

    func testNeighbourhoodOutsideCityIgnored() {
        // A neighbourhood of the next town that overlaps the point's city edge is not this city's.
        let city = area(1, 8, square(0, 0, 10)), other = area(2, 10, square(9, 9, 5))
        XCTAssertEqual(Areas.locate(lat: 9.5, lon: 9.5, in: [city, other]).neighbourhood?.id, 1)
    }

    func testParseIndexAndGeometry() throws {
        let index = """
        {"elements":[
          {"type":"relation","id":10,"tags":{"boundary":"administrative","admin_level":"8","name":"Utrecht"}},
          {"type":"relation","id":11,"tags":{"boundary":"place","place":"quarter","name":"Oost"}},
          {"type":"way","id":7,"tags":{"place":"neighbourhood","name":"Uithof"},
           "geometry":[{"lat":0,"lon":0},{"lat":0,"lon":1},{"lat":1,"lon":1},{"lat":0,"lon":0}]}
        ]}
        """
        let r = try OSM.parseAreas(Data(index.utf8))
        XCTAssertEqual(Set(r.missing.keys), [10, 11])
        XCTAssertEqual(r.areas.map(\.id), [-7])
        XCTAssertEqual(r.areas.first?.level, 12)
        XCTAssertEqual(r.areas.first?.name, "Uithof")

        let geom = """
        {"elements":[{"type":"relation","id":10,"tags":{"boundary":"administrative","admin_level":"8","name":"Utrecht"},
          "members":[
            {"type":"way","role":"outer","geometry":[{"lat":0,"lon":0},{"lat":0,"lon":2},{"lat":2,"lon":2}]},
            {"type":"way","role":"outer","geometry":[{"lat":2,"lon":2},{"lat":2,"lon":0},{"lat":0,"lon":0}]},
            {"type":"node","role":"admin_centre","lat":1,"lon":1}]}]}
        """
        let g = try OSM.parseAreas(Data(geom.utf8))
        XCTAssertTrue(g.missing.isEmpty)
        XCTAssertEqual(g.areas.count, 1)
        XCTAssertEqual(g.areas[0].level, 8)
        XCTAssertEqual(g.areas[0].name, "Utrecht")
        XCTAssertTrue(g.areas[0].contains(lat: 1, lon: 1))
        XCTAssertTrue(OSM.areaGeometryQuery(ids: [10, 11]).hasSuffix("rel(id:10,11);out geom;"))
        XCTAssertTrue(OSM.areaIndexQuery(minLat: 52, minLon: 5, maxLat: 52.1, maxLon: 5.1).contains("(52.0,5.0,52.1,5.1)"))
    }

    /// The city is the finest border that holds its point and has its name, at whatever level its country draws it.
    func testCityByItsPoint() throws {
        typealias Border = (id: Int64, level: Int, name: String, size: Double)
        func levels(_ borders: [Border], _ points: [(kind: String, name: String, at: Double)]) throws -> [Int64: Int] {
            let b = borders.map { "{\"type\":\"relation\",\"id\":\($0.id),\"bounds\":{\"minlat\":0,\"minlon\":0,\"maxlat\":\($0.size),\"maxlon\":\($0.size)},\"tags\":{\"boundary\":\"administrative\",\"admin_level\":\"\($0.level)\",\"name\":\"\($0.name)\"}}" }
            let p = points.map { "{\"type\":\"node\",\"id\":1,\"lat\":\($0.at),\"lon\":\($0.at),\"tags\":{\"place\":\"\($0.kind)\",\"name\":\"\($0.name)\"}}" }
            return try OSM.parseAreas(Data("{\"elements\":[\((b + p).joined(separator: ","))]}".utf8)).missing.mapValues(\.level)
        }
        // A province with the city's name is not the city.
        XCTAssertEqual(try levels([(4, 4, "Utrecht", 9), (8, 8, "Utrecht", 5), (10, 10, "Utrecht", 3)], [("city", "Utrecht", 1)]), [8: 8, 10: 10])
        XCTAssertEqual(try levels([(4, 4, "England", 90), (5, 5, "Greater London", 9), (8, 8, "City of Westminster", 2)], [("city", "London", 1)]), [5: 7, 8: 8])
        // In the City of London, which does not hold London's point.
        XCTAssertEqual(try levels([(5, 5, "Greater London", 9), (6, 6, "City of London", 1)], [("city", "London", 2)]), [5: 7, 6: 8])
        XCTAssertEqual(try levels([(4, 4, "陕西省", 90), (5, 5, "西安市", 9), (6, 6, "莲湖区", 3), (8, 8, "北院门街道", 1)], [("city", "西安", 1)]), [5: 7, 6: 8, 8: 8])
        XCTAssertEqual(try levels([(4, 4, "Île-de-France", 90), (8, 8, "Sao Paulo", 5)], [("city", "São Paulo", 1)]), [8: 8])
        XCTAssertEqual(try levels([(2, 2, "Singapore", 9), (6, 6, "Downtown Core", 1)], [("city", "Singapore", 1)]), [2: 7, 6: 8])
        // A county is not the town in its name, and a village has its municipality.
        XCTAssertEqual(try levels([(4, 4, "New York", 90), (6, 6, "Essex County", 9), (8, 8, "Keene", 2)], [("town", "Essex", 1)]), [8: 8])
    }

    /// Westerkwartier, beside Groningen: the tile does not hold the city's own border, only the province with its name.
    func testCityBesideTheTile() throws {
        func border(_ id: Int, _ level: Int, _ name: String, _ from: Double, _ to: Double) -> String {
            "{\"type\":\"relation\",\"id\":\(id),\"bounds\":{\"minlat\":\(from),\"minlon\":\(from),\"maxlat\":\(to),\"maxlon\":\(to)},\"tags\":{\"boundary\":\"administrative\",\"admin_level\":\"\(level)\",\"name\":\"\(name)\"}}"
        }
        func doc(_ e: String...) -> Data { Data("{\"elements\":[\(e.joined(separator: ","))]}".utf8) }
        let point = "{\"type\":\"node\",\"id\":1,\"lat\":1,\"lon\":1,\"tags\":{\"place\":\"city\",\"name\":\"Groningen\"}}"
        let tile = doc(border(4, 4, "Groningen", 0, 9), border(8, 8, "Westerkwartier", 3, 4), point)
        let first = try OSM.parseAreas(tile)
        XCTAssertEqual(first.doubts.map(\.lat), [1])
        let count = "{\"type\":\"count\",\"id\":0}"
        let r = try OSM.parseAreas(tile, holding: doc(border(4, 4, "Groningen", 0, 9), border(9, 8, "Groningen", 0, 2), count))
        XCTAssertEqual(r.missing.mapValues(\.level), [8: 8])
        // The box of a borough with the city's name in its own holds the city's point, the borough does not.
        let london = "{\"type\":\"node\",\"id\":1,\"lat\":1,\"lon\":1,\"tags\":{\"place\":\"city\",\"name\":\"London\"}}"
        let greater = border(5, 5, "Greater London", 0, 9), all = doc(greater, border(8, 8, "London Borough of Lambeth", 0, 2), london)
        XCTAssertEqual(try OSM.parseAreas(all).doubts.count, 1)
        XCTAssertEqual(try OSM.parseAreas(all, holding: doc(greater, count)).missing.mapValues(\.level), [5: 7, 8: 8])
    }

    func testDutchDistricts() throws {
        func box(_ id: Int64, _ level: Int, _ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Area {
            Area(id: id, level: level, name: "\(id)", rings: [[(a, b), (a, d), (c, d), (c, b), (a, b)]], holes: [])
        }
        let city = box(1, 8, 52.0, 5.0, 52.1, 5.1), same = box(2, 10, 52.0, 5.0, 52.1, 5.099)   // the town drawn once more
        XCTAssertTrue(Areas.districts(of: city, in: [city, same]).isEmpty)
        XCTAssertTrue(Areas.lacksDistricts(city, in: [city, same], total: [1: 10, 2: 10]))
        func feature(_ code: String, _ name: String, _ x: Double, water: String = "NEE") -> String {
            "{\"properties\":{\"wijkcode\":\"\(code)\",\"wijknaam\":\"\(name)\",\"water\":\"\(water)\"},\"geometry\":{\"type\":\"MultiPolygon\",\"coordinates\":[[[[\(x),51.999],[\(x + 0.04),51.999],[\(x + 0.04),52.1],[\(x),52.1],[\(x),51.999]]]]}}"
        }
        let answer = [feature("WK000101", "Wijk 01 Binnenstad", 5), feature("WK0001AB", "Oost", 5.045), feature("WK000200", "Wijk 02 Elders", 5.1),
                      feature("WK000109", "Wijk 09", 5), feature("WK000199", "Water", 5, water: "JA")]
        let found = try DutchDistricts.parse(Data("{\"features\":[\(answer.joined(separator: ","))]}".utf8), city: city), all = [city, same] + found
        XCTAssertEqual(found.map(\.name), ["Binnenstad", "Oost"])
        XCTAssertEqual(Set(Areas.districts(of: city, in: all).map(\.name)), ["Binnenstad", "Oost"])
        XCTAssertFalse(Areas.lacksDistricts(city, in: all, total: [1: 10, 2: 10, found[0].id: 5, found[1].id: 4]))
        XCTAssertEqual(Areas.locate(lat: 52.05, lon: 5.01, in: all).neighbourhood?.name, "Binnenstad")   // drawn a little over the city's border
        XCTAssertNotNil(DutchDistricts.url(city, finer: false))
        XCTAssertNil(DutchDistricts.url(box(3, 8, 48.8, 2.2, 48.9, 2.4), finer: false))
    }

    func testDistricts() {
        func box(_ id: Int64, _ level: Int, _ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Area {
            Area(id: id, level: level, name: "\(id)", rings: [[(a, b), (a, d), (c, d), (c, b), (a, b)]], holes: [])
        }
        // A municipality with a town and a village; the town has two districts, one with a neighbourhood.
        let dutch = [box(1, 8, 0, 0, 10, 10), box(2, 10, 0, 0, 10, 7), box(3, 10, 0, 7, 10, 10), box(4, 12, 0, 0, 5, 7), box(5, 12, 5, 0, 10, 7), box(6, 12, 1, 1, 2, 2), box(7, 8, 0, 10, 10, 20)]
        XCTAssertEqual(Areas.districts(of: dutch[0], in: dutch).map(\.id), [3, 4, 5])
        XCTAssertEqual(Areas.cities(in: dutch).map(\.id), [1, 7])
        // The smallest parts, through every layer between; a district with one part, or none, has nothing to open.
        let deep = dutch + [box(8, 12, 1, 1, 1.5, 2), box(9, 12, 1.5, 1, 2, 2), box(10, 12, 3, 1, 4, 2)]
        XCTAssertEqual(Areas.neighbourhoods(of: deep[3], in: deep).map(\.id), [8, 9, 10])
        XCTAssertTrue(Areas.neighbourhoods(of: dutch[3], in: dutch).isEmpty)
        // A town that is the only district, though small beside its harbour, makes way for its own.
        let port = [box(1, 8, 0, 0, 10, 10), box(2, 10, 0, 0, 4, 10), box(3, 12, 0, 0, 4, 5), box(4, 12, 0, 5, 4, 10)]
        XCTAssertEqual(Areas.districts(of: port[0], in: port).map(\.id), [3, 4])
        // Two equal towns stay; London has its boroughs, the one beside it is a city.
        let london = [box(1, 7, 0, 0, 10, 10), box(2, 7, 0, 0, 10, 5), box(3, 8, 0, 5, 10, 10), box(4, 10, 0, 0, 1, 1), box(5, 8, 0, 10, 10, 20)]
        XCTAssertEqual(Areas.districts(of: london[0], in: london).map(\.id), [2, 3])
        XCTAssertEqual(Areas.cities(in: london).map(\.id), [1, 5])
        XCTAssertEqual(Areas.locate(lat: 0.5, lon: 0.5, in: london).parts.map(\.id), [4, 2])
        XCTAssertEqual(Areas.locate(lat: 0.5, lon: 0.5, in: london).city?.id, 1)
        // A horseshoe: its middle lies in it.
        let u = Area(id: 9, level: 9, name: "u", rings: [[(0, 0), (0, 9), (9, 9), (9, 6), (3, 6), (3, 3), (9, 3), (9, 0), (0, 0)]], holes: [])
        XCTAssertTrue(u.contains(lat: u.middle.lat, lon: u.middle.lon))
    }
}
