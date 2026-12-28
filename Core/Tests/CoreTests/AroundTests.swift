@testable import Core
import XCTest

final class AroundTests: XCTestCase {
    /// A town of 21 by 21 streets, 100 m apart, the door in the middle.
    private func p(_ x: Double, _ y: Double) -> (lat: Double, lon: Double) { Geo.offset(lat: 52, lon: 5, north: y, east: x) }
    private func town() -> [Way] {
        var ways: [Way] = []
        for i in -10...10 {
            var east = Way(id: Int64(100 + i), kind: .road, name: "East \(i)", oneway: false, nodes: [], coords: [])
            var north = Way(id: Int64(200 + i), kind: .road, name: "North \(i)", oneway: false, nodes: [], coords: [])
            for k in -10...10 {
                east.nodes.append(Int64((i + 10) * 100 + k + 10)); east.coords.append(p(Double(k) * 100, Double(i) * 100))
                north.nodes.append(Int64((k + 10) * 100 + i + 10)); north.coords.append(p(Double(i) * 100, Double(k) * 100))
            }
            ways += [east, north]
        }
        return ways
    }
    private func around(_ trail: [[(lat: Double, lon: Double)]], extra: [Way] = []) -> Around {
        var gone: [(lat: Double, lon: Double)] = []
        for l in trail {
            for (a, b) in zip(l, l.dropFirst()) {
                for k in 0...20 { let f = Double(k) / 20; gone.append((a.lat + (b.lat - a.lat) * f, a.lon + (b.lon - a.lon) * f)) }
            }
        }
        return Around(ways: town() + extra, trail: trail, gone: gone, lat: 52, lon: 5, radius: 1000)
    }

    func testCrossingAStreetIsNotHavingBeenInIt() {
        let a = around([[p(-1000, 0), p(1000, 0)]])
        XCTAssertEqual(Set(a.blocks.filter(\.been).compactMap(\.name)), ["East 0"])
        XCTAssertFalse(a.unseen(minutes: 5).contains { $0.name == "East 0" })
        XCTAssertEqual(a.unseen(minutes: 5).first?.name, "North 0")
        XCTAssertEqual(a.unseen(minutes: 5).count, 13)   // three either side of both kinds and North 0, within 317 m
    }

    func testTheSideYouNeverGo() throws {
        let a = around([[p(0, 0), p(-900, 0)], [p(0, 0), p(-600, 700)], [p(0, 0), p(0, 900)], [p(0, 0), p(0, -900)], [p(0, 0), p(-600, -700)], [p(0, 0), p(200, 0)]])
        let s = try XCTUnwrap(a.side())
        XCTAssertEqual(s.middle, 90, accuracy: 6); XCTAssertEqual(s.reach, 200, accuracy: 5)
        XCTAssertNil(around([]).side())
        // Streets you were in count as having been there, also when no trip line is left of it.
        let b = Around(ways: town(), trail: [[p(0, 0), p(800, 0)]], gone: [], lat: 52, lon: 5, radius: 1000)
        XCTAssertEqual(b.reach[18], 800, accuracy: 15)
    }

    func testAroundItAndNeverInIt() throws {
        let ring = [p(200, 200), p(600, 200), p(600, 600), p(200, 600), p(200, 200)]
        let s = around([ring]).whiteSpots()
        XCTAssertEqual(s.count, 1)
        XCTAssertGreaterThan(try XCTUnwrap(s.first).streets, 1500)
        XCTAssertTrue(around([ring, [p(200, 400), p(600, 400)]]).whiteSpots().allSatisfy { $0.streets < s[0].streets / 2 + 100 })
        XCTAssertEqual(around([Array(ring.dropLast(2))]).whiteSpots().count, 0)
    }

