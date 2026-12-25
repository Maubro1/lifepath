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
        XCTAssertEqual((1...40).map(Bundles.level), (1...40).map(Bundles.level).sorted())
        XCTAssertLessThan(Bundles.width(level: Bundles.level(2)), 1.2)   // a second visit barely shows
        XCTAssertEqual(Bundles.width(level: Bundles.level(40)), 2.5)
        XCTAssertEqual(Bundles.width(level: Bundles.level(5000)), 2.5)
    }

    /// Six passes each way: one line on a narrow road, two on a wide one; the two halves are equally thick.
    func testNarrowRoadsMergeAndWideRoadsStayApart() {
        func road(_ apart: Double) -> [[LL]] { (0..<12).map { pass($0 % 2 == 0 ? 0 : apart, back: $0 % 2 == 1) } }
        let narrow = Bundles.pieces(road(6), radius: 9), wide = Bundles.pieces(road(20), radius: 9)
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

    /// A trip that leaves one shared street for another just too far to merge stays connected.
    func testNoHoleBetweenTwoSharedStreets() {
        for gap in [13.0, 16, 20, 30] {
            let hop = Array(pass(0).prefix(10)) + Array(pass(gap).suffix(10))
            let p = Bundles.pieces([pass(0), pass(gap), hop], radius: 12)
            let ends = p.filter { $0.line == 2 }.flatMap(\.coords).map { Geo.distance(48.2, $0.lon, $0.lat, $0.lon) }
            XCTAssertLessThan(ends.min() ?? .infinity, 3, "gap \(gap)"); XCTAssertGreaterThan(ends.max() ?? 0, gap - 3, "gap \(gap)")
        }
    }

    /// A wobbly newest walk along a street taken before: the smooth line draws it, once, in the newest one's colour.
    func testTheSmoothestLineDrawsASharedStreet() throws {
        let wobbly = (0...100).map { i in Geo.offset(lat: 48.2, lon: 16.37, north: i % 2 == 0 ? 2 : -2, east: Double(i) * 10) as LL }
        let p = Bundles.pieces([wobbly, pass(0)], radius: 9)
        XCTAssertEqual(p.count, 1)
        XCTAssertEqual(p.first?.line, 1); XCTAssertEqual(p.first?.newest, 0)
        XCTAssertEqual(top(p), Bundles.level(2))
    }

    /// The last step, for the eye: a line against a much thicker one is part of it, one clear of it stays.
    func testALineAgainstAThickOneDisappearsIntoIt() {
        let street = (0..<40).map { _ in pass(0) }
        XCTAssertEqual(Bundles.pieces([pass(12)] + street, radius: 9, half: 5).count, 1)
        XCTAssertEqual(Bundles.pieces([pass(40)] + street, radius: 9, half: 5).count, 2)
    }

    /// Two sides of a canal that come close for a moment stay two lines all along.
    func testAShortTouchDoesNotMergeTwoLines() {
        let other = [(0.0, 25.0), (480, 25), (490, 7), (510, 7), (520, 25), (1000, 25)].map { Geo.offset(lat: 48.2, lon: 16.37, north: $0.1, east: $0.0) as LL }
        let p = Bundles.pieces([other, pass(0)], radius: 9)
        XCTAssertEqual(p.count, 2, "\(p.map { $0.coords.count })")
    }

    /// A short swing off a street taken before and back onto it is a bump, not a line of its own.
    func testAShortSwingDrawsNothing() {
        let swing = [(0.0, 0.0), (470, 0), (500, 14), (503, 14), (533, 0), (1000, 0)].map { Geo.offset(lat: 48.2, lon: 16.37, north: $0.1, east: $0.0) as LL }
        XCTAssertEqual(Bundles.pieces([swing, pass(0)], radius: 9).count, 1)
        // The same for a start right beside the street; a real side street stays.
        func start(_ north: Double) -> [LL] { [(300.0, north), (300, 0), (1000, 0)].map { Geo.offset(lat: 48.2, lon: 16.37, north: $0.1, east: $0.0) as LL } }
        XCTAssertEqual(Bundles.pieces([start(14), pass(0)], radius: 9).count, 1)
        XCTAssertEqual(Bundles.pieces([start(60), pass(0)], radius: 9).count, 2)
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
