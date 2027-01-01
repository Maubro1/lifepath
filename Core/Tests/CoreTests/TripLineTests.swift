import XCTest
@testable import Core

final class TripLineTests: XCTestCase {
    func trip(_ xy: [(Double, Double)], speed: Double = 1) -> Trip {
        let pts = xy.enumerated().map { i, c in
            FilteredPoint(t: Date(timeIntervalSince1970: Double(i) * 10), lat: c.0, lon: c.1, rawLat: c.0, rawLon: c.1, hAcc: 5, speed: speed, kind: .moving)
        }
        return Trip(points: pts, start: pts[0].t, end: pts[pts.count - 1].t, distance: 123, movingTime: 10)
    }

    /// Points at times `ts` (s) with Doppler `speeds` (m/s); kind rough where speed is nil.
    func points(_ ts: [Double], _ speeds: [Double?], north: [Double]? = nil) -> [FilteredPoint] {
        zip(ts, speeds).enumerated().map { i, x in
            let p = Geo.offset(lat: 52, lon: 4, north: north?[i] ?? 0, east: 0)
            return FilteredPoint(t: Date(timeIntervalSince1970: x.0), lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon,
                                 hAcc: x.1 == nil ? 900 : 5, speed: x.1 ?? -1, kind: x.1 == nil ? .rough : .moving)
        }
    }

    func testTopSpeedIgnoresSpikeAndShortStretches() {
        // A 20 min bike ride at 5 m/s with one 24 m/s (87 km/h) spike: despiked, top speed stays a bike's.
        let ts = (0...1200).map(Double.init)
        var v: [Double?] = ts.map { _ in 5 }; v[600] = 24
        XCTAssertEqual(TripLines.topSpeed(points(ts, v)), 5, accuracy: 0.01)
        // A walk to the station (10 min at 1.4) then 20 min of train at 30 m/s: the train decides.
        let walk = (0..<600).map { _ in 1.4 } as [Double?], train = (0..<1200).map { _ in 30.0 } as [Double?]
        XCTAssertEqual(TripLines.topSpeed(points((0..<1800).map(Double.init), walk + train)), 30, accuracy: 0.01)
    }

    func testTopSpeedIsHeldFor15sAndWeighsTime() {
        // Walking with a point every 7 s, then 2 min cycling at 6 m/s with a point every second: 6, whatever the point counts.
        let w = stride(from: 0.0, to: 600, by: 7).map { $0 }, c = (0..<120).map { 600 + Double($0) }
        XCTAssertEqual(TripLines.topSpeed(points(w + c, w.map { _ in 1.4 } + c.map { _ in 6 })), 6, accuracy: 0.01)
        // A city bus: 5 min at 6 m/s with one 20 s run at 14 m/s (50 km/h) between lights counts as 14.
        let ts = (0..<300).map(Double.init)
        XCTAssertEqual(TripLines.topSpeed(points(ts, ts.map { $0 >= 100 && $0 < 120 ? 14 : 6 })), 14, accuracy: 0.01)
        // 8 s at 14 is too short to hold for 15 s: (8 × 14 + 7 × 6) / 15.
        XCTAssertEqual(TripLines.topSpeed(points(ts, ts.map { $0 >= 100 && $0 < 108 ? 14 : 6 })), (8 * 14 + 7 * 6) / 15.0, accuracy: 0.01)
        // A 10 s trip: its mean.
        XCTAssertEqual(TripLines.topSpeed(points((0...10).map(Double.init), (0...10).map { _ in 2 })), 2, accuracy: 0.01)
    }

    func testTopSpeedOfRoughTrainRunIsEndToEnd() {
        // Only rough fixes, 10 km in 300 s: 33.3 m/s; no known speed at all is -1.
        XCTAssertEqual(TripLines.topSpeed(points([0, 150, 300], [nil, nil, nil], north: [0, 5000, 10_000])), 10_000 / 300, accuracy: 0.5)
        XCTAssertEqual(TripLines.topSpeed(points([0, 10], [-1, -1])), 0, "no Doppler: positions decide (here, standing still)")
        // A city car ride with no Doppler (accuracy above 20 m): 1 min at 14 m/s from positions, every 5 s.
        let ts = stride(from: 0.0, through: 60, by: 5).map { $0 }
        XCTAssertEqual(TripLines.topSpeed(points(ts, ts.map { _ in -1 }, north: ts.map { $0 * 14 })), 14, accuracy: 0.1)
    }

    func testBoundingBoxCoversAllPoints() {
        let line = TripLines.make(trip([(50, 4), (50.001, 4.002), (49.999, 4.001), (50.0005, 3.999)]))
        XCTAssertEqual(line.minLat, 49.999); XCTAssertEqual(line.maxLat, 50.001)
        XCTAssertEqual(line.minLon, 3.999); XCTAssertEqual(line.maxLon, 4.002)
        XCTAssertEqual(line.distance, 123)
    }

