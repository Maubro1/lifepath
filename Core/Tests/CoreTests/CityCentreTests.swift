import XCTest
@testable import Core

final class CityCentreTests: XCTestCase {
    /// A made-up city: a wide empty border with a town of streets every 100 m in its north-east corner.
    private let city = Area(id: 1, level: 8, name: "Town", rings: [[(10, 20), (10, 20.3), (10.18, 20.3), (10.18, 20), (10, 20)]], holes: [])
    private let town = (lat: 10.13, lon: 20.22)

    private func streets(named: Bool = true) -> [Way] {
        (-8...8).map { n in
            let lat = town.lat + Double(n) * 0.0009
            return Way(id: Int64(n + 100), kind: .road, name: named ? "Street \(n)" : nil, oneway: false, nodes: [1, 2, 3],
                       coords: [(lat, town.lon - 0.007), (lat, town.lon), (lat, town.lon + 0.007)])
        }
    }

    private func weights(_ ways: [Way], share: Int = 10) -> [Tile: Double] {
        var out: [Tile: Double] = [:]
        for x in 666...676 where x - 666 <= share { for y in 555...565 { out[Tile(x: x, y: y)] = 1 } }
        for w in ways { out[Tile(lat: w.coords[0].lat, lon: w.coords[0].lon), default: 0] += 50 }
        return out
    }

    func testTheNameGoesToTheTown() throws {
        let s = streets(), c = try XCTUnwrap(CityCentre.find(city, weights: weights(s)) { t in s.filter { Tile(lat: $0.coords[0].lat, lon: $0.coords[0].lon) == t } })
        XCTAssertLessThan(Geo.distance(c.lat, c.lon, town.lat, town.lon), 100)
    }

    func testUnknownWhereStreetsAreMissing() {
        let s = streets()
        XCTAssertNil(CityCentre.find(city, weights: weights(s, share: 3)) { _ in s })
        XCTAssertNil(CityCentre.find(city, weights: weights([])) { _ in self.streets(named: false) })
    }
}
