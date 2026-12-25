import XCTest
@testable import Core

final class BundlesTests: XCTestCase {
    typealias LL = (lat: Double, lon: Double)
    /// East along a street for `length` metres, `north` of the middle.
    func pass(_ north: Double, length: Double = 1000, back: Bool = false) -> [LL] {
        let c = stride(from: 0.0, through: length, by: 50).map { Geo.offset(lat: 48.2, lon: 16.37, north: north, east: $0) as LL }
        return back ? c.reversed() : c
    }
    func top(_ p: [Bundles.Piece]) -> Int { p.flatMap(\.levels).max() ?? -1 }

    func testThicknessGrowsAndStops() {
        XCTAssertEqual(Bundles.level(1), 0)
        XCTAssertEqual(Bundles.width(level: 0), 1)
        XCTAssertEqual((1...20).map(Bundles.level), (1...20).map(Bundles.level).sorted())
        XCTAssertEqual(Bundles.width(level: Bundles.level(20)), 2.5)
        XCTAssertEqual(Bundles.width(level: Bundles.level(5000)), 2.5)
    }

    /// Six passes each way: one line on a narrow road, two on a wide one; the two halves are equally thick.
    func testNarrowRoadsMergeAndWideRoadsStayApart() {
        func road(_ apart: Double) -> [[LL]] { (0..<12).map { pass($0 % 2 == 0 ? 0 : apart, back: $0 % 2 == 1) } }
        let narrow = Bundles.pieces(road(6), radius: 12), wide = Bundles.pieces(road(40), radius: 12)
        XCTAssertEqual(narrow.count, 1); XCTAssertEqual(top(narrow), Bundles.level(12))
        XCTAssertEqual(wide.count, 2); XCTAssertEqual(wide.map { top([$0]) }, [Bundles.level(6), Bundles.level(6)])
    }

    /// There and back in one trip is two passes; crossing a busy street does not thicken the quiet one.
    func testThereAndBackAndCrossings() {
        XCTAssertEqual(top(Bundles.pieces([pass(0) + pass(0, back: true).dropFirst()], radius: 12)), Bundles.level(2))
        let crossing = stride(from: -500.0, through: 500, by: 50).map { Geo.offset(lat: 48.2, lon: 16.37, north: $0, east: 500) as LL }
        let p = Bundles.pieces((0..<10).map { _ in pass(0) } + [crossing], radius: 12)
        XCTAssertEqual(p.filter { $0.line == 10 }.flatMap(\.levels).max(), 0)
    }

    /// Every spot of every line stays drawn within the radius: merging never loses a street.
    func testNothingGetsLost() {
        let lines = [pass(0), pass(5), Array(pass(0).prefix(10)) + [Geo.offset(lat: 48.2, lon: 16.37, north: 300, east: 600)], pass(200, length: 100)]
        let p = Bundles.pieces(lines, radius: 12)
        var drawn: [LL] = []   // the drawn lines, a spot every few metres
        for q in p {
            for (a, b) in zip(q.coords, q.coords.dropFirst()) {
                let n = max(1, Int(Geo.distance(a.lat, a.lon, b.lat, b.lon) / 3))
                for i in 0...n {
                    let f = Double(i) / Double(n)
                    drawn.append((lat: a.lat + (b.lat - a.lat) * f, lon: a.lon + (b.lon - a.lon) * f))
                }
            }
        }
        for v in lines.joined() {
            XCTAssertLessThanOrEqual(drawn.map { Geo.distance(v.lat, v.lon, $0.lat, $0.lon) }.min() ?? .infinity, 16)
        }
    }
}
