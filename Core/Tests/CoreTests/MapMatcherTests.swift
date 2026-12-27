import XCTest
@testable import Core

final class MapMatcherTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// A way through (node, north, east) points, offsets in metres from (52.37, 4.90), the origin of `walk`.
    func way(_ id: Int64, _ kind: WayKind, _ pts: [(Int64, Double, Double)]) -> Way {
        Way(id: id, kind: kind, name: nil, oneway: false, nodes: pts.map(\.0),
            coords: pts.map { Geo.offset(lat: 52.37, lon: 4.90, north: $0.1, east: $0.2) })
    }

    /// The true street (1) runs north along east = 0; a parallel street (2) 50 m east; cross streets every 200 m;
    /// an alley (9, footway) joins them at north 300.
    var canyon: RoadGraph {
        let ns: [Double] = [0, 200, 300, 400, 600]
        var ways = [way(1, .road, ns.enumerated().map { (Int64($0.offset + 1), $0.element, 0) }),
                    way(2, .road, ns.enumerated().map { (Int64($0.offset + 11), $0.element, 50) }),
                    way(9, .foot, [(3, 300, 0), (13, 300, 50)])]
        for (k, n) in [(1, 0.0), (2, 200), (4, 400), (5, 600)] {
            ways.append(way(Int64(k + 2), .road, [(Int64(k + 20), n, -60), (Int64(k), n, 0), (Int64(k + 10), n, 50)]))
        }
        return RoadGraph(ways: ways)
    }

    /// 600 m walk along the true street with five 25–35 m multipath bursts toward the parallel street (one at the alley),
    /// through the live filter as in the app.
    func canyonWalk() -> [FilteredPoint] {
        let w = walk(path: [(0, 0), (600, 0)], speed: 1.4, every: 1, noise: 3, seed: 7, start: t0, doppler: .foot)
        var rng = SeededRandom(seed: 99)
        var s = w.samples
        for start in [60, 140, 208, 280, 350] {
            s = multipath(s, range: start..<start + 10, east: .random(in: 25...35, using: &rng), hAcc: 8, course: .invalid)
        }
        var f = TrackFilter(quality: .balanced)
        return s.compactMap { f.process($0, receivedAt: $0.t, activity: .walking) }
    }

    /// Share of the trip's time (constant speed, so distance) inside confident stretches on `wayId`.
    func share(_ m: [MatchedStretch], _ pts: [FilteredPoint], on wayId: Int64) -> Double {
        let total = pts.last!.t.timeIntervalSince(pts.first!.t)
        return m.filter { $0.wayId == wayId && $0.confidence >= MapMatcher.confident }
            .map { $0.end.timeIntervalSince($0.start) }.reduce(0, +) / total
    }

    func testCanyonWalkOnCorrectStreet() {
        let pts = canyonWalk()
        let m = MapMatcher.match(pts, graph: canyon)
        let s = share(m, pts, on: 1)
        print("MEAS canyon share on true street", s, m.map { ($0.wayId, $0.start, $0.end, $0.confidence) })
        XCTAssertGreaterThanOrEqual(s, 0.95)
    }

    func testParallelStreetAndAlleyNotChosen() {
        let m = MapMatcher.match(canyonWalk(), graph: canyon)
        XCTAssertFalse(m.contains { $0.wayId == 2 || $0.wayId == 9 }, "\(m.map { ($0.wayId, $0.start, $0.end) })")
    }

    /// 30 min of rough fixes at `speed` beside rail (1) and a motorway (2) 150 m apart; fixes every 10 s, hAcc 700–1500,
    /// error ≤ 300 m toward the motorway.
    func roughRide(speed: Double) -> (pts: [FilteredPoint], graph: RoadGraph) {
        let railNodes = (0...120).map { i -> (Int64, Double, Double) in (Int64(i), 0, Double(i) * 500 - 2000) }
        let roadNodes = (0...120).map { i -> (Int64, Double, Double) in (Int64(i + 1000), 150, Double(i) * 500 - 2000) }
        let rail = way(1, .rail, railNodes), road = way(2, .road, roadNodes)
        var rng = SeededRandom(seed: 3)
        let pts = (0..<180).map { i -> FilteredPoint in
            let a = Double.random(in: 0...Double.pi, using: &rng), r = Double.random(in: 0...300, using: &rng)
            let p = Geo.offset(lat: 52.37, lon: 4.90, north: r * sin(a), east: Double(i) * speed * 10 + r * cos(a))
            return FilteredPoint(t: t0.addingTimeInterval(Double(i) * 10), lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon,
                                 hAcc: .random(in: 700...1500, using: &rng), speed: -1, kind: .rough)
        }
        return (pts, RoadGraph(ways: [rail, road]))
    }

    func testRoughCarBesideRailwayStaysUnsure() {
        // 20 m/s: without a confident mode a car in struggle mode is as likely as a train, so never drawn solid on the rail;
        // inside a confident car stretch rough fixes are not matched at all.
        let (pts, g) = roughRide(speed: 20)
        let m = MapMatcher.match(pts, graph: g)
        XCTAssertFalse(m.isEmpty)
        XCTAssertFalse(m.contains { $0.confidence >= MapMatcher.confident })
        XCTAssertTrue(MapMatcher.match(pts, graph: g, modes: [whole(.car, pts)]).isEmpty)
    }

    /// One stretch of `mode` over all of `pts`.
    func whole(_ mode: TravelMode, _ pts: [FilteredPoint], confidence: Double = 0.9) -> ModeStretch {
        ModeStretch(seq: 0, mode: mode, confidence: confidence, start: pts[0].t, end: pts[pts.count - 1].t)
    }

    func testTrainStretchNeverMatchesRoad() {
        // Rail (1) along east 0, road (2) along east 30; fixes along east 40 at 25 m/s.
        let g = RoadGraph(ways: [way(1, .rail, [(1, 0, 0), (2, 3000, 0)]), way(2, .road, [(11, 0, 30), (12, 3000, 30)])])
        let pts = ride(path: [(0, 40), (3000, 40)], speed: 25, every: 1, noise: 3, seed: 21, start: t0).map { p -> FilteredPoint in
            var p = p; p.hAcc = 25; return p
        }
        XCTAssertTrue(MapMatcher.match(pts, graph: g).contains { $0.wayId == 2 })   // without modes the road wins
        let m = MapMatcher.match(pts, graph: g, modes: [whole(.train, pts)])
        XCTAssertFalse(m.isEmpty)
        XCTAssertTrue(m.allSatisfy { $0.wayId == 1 }, "\(m.map { ($0.wayId, $0.start, $0.end) })")
    }

    func testBikePrefersCyclePath() {
        // Road (1) along east 0, cycle way (2) along east 8; fixes centred between them.
        let g = RoadGraph(ways: [way(1, .road, [(1, 0, 0), (2, 1000, 0)]), way(2, .cycle, [(11, 0, 8), (12, 1000, 8)])])
        let pts = ride(path: [(0, 4), (1000, 4)], speed: 5, every: 1, noise: 4, seed: 23, start: t0)
        let m = MapMatcher.match(pts, graph: g, modes: [whole(.bike, pts)])
        let s = share(m, pts, on: 2)
        print("MEAS bike cycle share", s)
        XCTAssertGreaterThanOrEqual(s, 0.9)
    }

    func testSlowRoughTrainStillMatchesRail() {
        let (pts, g) = roughRide(speed: 8)
        XCTAssertTrue(MapMatcher.match(pts, graph: g).isEmpty)   // 3a: slow rough fixes stay unmatched
        let m = MapMatcher.match(pts, graph: g, modes: [whole(.train, pts)])
        let s = share(m, pts, on: 1)
        print("MEAS slow rough train rail share", s)
        XCTAssertFalse(m.isEmpty)
        XCTAssertTrue(m.allSatisfy { $0.wayId == 1 })
        XCTAssertGreaterThanOrEqual(s, 0.9)
    }

    func testUnsureModeKeepsOldRules() {
        let pts = canyonWalk()
        XCTAssertEqual(MapMatcher.match(pts, graph: canyon, modes: [whole(.car, pts, confidence: 0.3)]), MapMatcher.match(pts, graph: canyon))
    }

    func testRoughTrainMatchesRailNotMotorway() {
        let (pts, g) = roughRide(speed: 30)
        let m = MapMatcher.match(pts, graph: g)
        let s = share(m, pts, on: 1)
        print("MEAS rough train rail share", s, "stretches", m.count)
        XCTAssertFalse(m.isEmpty)
        XCTAssertTrue(m.allSatisfy { $0.wayId == 1 })
        XCTAssertGreaterThanOrEqual(s, 0.9)
    }

    func testParkWalkUnmatched() {
        // Paths round a 400 m park; the walk crosses its middle, at least 100 m from any way.
        let g = RoadGraph(ways: [way(1, .foot, [(1, 0, 0), (2, 0, 400), (3, 400, 400), (4, 400, 0), (1, 0, 0)])])
        let w = walk(path: [(100, 100), (300, 300)], speed: 1.4, every: 1, noise: 3, seed: 5, start: t0)
        let pts = w.samples.map { FilteredPoint(t: $0.t, lat: $0.lat, lon: $0.lon, rawLat: $0.lat, rawLon: $0.lon, hAcc: $0.hAcc, speed: $0.speed, kind: .moving) }
        XCTAssertFalse(MapMatcher.match(pts, graph: g).contains { $0.confidence >= MapMatcher.confident })
    }

    /// The filter overshoots in a bend: driving fast GPS's own positions decide, on a bike the filtered ones as before.
    func testOwnPositionsWhileDrivingFastOnly() {
        let g = RoadGraph(ways: [way(1, .road, [(1, 0, 0), (2, 1000, 0)]), way(2, .road, [(3, 0, 40), (4, 1000, 40)])])
        let pts = (0..<40).map { k -> FilteredPoint in
            let c = Geo.offset(lat: 52.37, lon: 4.90, north: Double(k) * 24, east: 36), raw = Geo.offset(lat: 52.37, lon: 4.90, north: Double(k) * 24, east: 2)
            return FilteredPoint(t: t0.addingTimeInterval(Double(k) * 2), lat: c.lat, lon: c.lon, rawLat: raw.lat, rawLon: raw.lon, hAcc: 5, speed: 13, kind: .moving)
        }
        XCTAssertEqual(Set(MapMatcher.match(pts, graph: g, modes: [whole(.car, pts)]).map(\.wayId)), [1])
        XCTAssertEqual(Set(MapMatcher.match(pts, graph: g, modes: [whole(.bike, pts)]).map(\.wayId)), [2])
    }

    func testStillPointsSkipped() {
        // A pause on the true street whose still fixes wander onto the parallel street.
        let w = walk(path: [(0, 0), (600, 0)], speed: 1.4, every: 1, noise: 3, seed: 11, start: t0)
        let pts = w.samples.enumerated().map { i, s -> FilteredPoint in
            let still = (150..<210).contains(i)
            let p = still ? Geo.offset(lat: s.lat, lon: s.lon, north: 0, east: 48) : (s.lat, s.lon)
            return FilteredPoint(t: s.t, lat: p.0, lon: p.1, rawLat: p.0, rawLon: p.1, hAcc: s.hAcc, speed: still ? 0 : s.speed, kind: still ? .still : .moving)
        }
        let m = MapMatcher.match(pts, graph: canyon)
        XCTAssertFalse(m.contains { $0.wayId != 1 }, "\(m.map { ($0.wayId, $0.start, $0.end) })")
        let still = Set(pts[150..<210].map { $0.t })
        XCTAssertFalse(m.contains { still.contains($0.start) || still.contains($0.end) })
        print("MEAS still share", share(m, pts, on: 1), m.map { ($0.wayId, $0.start, $0.end, $0.confidence) })
        XCTAssertGreaterThanOrEqual(share(m, pts, on: 1), 0.95)
    }

    /// Two streets joined by a 15 m piece too short to hold two fixes: the line turns on both corners, though every fix lies
    /// 6 m inside the bend and the one-fix piece used to be dropped.
    func testLineFollowsShortPieceThroughCorner() {
        let g = RoadGraph(ways: [way(1, .foot, [(1, 0, 0), (2, 200, 0)]), way(2, .foot, [(2, 200, 0), (3, 215, 0)]),
                                 way(3, .foot, [(3, 215, 0), (4, 215, 200)])])
        let pts = ride(path: [(0, 6), (209, 6), (209, 200)], speed: 1.4, every: 5, noise: 0, seed: 1, start: t0)
        let trip = Trip(points: pts, start: pts[0].t, end: pts[pts.count - 1].t, distance: 400, movingTime: 300)
        let m = MapMatcher.match(pts, graph: g, modes: [whole(.walk, pts)])
        let line = TripLines.snapped(trip, smoothed: [:], matches: m, ways: Dictionary(uniqueKeysWithValues: g.ways.map { ($0.id, $0) })).coords
        let corner = Geo.offset(lat: 52.37, lon: 4.90, north: 215, east: 0)
        XCTAssertLessThan(line.map { Geo.distance($0.lat, $0.lon, corner.lat, corner.lon) }.min()!, 1, "\(m.map { ($0.wayId, $0.fromM, $0.toM, $0.confidence) })")
        // Nothing between the ends leaves the streets.
        XCTAssertTrue(line.dropFirst().dropLast().allSatisfy { g.candidates(lat: $0.lat, lon: $0.lon, radius: 1).count > 0 })
    }

    /// To and fro on one street, then away along it: the strokes stay, drift does not come back. In Vienna.
    func testBackAndForthOnOneStreetStays() {
        func at(_ n: Double, _ e: Double) -> (lat: Double, lon: Double) { Geo.offset(lat: 48.2, lon: 16.37, north: n, east: e) }
        let street = Way(id: 1, kind: .road, name: nil, oneway: false, nodes: [1, 2], coords: [at(-200, 0), at(400, 0)]), g = RoadGraph(ways: [street])
        func drawn(_ path: [(Double, Double)], doppler: Double = 1.2) -> Double {
            var pts: [FilteredPoint] = []
            for (a, b) in zip(path, path.dropFirst()) {   // a fix every 6 m, 5 s apart
                let n = Int((hypot(b.0 - a.0, b.1 - a.1) / 6).rounded())
                for k in 0..<n {
                    let f = Double(k) / Double(n), c = at(a.0 + f * (b.0 - a.0), a.1 + f * (b.1 - a.1))
                    pts.append(FilteredPoint(t: t0.addingTimeInterval(5 * Double(pts.count)), lat: c.lat, lon: c.lon, rawLat: c.lat, rawLon: c.lon, hAcc: 5, speed: doppler, kind: .moving))
                }
            }
            let trip = Trip(points: pts, start: pts[0].t, end: pts[pts.count - 1].t, distance: 1, movingTime: 1)
            let line = TripLines.snapped(trip, smoothed: [:], matches: MapMatcher.match(pts, graph: g, modes: [whole(.walk, pts)]), ways: [1: street]).coords
            return zip(line, line.dropFirst()).reduce(0) { $0 + Geo.distance($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon) }
        }
        let trips: [(Double, Double)] = [(0, 0), (30, 8), (0, 0), (30, -8), (0, 0), (200, 0)]
        XCTAssertGreaterThan(drawn(trips), 280)   // about 124 m to and fro, then 200 m away
        XCTAssertLessThan(drawn(trips, doppler: 0), 230)   // the same positions while the phone stands still
        XCTAssertEqual(drawn([(0, 0), (120, 0), (0, 0)]), 240, accuracy: 25)   // up the street and back
        XCTAssertEqual(drawn([(0, 0), (200, 0)]), 200, accuracy: 15)
    }

    /// GPS drops out for a minute and a half around a corner: the line follows the streets, and nothing in the gap counts as walked.
    func testStreetsFollowedWhereGPSDroppedOut() {
        let g = RoadGraph(ways: [way(1, .foot, [(1, 0, 0), (2, 200, 0)]), way(2, .foot, [(2, 200, 0), (3, 200, 200)])])
        let all = ride(path: [(0, 0), (200, 0), (200, 200)], speed: 1.4, every: 5, noise: 0, seed: 1, start: t0)
        let pts = all.filter { let s = $0.t.timeIntervalSince(t0); return s < 90 || s > 200 }
        let trip = Trip(points: pts, start: pts[0].t, end: pts[pts.count - 1].t, distance: 400, movingTime: 300)
        let modes = [whole(.walk, pts)], m = MapMatcher.match(pts, graph: g, modes: modes)
        let ways = Dictionary(uniqueKeysWithValues: g.ways.map { ($0.id, $0) })
        let line = TripLines.snapped(trip, smoothed: [:], matches: m, ways: ways).coords
        let corner = Geo.offset(lat: 52.37, lon: 4.90, north: 200, east: 0)
        XCTAssertLessThan(line.map { Geo.distance($0.lat, $0.lon, corner.lat, corner.lon) }.min()!, 1, "\(m.map { ($0.wayId, $0.fromM, $0.toM) })")
        XCTAssertFalse(Coverage.hits(m, modes: modes, graph: g).contains { $0.wayId == 1 && $0.seg == 8 })
        // GPS that just woke is vague: a gap over four times that is still a way you went.
        var woke = all.filter { let s = $0.t.timeIntervalSince(t0); return s < 60 || s > 230 }
        woke[woke.firstIndex { $0.t.timeIntervalSince(t0) > 230 }!].hAcc = 35
        XCTAssertTrue(MapMatcher.match(woke, graph: g, modes: modes).contains { $0.wayId == 2 && $0.start == $0.end })
        // No way round but a long one: the straight line stays.
        let far = RoadGraph(ways: [way(1, .foot, [(1, 0, 0), (2, 200, 0)]), way(2, .foot, [(3, 200, 60), (4, 200, 200)]),
                                   way(3, .foot, [(1, 0, 0), (5, -400, 0), (6, -400, 200), (4, 200, 200)])])
        XCTAssertFalse(MapMatcher.match(pts, graph: far, modes: modes).contains { $0.wayId == 3 })
    }

    /// A footpath runs along the road: a bike is on the road unless GPS clearly says the path.
    func testBikeKeepsToTheRoadBesideAFootpath() {
        let g = RoadGraph(ways: [way(1, .road, [(1, 0, 0), (2, 1000, 0)]), way(2, .foot, [(11, 0, 16), (12, 1000, 16)])])
        func share1(_ east: Double, _ id: Int64) -> Double {
            let pts = ride(path: [(0, east), (1000, east)], speed: 5, every: 1, noise: 4, seed: 23, start: t0)
            return share(MapMatcher.match(pts, graph: g, modes: [whole(.bike, pts)]), pts, on: id)
        }
        XCTAssertGreaterThanOrEqual(share1(8, 1), 0.9)
        XCTAssertGreaterThanOrEqual(share1(16, 2), 0.9)
    }

    /// Good-looking fixes drift beside the road for 300 m and come back. A bus is on the road; a walk may have left it, past 50 m
    /// so may a car, and past 120 m the bus.
    func testABusBesideTheRoadIsOnIt() {
        let g = RoadGraph(ways: [way(1, .road, [(1, 0, 0), (2, 1200, 0)])])
        func links(_ off: Double, _ mode: TravelMode) -> Int {
            let pts = (0...60).map { k -> FilteredPoint in
                let n = Double(k) * 20, c = Geo.offset(lat: 52.37, lon: 4.90, north: n, east: n >= 400 && n <= 700 ? off : 1)
                return FilteredPoint(t: t0.addingTimeInterval(Double(k) * 2), lat: c.lat, lon: c.lon, rawLat: c.lat, rawLon: c.lon, hAcc: 8, speed: 10, kind: .moving)
            }
            return MapMatcher.match(pts, graph: g, modes: [whole(mode, pts)]).filter { $0.start == $0.end }.count
        }
        XCTAssertGreaterThan(links(35, .bus), 0)
        XCTAssertEqual(links(35, .walk), 0)
        XCTAssertGreaterThan(links(70, .bus), 0)
        XCTAssertEqual(links(70, .car), 0)
        XCTAssertEqual(links(150, .bus), 0)
        // Round a long bend the drawn road is as long as the recorded path: that one is not drawn a second time beside it.
        let bend = (0...30).map { k -> (Int64, Double, Double) in (Int64(k), 1000 * sin(Double(k) * .pi / 60), 1000 * (1 - cos(Double(k) * .pi / 60))) }
        let curve = RoadGraph(ways: [way(1, .road, bend)])
        let pts = (0...78).map { k -> FilteredPoint in
            let a = Double(k) * 0.02, r = k >= 20 && k <= 60 ? 965.0 : 1000.0, c = Geo.offset(lat: 52.37, lon: 4.90, north: r * sin(a), east: 1000 - r * cos(a))
            return FilteredPoint(t: t0.addingTimeInterval(Double(k) * 2), lat: c.lat, lon: c.lon, rawLat: c.lat, rawLon: c.lon, hAcc: 8, speed: 10, kind: .moving)
        }
        let trip = Trip(points: pts, start: pts[0].t, end: pts[78].t, distance: 1, movingTime: 1)
        let line = TripLines.snapped(trip, smoothed: [:], matches: MapMatcher.match(pts, graph: curve, modes: [whole(.bus, pts)]), ways: [1: way(1, .road, bend)]).coords
        XCTAssertEqual(zip(line, line.dropFirst()).reduce(0) { $0 + Geo.distance($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon) }, 1560, accuracy: 30)
    }

    /// A car leaves the motorway by a slip road, 1.52 times the straight line, while the phone only guesses where it is: the line takes the slip road.
    func testSlipRoadFollowedPastPoorFixes() {
        let g = RoadGraph(ways: [way(1, .road, [(1, 0, -600), (2, 0, 0)]), way(2, .road, [(2, 0, 0), (3, 452, 395)]), way(3, .road, [(3, 452, 395), (4, 0, 790)]),
                                 way(4, .road, [(4, 0, 790), (5, 0, 1400)])])
        func fix(_ t: Double, _ n: Double, _ e: Double, _ acc: Double, _ v: Double) -> FilteredPoint {
            let c = Geo.offset(lat: 52.37, lon: 4.90, north: n, east: e)
            return FilteredPoint(t: t0.addingTimeInterval(t), lat: c.lat, lon: c.lon, rawLat: c.lat, rawLon: c.lon, hAcc: acc, speed: v, kind: .moving)
        }
        let before = (0..<20).map { fix(Double($0) * 2, 0, -590 + Double($0) * 30, 5, 15) }, after = (0..<20).map { fix(120 + Double($0) * 2, 0, 800 + Double($0) * 30, 5, 15) }
        let pts = before + [fix(55, 200, 300, 160, -1), fix(75, 380, 395, 120, -1), fix(95, 150, 560, 150, -1)] + after
        let links = { (m: TravelMode) in MapMatcher.match(pts, graph: g, modes: [self.whole(m, pts)]).filter { $0.start == $0.end }.map(\.wayId) }
        XCTAssertTrue(Set(links(.car)).isSuperset(of: [2, 3]))
        XCTAssertFalse(links(.bike).contains(2))   // a bike has other ways to go: as recorded
    }

    /// Fast in a slip road's bend GPS drifts 45 m out, onto another road that passes over it without a junction, and claims 8 m: a car stays
    /// on its own road, as it can't get onto the other. Slowly, on foot, or fast where no road goes (a track over a hill) nothing is pulled.
    func testFastCarStaysOnTheRoadItCanReach() {
        let bend = (0...30).map { k -> (Int64, Double, Double) in let a = Double(k) * .pi / 30; return (Int64(k), 150 * sin(a), 150 * (1 - cos(a))) }
        let ramp = way(1, .road, [(100, -600, 0)] + bend + [(101, -600, 300)])
        let over = way(2, .road, [(200, 400, -200), (201, 195, 150), (202, 400, 500)])   // touches the bend's outside, 45 m away
        func share(_ g: RoadGraph, _ mode: TravelMode, speed: Double, out: Double, on id: Int64) -> Double {
            var pts: [FilteredPoint] = [], t = 0.0
            func add(_ n: Double, _ e: Double) {
                let c = Geo.offset(lat: 52.37, lon: 4.90, north: n, east: e)
                pts.append(FilteredPoint(t: t0.addingTimeInterval(t), lat: c.lat, lon: c.lon, rawLat: c.lat, rawLon: c.lon, hAcc: 8, speed: speed, kind: .moving)); t += 20 / speed
            }
            for k in 0..<30 { add(Double(k) * 20 - 600, 0) }
            for k in 0...23 { let a = Double(k) * .pi / 23, r = 150 + out * sin(a); add(r * sin(a), 150 - r * cos(a)) }
            for k in 1..<30 { add(Double(-k) * 20, 300) }
            let m = MapMatcher.match(pts, graph: g, modes: [whole(mode, pts)]).filter { $0.confidence >= MapMatcher.confident && $0.start < $0.end }
            let top = pts[30...53]
            return Double(top.filter { p in m.contains { $0.wayId == id && $0.start <= p.t && p.t <= $0.end } }.count) / Double(top.count)
        }
        let g = RoadGraph(ways: [ramp, over])
        XCTAssertGreaterThan(share(g, .car, speed: 20, out: 45, on: 1), 0.95)
        XCTAssertEqual(share(g, .car, speed: 20, out: 45, on: 2), 0)
        XCTAssertLessThan(share(g, .car, speed: 5, out: 45, on: 1), 0.7)
        XCTAssertLessThan(share(g, .walk, speed: 1.4, out: 45, on: 1), 0.7)
        XCTAssertLessThan(share(g, .car, speed: 20, out: 150, on: 1), 0.7)   // farther out than GPS drifts: it did leave the road
    }

    /// Poor GPS beside the streets on a bike or in a car: the line keeps to the streets and none of it counts as passed. Fixes are
    /// (seconds, north, east, accuracy, speed); the road runs 600 m north, then 600 m east.
    func testPoorGPSOnWheelsKeepsToTheStreets() {
        let g = RoadGraph(ways: [way(1, .road, [(1, 0, 0), (2, 600, 0)]), way(2, .road, [(2, 600, 0), (3, 600, 600)])])
        let ways = Dictionary(uniqueKeysWithValues: g.ways.map { ($0.id, $0) })
        typealias Fix = (t: Double, n: Double, e: Double, acc: Double, v: Double)
        func off(_ fixes: [Fix], _ mode: TravelMode) -> (line: Double, m: [MatchedStretch], hits: Int) {   // farthest the line lies from the road
            let pts = fixes.map { f -> FilteredPoint in
                let c = Geo.offset(lat: 52.37, lon: 4.90, north: f.n, east: f.e)
                return FilteredPoint(t: t0.addingTimeInterval(f.t), lat: c.lat, lon: c.lon, rawLat: c.lat, rawLon: c.lon, hAcc: f.acc, speed: f.v, kind: f.acc > 65 ? .rough : .moving)
            }
            let trip = Trip(points: pts, start: pts[0].t, end: pts[pts.count - 1].t, distance: 1, movingTime: 1), modes = [whole(mode, pts)]
            let m = MapMatcher.match(pts, graph: g, modes: modes)
            let line = TripLines.snapped(trip, smoothed: [:], matches: m, ways: ways).coords
            var far = 0.0
            for (a, b) in zip(line, line.dropFirst()) {
                for k in 0...20 {
                    let f = Double(k) / 20
                    far = max(far, g.candidates(lat: a.lat + f * (b.lat - a.lat), lon: a.lon + f * (b.lon - a.lon), radius: 200).first?.distance ?? 200)
                }
            }
            return (far, m, Coverage.hits(m.filter { $0.start == $0.end }, modes: modes, graph: g).count)
        }
        let east = (0..<20).map { Fix(200 + Double($0) * 5, 602, 200 + Double($0) * 20, 5, 4) }
        // A drive starts with one fair fix, then only rough ones, up to 60 m beside the road and across its corner.
        let drive: [Fix] = [(0, 3, 4, 23, -1), (15, 250, 60, 90, -1), (30, 480, 55, 100, -1), (45, 560, 80, 160, -1)] + east
        XCTAssertLessThan(off(drive, .car).line, 8)
        XCTAssertEqual(off(drive, .car).hits, 0)
        // GPS woke where you had been resting and lands round the corner seconds later.
        let corner: [Fix] = [(0, 560, 6, 14, -1), (6, 575, 30, 55, -1), (7, 590, 34, 33, -1), (8, 595, 38, 20, -1)] + (0..<20).map { Fix(12 + Double($0) * 5, 602, 45 + Double($0) * 20, 5, 4) }
        XCTAssertLessThan(off(corner, .car).line, 8)
        // A ride drifts to 40 m beside the street while its accuracy fades, then snaps back.
        let good = (0..<20).map { Fix(Double($0) * 5, Double($0) * 10, 2, 5, 4) }
        let drift = (0..<18).map { k -> Fix in let d = Double(k); return (100 + d * 5, 200 + d * 20, 2 + 2.2 * d, 16 + 1.5 * d, -1) }
        XCTAssertLessThan(off(good + drift + east, .bike).line, 8)
        // A walk may cross a square; a fix that says it is good is believed; so is one farther off than it may be.
        XCTAssertFalse(off(good + drift + east, .walk).m.contains { $0.start == $0.end })
        XCTAssertFalse(off(good + drift.map { Fix($0.t, $0.n, $0.e, 6, 4) } + east, .bike).m.contains { $0.start == $0.end })
        XCTAssertFalse(off(good + drift.map { Fix($0.t, $0.n, $0.e * 2, $0.acc, -1) } + east, .bike).m.contains { $0.start == $0.end })
    }

    /// (seconds, north, east) fixes, matched and drawn on `g`.
    private func drawn(_ f: [(Double, Double, Double)], _ mode: TravelMode, speed: Double, on g: RoadGraph, smoothed: Bool = false, poor: Range<Int> = 0..<0) -> (m: [MatchedStretch], line: [(north: Double, east: Double)]) {
        let pts = f.enumerated().map { (k, x) -> FilteredPoint in
            let (t, n, e) = x, vague = poor.contains(k)
            let c = Geo.offset(lat: 52.37, lon: 4.90, north: n, east: e)
            return FilteredPoint(t: t0.addingTimeInterval(t), lat: c.lat, lon: c.lon, rawLat: c.lat, rawLon: c.lon, hAcc: vague ? 21 : 8, speed: vague ? -1 : speed, kind: .moving)
        }
        let m = MapMatcher.match(pts, graph: g, modes: [whole(mode, pts)])
        let trip = Trip(points: pts, start: pts[0].t, end: pts.last!.t, distance: 1, movingTime: 1)
        let spots: [Date: (lat: Double, lon: Double)] = smoothed ? Dictionary(uniqueKeysWithValues: pts.map { ($0.t, (lat: $0.lat, lon: $0.lon)) }) : [:]
        let line = TripLines.snapped(trip, smoothed: spots, matches: m, ways: Dictionary(uniqueKeysWithValues: g.ways.map { ($0.id, $0) }), modes: [whole(mode, pts)]).coords
        let k = 111_320 * cos(52.37 * Double.pi / 180)
        return (m, line.map { (north: ($0.lat - 52.37) * 111_320, east: ($0.lon - 4.90) * k) })
    }

    /// GPS puts a few fixes of a bike ride on another street and comes back: that street was never yours.
    func testStreetWhereGPSJumpedToIsLeftOut() {
        let g = RoadGraph(ways: [way(1, .road, [(1, 0, 0), (2, 600, 0)]), way(2, .road, [(3, 0, 150), (4, 600, 150)])])
        let ride = (0..<60).map { k -> (Double, Double, Double) in (Double(k) * 2, Double(k) * 10, (30...33).contains(k) ? 150 : 0) }
        XCTAssertFalse(drawn(ride, .bike, speed: 5, on: g).m.contains { $0.wayId == 2 })
        // Really going there takes time, and stays.
        let first = (0..<20).map { k -> (Double, Double, Double) in (Double(k) * 2, Double(k) * 10, 0) }
        let then = (0..<20).map { k -> (Double, Double, Double) in (80 + Double(k) * 2, 200 + Double(k) * 10, 150) }
        XCTAssertTrue(drawn(first + then, .bike, speed: 5, on: g).m.contains { $0.wayId == 2 })
    }

    /// A walk that GPS puts 25 m beside the street, as long as the street itself, was on it. A short cut across a corner is not.
    func testWalkBesideAStreetIsOnIt() {
        let straight = RoadGraph(ways: [way(1, .road, [(1, 0, 0), (2, 600, 0)])])
        let beside = (0..<100).map { k -> (Double, Double, Double) in (Double(k) * 4, Double(k) * 6, (35...62).contains(k) ? 25 : 0) }
        XCTAssertLessThan(drawn(beside, .walk, speed: 1.5, on: straight).line.map { abs($0.east) }.max()!, 8)
        let corner = RoadGraph(ways: [way(1, .road, [(1, 0, 0), (2, 300, 0)]), way(2, .road, [(2, 300, 0), (3, 300, 300)])])
        let up = (0..<30).map { k -> (Double, Double, Double) in (Double(k) * 4, Double(k) * 6, 0) }
        let across = (0..<28).map { k -> (Double, Double, Double) in (120 + Double(k) * 4, 180 + Double(k) * 4.3, Double(k) * 4.3) }
        let on = (0..<30).map { k -> (Double, Double, Double) in (232 + Double(k) * 4, 300, 120 + Double(k) * 6) }
        XCTAssertFalse(drawn(up + across + on, .walk, speed: 1.5, on: corner).line.contains { hypot($0.north - 300, $0.east) < 20 })
    }

    /// On foot nobody gets 130 m on in 10 s: the fixes in such a jump are left out, and the line goes straight on to where you were again,
    /// not round by the streets, which takes longer than you had. On a bike it may be true.
    func testJumpOnFootIsLeftOut() {
        let round = RoadGraph(ways: [way(1, .road, [(1, 0, 0), (2, 0, -45), (3, 100, -45), (4, 100, 0)])])
        let before = (0..<10).map { k -> (Double, Double, Double) in (Double(k) * 5, 0, 60 - Double(k) * 6) }
        let wrong: [(Double, Double, Double)] = [(50, -10, 25), (60, -20, 35), (70, -30, 40)]
        let after = (0..<10).map { k -> (Double, Double, Double) in (80 + Double(k) * 5, 100, Double(k) * 6) }
        func south(_ mode: TravelMode) -> (north: Double, east: Double) {
            let line = drawn(before + wrong + after, mode, speed: 1.4, on: round, smoothed: true).line
            return (line.map(\.north).min()!, line.map(\.east).min()!)
        }
        XCTAssertGreaterThan(south(.walk).north, -9)
        XCTAssertGreaterThan(south(.walk).east, -20)
        XCTAssertLessThan(south(.bike).north, -25)
    }

    /// Between buildings the fixes come without a speed: right beside a path that leads onto your street the line takes that path; across a
    /// square, away from the path around it, it stays as recorded.
    func testPoorFixesBesideAPathFollowIt() {
        let g = RoadGraph(ways: [way(1, .foot, [(1, 0, -50), (2, 0, 0)]), way(2, .road, [(2, 0, 0), (3, 0, 150)])])
        let street = (0..<12).map { k -> (Double, Double, Double) in (40 + Double(k) * 8, 0, 5 + Double(k) * 11) }
        let beside: [(Double, Double, Double)] = [(0, 11, -46), (12, 12, -32), (24, 10, -18), (32, 11, -8)]
        let line = drawn(beside + street, .walk, speed: 1.4, on: g, smoothed: true, poor: 0..<4).line
        XCTAssertTrue(line.dropFirst().allSatisfy { abs($0.north) < 4 }, "\(line)")
        let square = beside.map { ($0.0, $0.1 + 14, $0.2) }
        XCTAssertGreaterThan(drawn(square + street, .walk, speed: 1.4, on: g, smoothed: true, poor: 0..<4).line.map(\.north).max()!, 20)
    }

    /// GPS put a bus up to 100 m beside its road for half a minute, claiming 10 m: a bus is on the road. A car may have left it.
    func testBusFarBesideItsRoadIsOnIt() {
        let straight = RoadGraph(ways: [way(1, .road, [(1, 0, 0), (2, 1000, 0)])])
        let ride = (0..<60).map { k -> (Double, Double, Double) in (Double(k), Double(k) * 14, (20...40).contains(k) ? 100 * sin(Double(k - 20) / 20 * .pi) : 0) }
        XCTAssertLessThan(drawn(ride, .bus, speed: 14, on: straight).line.map { abs($0.east) }.max()!, 8)
        XCTAssertGreaterThan(drawn(ride, .car, speed: 14, on: straight).line.map { abs($0.east) }.max()!, 80)
    }

    /// GPS wakes 70 m off and jumps to the walk a second later: the walk is on its street, the jump along the cross street is not.
    func testJumpAfterGPSWakesIsNoStreet() {
        let w = walk(path: [(0, 0), (600, 0)], speed: 1.4, every: 1, noise: 3, seed: 7, start: t0, doppler: .foot).samples
        let off = Geo.offset(lat: 52.37, lon: 4.90, north: 0, east: -58)
        let wake = Sample(t: t0.addingTimeInterval(-1), lat: off.lat, lon: off.lon, hAcc: 8, speed: 0, course: -1)
        let pts = ([wake] + w).map { (s: Sample) in FilteredPoint(t: s.t, lat: s.lat, lon: s.lon, rawLat: s.lat, rawLon: s.lon, hAcc: s.hAcc, speed: s.speed, kind: .moving, course: s.course) }
        let m = MapMatcher.match(pts, graph: canyon, modes: [ModeStretch(seq: 0, mode: .walk, confidence: 1, start: pts[0].t, end: pts.last!.t)])
        XCTAssertFalse(m.contains { $0.wayId == 3 }, "\(m.map { ($0.wayId, $0.fromM, $0.toM) })")
        XCTAssertGreaterThanOrEqual(share(m, pts, on: 1), 0.95)
    }
}