    func testAWalkComesHomePastWhatIsNew() throws {
        // A motorway straight through town, never to be walked on.
        let motorway = Way(id: 1, kind: .road, name: "A1", oneway: true, nodes: [1010, 1020], coords: [p(0, 0), p(1000, 0)], countable: false)
        let a = around([[p(-1000, 0), p(1000, 0)]], extra: [motorway])
        for minutes in [15.0, 30, 45] {
            let w = try XCTUnwrap(a.walk(minutes: minutes))
            XCTAssertEqual(w.length / Around.pace / 60, minutes, accuracy: minutes * 0.26)
            XCTAssertGreaterThan(w.new, w.length * 0.75)
            XCTAssertLessThan(Geo.distance(w.coords[0].lat, w.coords[0].lon, w.coords.last!.lat, w.coords.last!.lon), 1)
            XCTAssertFalse(w.streets.contains { $0.name == "A1" })
            for (a, b) in zip(w.coords, w.coords.dropFirst()) { XCTAssertLessThan(Geo.distance(a.lat, a.lon, b.lat, b.lon), 101) }
        }
        let east = try XCTUnwrap(a.walk(minutes: 30, bearing: 90))
        XCTAssertGreaterThan(east.coords.map(\.lon).max()!, p(300, 0).lon)
        let past = try XCTUnwrap(a.walk(minutes: 30, through: p(-300, 300)))
        XCTAssertLessThan(past.coords.map { Geo.distance($0.lat, $0.lon, p(-300, 300).lat, p(-300, 300).lon) }.min()!, 1)
    }

    func testAWayNeverTakenAndFollowingIt() throws {
        let street = [p(-500, 0), p(500, 0)], a = around([street])
        XCTAssertEqual(try XCTUnwrap(a.way(from: street[0], to: street[1])).length, 1000, accuracy: 8)
        let other = try XCTUnwrap(a.untaken(from: street[0], to: street[1], taken: [street]))
        XCTAssertEqual(other.length, 1200, accuracy: 8)
        XCTAssertFalse(other.streets.contains { $0.name == "East 0" })
        let turn = other.street(at: 40)
        XCTAssertEqual(turn.now, "North -5"); XCTAssertEqual(turn.distance, 60, accuracy: 1)
        // A round of 400 m that ends in the street it began in: at the start you are not nearly done.
        let c = [p(0, 0), p(100, 0), p(100, 100), p(0, 100), p(0, 0)]
        var round = other; round.coords = c; round.length = 400
        XCTAssertEqual(round.progress(lat: p(0, 3).lat, lon: p(0, 3).lon, after: 0).done, 0, accuracy: 4)
        XCTAssertEqual(round.progress(lat: p(50, 4).lat, lon: p(50, 4).lon, after: 20).off, 4, accuracy: 0.5)
        XCTAssertEqual(round.progress(lat: p(0, 40).lat, lon: p(0, 40).lon, after: 300).done, 360, accuracy: 4)
    }

    func testTheWaysYouUsuallyGo() throws {
        func at(_ h: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + h * 3600) }
        let north = [p(0, 0), p(0, 600), p(3000, 600), p(3000, 0)], south = [p(0, 0), p(0, -600), p(3000, -600), p(3000, 0)]
        var stays: [(span: Span, placeId: Int64?)] = [], lines: [(start: Date, end: Date, coords: [(lat: Double, lon: Double)])] = []
        for i in 0..<8 {
            let h = Double(i) * 5, home = i % 2 == 0, spot = home ? p(0, 0) : p(3000 + Double(i) * 20, 0)
            stays.append((Span(kind: .stay, start: at(h), end: at(h + 4), lat: spot.lat, lon: spot.lon), home ? 1 : 2))
            guard i < 7 else { break }
            var way = i == 3 ? south : north
            if i == 5 { way.removeSubrange(1...2) }                 // a hole in it: not known
            if !home { way.reverse() }
            lines.append((at(h + 4.1), at(h + 4.9), i == 5 ? [way[0]] : way))
        }
        let u = Journeys.usual(home: p(0, 0), stays: stays, lines: lines)
        XCTAssertEqual(u.count, 1)
        XCTAssertEqual(u.first?.ways.map(\.count), [5, 1]); XCTAssertEqual(u.first?.placeId, 2)
        XCTAssertTrue(Journeys.usual(home: p(0, 0), stays: Array(stays.prefix(5)), lines: lines).isEmpty)
    }
}
