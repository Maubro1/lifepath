import XCTest
@testable import Core

final class FogTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// A straight line east from (52, 5), one coord every 100 m, travelled at constant speed over `seconds`.
    func line(_ metres: Double, _ seconds: Double) -> TripLine {
        let c = stride(from: 0.0, through: metres, by: 100).map { e -> (lat: Double, lon: Double, speed: Double) in
            let p = Geo.offset(lat: 52, lon: 5, north: 0, east: e); return (p.lat, p.lon, metres / seconds)
        }
        return TripLine(start: t0, end: t0 + seconds, minLat: 52, maxLat: 52, minLon: 5, maxLon: c.last!.lon, distance: metres, coords: c)
    }

    func mode(_ m: TravelMode, _ a: Double, _ b: Double, _ conf: Double = 0.9) -> ModeStretch {
        ModeStretch(seq: 0, mode: m, confidence: conf, start: t0 + a, end: t0 + b)
    }

    func testWalkIs15mCarIs6m() {
        let s = Fog.strokes(line: line(1000, 1000), modes: [mode(.walk, 0, 500), mode(.car, 500, 1000)])
        XCTAssertEqual(s.map(\.halfWidth), [15, 6])
        XCTAssertEqual(s[0].coords.count, 6)   // 0...500 m
        XCTAssertEqual(s[1].coords.count, 6)   // 500...1000 m, sharing the boundary
    }

    func testTrainClearsItsLine() {
        let s = Fog.strokes(line: line(1000, 100), modes: [mode(.train, 0, 100)])
        XCTAssertEqual(s.map(\.halfWidth), [Fog.road])
        XCTAssertEqual(s.first?.coords.count, 11)
    }

    /// The owner, 27 Dec: no street names along train rides, nor beside a motorway.
    func testOnlyWhatWentAlongStreetsCountsForThem() {
        let slow = line(1000, 1000), at = { (e: Double) in Geo.offset(lat: 52, lon: 5, north: 8, east: e) }
        XCTAssertEqual(slow.onStreets(rides: []).map(\.count), [11])
        XCTAssertEqual(slow.onStreets(rides: [(at(310), at(690))]).map(\.count), [4, 4])
        XCTAssertEqual(slow.onStreets(rides: [(at(500), nil)]).map(\.count), [6])
        XCTAssertTrue(slow.onStreets(rides: [(nil, nil)]).isEmpty)
        XCTAssertTrue(line(1000, 30).onStreets(rides: []).isEmpty)
        // There and back over the same track: a walk of 200 m before, between and after.
        var both = slow; both.coords += slow.coords.reversed().dropFirst()
        XCTAssertEqual(both.onStreets(rides: [(at(200), at(800)), (at(800), at(200))]).map(\.count), [3, 5, 3])
    }

    func testUnsureAndUnclassifiedAre6m() {
        XCTAssertEqual(Fog.strokes(line: line(500, 500), modes: [mode(.walk, 0, 500, 0.3)]).map(\.halfWidth), [6])
        XCTAssertEqual(Fog.strokes(line: line(500, 500), modes: []).map(\.halfWidth), [6])
    }

    func testPlaceIsCircle() {
        var p = Place(id: 1, name: "Home", cells: [PlaceGrid.cell(lat: 52, lon: 5): 3600], recent: [:], visitDays: [1], updatedAt: t0,
                      lastVisit: t0, totalSeconds: 3600, visits: 1, isCandidate: false)
        p.realDays = [1]
        let c = Fog.circles(places: [p])
        XCTAssertEqual(c.count, 1)
        XCTAssertEqual(c[0].coords.count, 1)
        XCTAssertEqual(c[0].halfWidth, 25)
    }

    /// A walk (15 m half-width) from (north, east) to (north, east) in metres from (52, 5).
    func walk(_ a: (Double, Double), _ b: (Double, Double)) -> FogStroke {
        let p = Geo.offset(lat: 52, lon: 5, north: a.0, east: a.1), q = Geo.offset(lat: 52, lon: 5, north: b.0, east: b.1)
        return FogStroke(coords: [(p.lat, p.lon), (q.lat, q.lon)], halfWidth: Fog.onFoot)
    }
    func gaps(_ s: [FogStroke]) -> [FogFill] {
        let lo = Geo.offset(lat: 52, lon: 5, north: -300, east: -300), hi = Geo.offset(lat: 52, lon: 5, north: 600, east: 600)
        return Fog.enclosedGaps(s, minLat: lo.lat, maxLat: hi.lat, minLon: lo.lon, maxLon: hi.lon)
    }

    func testRoadBetweenTwoCyclePathsClosedAtBothEndsIsFilled() throws {
        // Paths 40 m apart on both sides of a road: a 10 m strip of fog, closed by crossings at both ends.
        let sides = [walk((0, 0), (0, 300)), walk((40, 0), (40, 300))]
        let fill = try XCTUnwrap(gaps(sides + [walk((0, 0), (40, 0)), walk((0, 300), (40, 300))]).first)
        let mid = Geo.offset(lat: 52, lon: 5, north: 20, east: 150)
        XCTAssertTrue(fill.rects.contains { $0.minLat <= mid.lat && mid.lat <= $0.maxLat && $0.minLon <= mid.lon && mid.lon <= $0.maxLon })
        XCTAssertTrue(gaps(sides + [walk((0, 0), (40, 0))]).isEmpty, "open at one end: the strip stays fog")
    }

    /// A walked block clears whole unless an untaken street crosses it, its map is unknown, or it is bigger than a city block.
    func testWalkedBlockIsFilledWhenNoStreetCrossesIt() {
        func block(_ m: Double) -> [FogStroke] { [walk((0, 0), (0, m)), walk((0, m), (m, m)), walk((m, m), (m, 0)), walk((m, 0), (0, 0))] }
        func way(_ a: (Double, Double), _ b: (Double, Double)) -> [(lat: Double, lon: Double)] { walk(a, b).coords }
        let lo = Geo.offset(lat: 52, lon: 5, north: -300, east: -300), hi = Geo.offset(lat: 52, lon: 5, north: 600, east: 600)
        func filled(_ m: Double, _ ways: [[(lat: Double, lon: Double)]], mapped: Bool = true) -> Bool {
            !Fog.enclosedGaps(block(m), minLat: lo.lat, maxLat: hi.lat, minLon: lo.lon, maxLon: hi.lon, ways: ways, mapped: { _, _ in mapped }).isEmpty
        }
        XCTAssertTrue(filled(100, []))
        XCTAssertTrue(filled(100, [way((0, 0), (0, 100)), way((20, 0), (20, 100))]), "the walked street and its pavement")
        XCTAssertFalse(filled(100, [way((50, -50), (50, 150))]), "a street not taken")
        XCTAssertTrue(filled(100, [way((50, -50), (50, 60))]), "a dead end")
        let garden = [way((30, -50), (30, 150)), way((70, -50), (70, 150)), way((-50, 30), (150, 30)), way((-50, 70), (150, 70)), way((-50, 50), (150, 50))]
        XCTAssertFalse(filled(100, garden), "a garden full of paths, each part small")
        XCTAssertFalse(filled(100, [way((40, 40), (40, 60)), way((40, 60), (60, 60)), way((60, 60), (60, 40)), way((60, 40), (40, 40))]), "a loop")
        XCTAssertFalse(filled(100, [], mapped: false))
        XCTAssertFalse(filled(300, []), "a park")
    }

    func testWalkedBlockIsTooWideToFill() {
        // Around a 100 m block: the fog inside is 70 m wide, more than one walk's 30 m band.
        let block = [walk((0, 0), (0, 100)), walk((0, 100), (100, 100)), walk((100, 100), (100, 0)), walk((100, 0), (0, 0))]
        XCTAssertTrue(gaps(block).isEmpty)
    }

    /// A ride that ends short of the platform: the hole to the walk that follows at once clears, one after a pause or far away does not.
    func testHoleBetweenRideAndWalkIsCleared() {
        func line(_ from: Double, _ to: Double, start: Double, end: Double) -> TripLine {
            let a = Geo.offset(lat: 52, lon: 5, north: 0, east: from), b = Geo.offset(lat: 52, lon: 5, north: 0, east: to)
            return TripLine(start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: end), minLat: 0, maxLat: 0, minLon: 0, maxLon: 0,
                            distance: 0, coords: [(lat: a.lat, lon: a.lon, speed: 1), (lat: b.lat, lon: b.lon, speed: 1)])
        }
        let ride = line(0, 1000, start: 0, end: 100)
        XCTAssertEqual(Fog.joins([ride, line(1060, 1200, start: 100, end: 200)]).count, 1)
        XCTAssertTrue(Fog.joins([ride, line(1060, 1200, start: 160, end: 200)]).isEmpty, "after a pause")
        XCTAssertTrue(Fog.joins([ride, line(1400, 1500, start: 100, end: 200)]).isEmpty, "too far to be sure")
    }
}