    func testCoarseLineKeepsCorners() {
        // north 0.01 deg (~1.1 km) then east, corner every point-step 0.0001
        let up = (0...100).map { (50 + Double($0) * 0.0001, 4.0) }
        let right = (1...100).map { (50.01, 4 + Double($0) * 0.0001) }
        let line = TripLines.make(trip(up + right))
        XCTAssertTrue(line.coords.contains { Geo.distance($0.lat, $0.lon, 50.01, 4.0) < 15 })
    }

    func testVertexCountShrinks() {
        let pts = (0..<1000).map { (50 + Double($0) * 0.00001, 4 + sin(Double($0)) * 0.000001) }
        XCTAssertLessThan(TripLines.make(trip(pts)).coords.count, 20)
    }

    func testShortTripKeepsTwoPoints() {
        XCTAssertEqual(TripLines.make(trip([(50, 4), (50.0001, 4)])).coords.count, 2)
    }

    /// Standing on the platform with GPS, then riding without any: the ride has the speed of the way it covered, not that of the platform.
    func testUnknownSpeedIsTheWayCovered() {
        let ride = (0..<60).map { i in Geo.offset(lat: 50, lon: 4, north: Double(max(0, i - 40)) * 300, east: 0) }
        var t = trip(ride.map { ($0.lat, $0.lon) }, speed: 0)
        for i in t.points.indices { t.points[i].t = Date(timeIntervalSince1970: Double(i) * 10); if i > 40 { t.points[i].speed = -1; t.points[i].kind = .rough } }
        let v = TripLines.speeds(t.points, t.points.map { ($0.lat, $0.lon) })
        XCTAssertEqual(v[20], 0); XCTAssertEqual(v[55], 30, accuracy: 1)
        XCTAssertEqual(TripLines.make(t).coords.last!.speed, 30, accuracy: 1)
    }

    func testSnappedFollowsWay() {
        // Points wobble 6 m north of a straight way; a confident stretch over all of them draws the way instead.
        let pts = (0...10).map { i -> (Double, Double) in let p = Geo.offset(lat: 50, lon: 4, north: 6, east: Double(i) * 20); return (p.lat, p.lon) }
        let t = trip(pts)
        let way = Way(id: 1, kind: .road, name: nil, oneway: false, nodes: [1, 2],
                      coords: [Geo.offset(lat: 50, lon: 4, north: 0, east: 0), Geo.offset(lat: 50, lon: 4, north: 0, east: 200)])
        let m = MatchedStretch(seq: 0, wayId: 1, fromM: 0, toM: 200, confidence: 0.9, start: t.start, end: t.end)
        let line = TripLines.snapped(t, smoothed: [:], matches: [m], ways: [1: way])
        XCTAssertTrue(line.coords.allSatisfy { Geo.distance($0.lat, $0.lon, 50, $0.lon) < 1 }, "\(line.coords)")
    }

    func testSnappedKeepsUnmatched() {
        let pts = (0...10).map { i -> (Double, Double) in let p = Geo.offset(lat: 50, lon: 4, north: 6, east: Double(i) * 20); return (p.lat, p.lon) }
        let t = trip(pts)
        XCTAssertEqual(TripLines.snapped(t, smoothed: [:], matches: [], ways: [:]), TripLines.make(t))
    }

    /// A lone rough fix 700 m off a tram ride (21 Nov 2026) is drawn where the smoother put it, not as a spike.
    func testRoughFixDrawnAtItsSmoothedPosition() {
        var t = trip((0...10).map { i in let p = Geo.offset(lat: 50, lon: 4, north: 0, east: Double(i) * 50); return (p.lat, p.lon) })
        let off = Geo.offset(lat: 50, lon: 4, north: 700, east: 250)
        t.points[5].lat = off.lat; t.points[5].lon = off.lon; t.points[5].kind = .rough; t.points[5].hAcc = 2000
        let smoothed = Dictionary(uniqueKeysWithValues: t.points.indices.map { i in
            (t.points[i].t, (lat: 50.0, lon: Geo.offset(lat: 50, lon: 4, north: 0, east: Double(i) * 50).lon))
        })
        let line = TripLines.snapped(t, smoothed: smoothed, matches: [], ways: [:])
        XCTAssertTrue(line.coords.allSatisfy { Geo.distance($0.lat, $0.lon, 50, $0.lon) < 1 }, "no spike: \(line.coords)")
    }

    /// The smoother moved the path 20 m on along the street it joins and leaves: no spur up the street and back at either end.
    func testStreetPieceStartsWhereTheRecordedPathReachesIt() {
        func at(_ n: Double, _ e: Double) -> (lat: Double, lon: Double) { Geo.offset(lat: 48.2, lon: 16.37, north: n, east: e) }
        let street = Way(id: 1, kind: .road, name: nil, oneway: false, nodes: [1, 2], coords: [at(0, 0), at(300, 0)])
        let path = [at(30, -40), at(30, -20)] + (3...12).map { at(Double($0) * 20, 0) } + [at(210, 20), at(210, 40)]
        let t = trip(path), smoothed = Dictionary(uniqueKeysWithValues: zip(t.points.map(\.t), path))
        let m = MatchedStretch(seq: 0, wayId: 1, fromM: 10, toM: 240, confidence: 1, start: t.points[2].t, end: t.points[11].t)
        let line = TripLines.snapped(t, smoothed: smoothed, matches: [m], ways: [1: street]).coords
        let length = zip(line, line.dropFirst()).reduce(0) { $0 + Geo.distance($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon) }
        XCTAssertEqual(length, 40 + 180 + 40, accuracy: 3)
    }

    /// Guesses from the phone masts while you stand still are no way out and back; the same fixes on the way to somewhere else are kept.
    func testMastGuessesWhileStandingAreNotDrawn() {
        func reach(_ fixes: [(e: Double, acc: Double)]) -> Double {   // how far east the line goes
            var t = trip(fixes.map { let p = Geo.offset(lat: 50, lon: 4, north: 0, east: $0.e); return (p.lat, p.lon) })
            for (i, f) in fixes.enumerated() where f.acc > 65 { t.points[i].kind = .rough; t.points[i].hAcc = f.acc }
            let smoothed = Dictionary(uniqueKeysWithValues: t.points.map { ($0.t, (lat: $0.lat, lon: $0.lon)) })
            return TripLines.snapped(t, smoothed: smoothed, matches: [], ways: [:]).coords.map { Geo.distance(50, 4, 50, $0.lon) }.max()!
        }
        let walk = [(e: 0.0, acc: 10.0), (20, 10), (40, 10)]
        XCTAssertLessThan(reach(walk + [(100, 130), (300, 700), (680, 750)]), 41)             // the trip ends on them
        XCTAssertLessThan(reach(walk + [(300, 700), (680, 750), (45, 10), (60, 10)]), 61)      // back at the same spot
        XCTAssertGreaterThan(reach(walk + [(300, 100), (680, 100)]), 600)                      // farther than they may be off
        XCTAssertGreaterThan(reach(walk + [(300, 700), (680, 750), (1000, 10)]), 900)          // on the way
    }

    /// Forty minutes indoors on the masts, 80 m from where GPS last had you, with one guess farther off than it says: one stay.
    func testMastGuessesDuringALongStayAreNotDrawn() {
        func reach(_ guesses: [Double], minutes: Double) -> Double {
            let east = [0.0, 20, 40] + guesses + [120, 125]
            var t = trip(east.map { let p = Geo.offset(lat: 50, lon: 4, north: 0, east: $0); return (p.lat, p.lon) })
            for i in east.indices {
                let g = i >= 3 && i < 3 + guesses.count
                t.points[i].hAcc = g ? 900 : 10; if g { t.points[i].kind = .rough }
                t.points[i].t = Date(timeIntervalSince1970: i < 3 ? Double(i) * 10 : g ? 30 + Double(i - 2) * minutes * 60 / Double(guesses.count + 1) : 30 + minutes * 60 + Double(i) * 10)
            }
            let smoothed = Dictionary(uniqueKeysWithValues: t.points.map { ($0.t, (lat: $0.lat, lon: $0.lon)) })
            return TripLines.snapped(t, smoothed: smoothed, matches: [], ways: [:]).coords.map { Geo.distance(50, 4, 50, $0.lon) }.max()!
        }
        XCTAssertLessThan(reach([500, 300, 1400, 600], minutes: 40), 130)
        XCTAssertGreaterThan(reach([500, 300, 1400, 600], minutes: 2), 1000)     // 80 m on in 2 minutes: under way
        XCTAssertGreaterThan(reach([500, 1400, 1300, 600], minutes: 40), 1000)   // half of them too far: you were there
        XCTAssertGreaterThan(reach([500, 300, 2500, 600], minutes: 40), 1000)    // far beyond what it may be off
    }

    func testJoinedLinesTouch() {
        func line(_ a: Double, _ b: Double, _ lat: Double) -> TripLine {
            TripLine(start: Date(timeIntervalSince1970: a), end: Date(timeIntervalSince1970: b), minLat: lat, maxLat: lat, minLon: 5, maxLon: 5, distance: 1,
                     coords: [(lat, 5, 1), (lat, 5.1, 1)])
        }
        let out = TripLines.joined([line(0, 100, 52), line(100, 200, 52.001), line(300, 400, 53)])
        XCTAssertEqual(out.map(\.coords.count), [3, 2, 2])   // only the pieces of one journey
        XCTAssertEqual(out[0].coords.last?.lat, 52.001)
        XCTAssertEqual(TripLines.joined([line(0, 100, 52), line(102, 200, 52.001)]).map(\.coords.count), [3, 2])   // no time for a rest between
    }
}
