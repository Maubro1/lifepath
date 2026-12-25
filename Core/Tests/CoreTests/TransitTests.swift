import XCTest
@testable import Core

final class TransitTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ east: Double, _ north: Double = 0) -> (lat: Double, lon: Double) { Geo.offset(lat: 52, lon: 5, north: north, east: east) }

    /// A straight east-west line with stops every 2 km from 0 to 10 km.
    func line(_ id: Int64, _ mode: TravelMode = .train, north: Double = 0, reversed: Bool = false) -> Route {
        var stops = (0...5).map { k in Route.Stop(id: id * 100 + Int64(k), lat: at(Double(k) * 2000, north).lat, lon: at(Double(k) * 2000, north).lon) }
        var path = stride(from: 0.0, through: 10_000, by: 250).map { at($0, north) }
        if reversed { stops.reverse(); path.reverse() }
        return Route(id: id, mode: mode, stops: stops, path: path)
    }

    /// A ride east from `from` to `to` metres, fixes every 10 s at 25 m/s with `offset` north of the track; `gap` drops fixes between.
    func ride(_ from: Double, _ to: Double, offset: Double = 15, gap: ClosedRange<Double>? = nil) -> [FilteredPoint] {
        stride(from: from, through: to, by: 250).enumerated().compactMap { i, e in
            if let gap, gap.contains(e) { return nil }
            let p = at(e, offset)
            return FilteredPoint(t: t0 + Double(i) * 10, lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon, hAcc: 20, speed: 25, kind: .moving)
        }
    }

    /// A piece of a ride from `from` to `to` metres, its fixes starting `after` seconds past t0.
    func piece(_ from: Double, _ to: Double, after: Double, walkBefore: Bool = false, walkAfter: Bool = false, joins: Bool = true) -> Transit.Piece {
        Transit.Piece(points: ride(from, to).map { var p = $0; p.t += after; return p }, walkBefore: walkBefore, walkAfter: walkAfter, joins: joins)
    }

    func testRideFromTheFirstStop() {
        // A terminus sits on the track's first vertex: the stretch starts at 0 m instead of trapping.
        let s = Transit.stretch(line(1), from: 0, to: 2, start: t0, end: t0 + 300)
        XCTAssertEqual(s.fromM, 0); XCTAssertEqual(s.toM, 4000, accuracy: 1)
    }

    func testBusBoardedAFewStepsFromTheStopMatches() {
        // Boarding 60 m from the stop is this bus when the ride follows its track; 120 m is not, for a tram neither.
        func bus(off: Double, _ mode: TravelMode = .bus, strays: Int = 0) -> Bool {
            var r = ride(2000, 6000)
            for i in 0...strays { let p = at(2000 + Double(i) * 250, i == 0 ? off : 90); r[i].lat = p.lat; r[i].lon = p.lon }
            return Transit.match(r, routes: [line(1, mode)]) != nil
        }
        XCTAssertTrue(bus(off: 60)); XCTAssertFalse(bus(off: 120)); XCTAssertFalse(bus(off: 120, .tram))
        // A quarter of the fixes off the track: fine from the stop itself, too much from 60 m away.
        XCTAssertTrue(bus(off: 10, strays: 4)); XCTAssertFalse(bus(off: 60, strays: 4))
    }

    func testLinksPiecesAcrossAGap() throws {
        // Boarded at 2 km, no signal from 4.5 to 6 km for 5 minutes, alighted at 8 km: one ride, drawn without a gap.
        let out = Transit.link([piece(2000, 4500, after: 0, walkBefore: true), piece(6000, 8000, after: 400, walkAfter: true)], routes: [line(1)])
        XCTAssertEqual(out.map(\.piece), [0, 1])
        XCTAssertEqual(out[0].stretch.fromM, 2000, accuracy: 1)
        XCTAssertEqual(out[0].stretch.toM, out[1].stretch.fromM, accuracy: 1e-9)   // the first share runs on across the gap
        XCTAssertEqual(out[1].stretch.toM, 8000, accuracy: 1)
        XCTAssertEqual(out[0].stretch.wayId, -1)
    }

    func testStationPassedAtSpeedIsNoEnd() throws {
        // The second piece ends right at the 6 km station without stopping: the ride runs on to 8 km.
        let out = Transit.link([piece(2000, 4500, after: 0, walkBefore: true), piece(4750, 6000, after: 200),
                                piece(6250, 8000, after: 300, walkAfter: true)], routes: [line(1)])
        XCTAssertEqual(out.map(\.piece), [0, 1, 2])
        XCTAssertEqual(out[2].stretch.toM, 8000, accuracy: 1)
    }

    func testPieceSnappedOnABlipIsRelinked() throws {
        // The first piece alone runs station to station (1 to 3), but passes the 6 km station at speed: it joins the next piece.
        let out = Transit.link([piece(2000, 6000, after: 0, walkBefore: true), piece(6250, 8000, after: 200, walkAfter: true)], routes: [line(1)])
        XCTAssertEqual(out.map(\.piece), [0, 1])
        XCTAssertEqual(out[1].stretch.toM, 8000, accuracy: 1)
        // A piece settled at both ends is its own ride; the next one, starting 250 m past the station, stays unsnapped.
        XCTAssertEqual(Transit.link([piece(2000, 6000, after: 0, walkBefore: true, walkAfter: true), piece(6250, 8000, after: 200, walkAfter: true)],
                                    routes: [line(1)]).map(\.piece), [0])
    }

    func testRoughEndsAnchoredOnThePlatform() throws {
        // The ride's first and last fixes are 400 m past the stations (rough, late); you stood on the platforms just before and after.
        var p = piece(2400, 7600, after: 60)
        let at = { (e: Double, t: Double) -> FilteredPoint in
            let c = self.at(e, 5); return FilteredPoint(t: self.t0 + t, lat: c.lat, lon: c.lon, rawLat: c.lat, rawLon: c.lon, hAcc: 10, speed: 0, kind: .still)
        }
        p.lead = at(2000, 0); p.tail = at(8000, 400)
        let out = Transit.link([p], routes: [line(1)])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].stretch.fromM, 2000, accuracy: 1)
        XCTAssertEqual(out[0].stretch.toM, 8000, accuracy: 1)
        XCTAssertEqual(out[0].stretch.start, p.points[0].t)   // shares keep the trip's own times, so the line finds them
        XCTAssertTrue(Transit.link([piece(2400, 7600, after: 60)], routes: [line(1)]).isEmpty)   // without anchors: no station near either end
    }

    /// The first precise fix after the platform came from the train, already 400 m past the station.
    func testRideStartsWhereYouLastStood() throws {
        let fix = { (e: Double, t: Double) -> FilteredPoint in
            let c = self.at(e, 5); return FilteredPoint(t: self.t0 + t, lat: c.lat, lon: c.lon, rawLat: c.lat, rawLon: c.lon, hAcc: 10, speed: -1, kind: .moving)
        }
        let before = [fix(2000, -400), fix(2010, -330), fix(2015, -300), fix(2300, -10), fix(2400, 0)]
        XCTAssertEqual(Transit.stood(before)?.t, before[2].t)
        XCTAssertNil(Transit.stood(Array(before[3...])))
        var p = piece(2650, 7600, after: 10, walkAfter: true)
        p.lead = before.last; p.tail = fix(8000, 400)
        XCTAssertTrue(Transit.link([p], routes: [line(1)]).isEmpty)
        p.stoodBefore = Transit.stood(before)
        let out = Transit.link([p], routes: [line(1)])
        XCTAssertEqual(try XCTUnwrap(out.first).stretch.fromM, 2000, accuracy: 1)
        XCTAssertEqual(out[0].stretch.toM, 8000, accuracy: 1)
    }

    func testImpossibleGapOrStayIsNotLinked() {
        // 1.5 km further only 1 s later is no train; a stay between pieces (joins false) ends the chain.
        XCTAssertTrue(Transit.link([piece(2000, 4500, after: 0, walkBefore: true), piece(7000, 8000, after: 101, walkAfter: true)],
                                   routes: [line(1)]).isEmpty)
        XCTAssertTrue(Transit.link([piece(2000, 4500, after: 0, walkBefore: true), piece(6000, 8000, after: 400, walkAfter: true, joins: false)],
                                   routes: [line(1)]).isEmpty)
    }

    func testMatchesOrderedStops() throws {
        let m = try XCTUnwrap(Transit.match(ride(2000, 8000), routes: [line(1)]))
        XCTAssertEqual(m.route.id, 1)
        XCTAssertEqual(m.from, 1); XCTAssertEqual(m.to, 4)
        // The drawn path is the track between the two stations: on the line, from 2 to 8 km.
        XCTAssertTrue(m.path.allSatisfy { abs(Geo.distance($0.lat, $0.lon, 52, $0.lon)) < 1 })
        XCTAssertLessThan(Geo.distance(m.path[0].lat, m.path[0].lon, at(2000).lat, at(2000).lon), 10)
        XCTAssertLessThan(Geo.distance(m.path.last!.lat, m.path.last!.lon, at(8000).lat, at(8000).lon), 10)
    }

    func testOppositeDirectionRejected() {
        // The same stations in the other order: a relation for the other direction does not match.
        XCTAssertNil(Transit.match(ride(2000, 8000), routes: [line(1, reversed: true)]))
    }

    func testStationIsAsWideAsAStation() {
        // Boarding noticed 200 m from the route's stop still counts (two of the owner's fast-tram rides), 300 m does not.
        XCTAssertNotNil(Transit.match(ride(2200, 8000), routes: [line(1)]))
        XCTAssertNil(Transit.match(ride(2300, 8000), routes: [line(1)]))
    }

    func testRoughFixesRuleOutADetour() throws {
        // Two lines join the same stations, one over a 5 km detour: rough fixes 200 m off the straight track settle it; it was a tie.
        var detour = line(2)
        detour.path = detour.path[...8] + stride(from: 2000.0, through: 8000, by: 250).map { at($0, 5000) } + detour.path[32...]
        detour.stops = [detour.stops[1], detour.stops[4]]
        let p = ride(2000, 8000, offset: 0).enumerated().map { i, q in
            guard i > 0, i < 24 else { return q }
            var r = q; let c = at(2000 + Double(i) * 250, 200); r.lat = c.lat; r.lon = c.lon; r.kind = .rough; r.hAcc = 1414; r.speed = -1; return r
        }
        XCTAssertEqual(try XCTUnwrap(Transit.match(p, routes: [line(1), detour])).route.id, 1)
        XCTAssertNil(Transit.match(p, routes: [detour]))
    }

    func testAPlatformPastTheNextPieceIsNotThisPiecesEnd() {
        // A false stop halfway cut the ride; both pieces found the same platforms and each claimed the whole ride.
        func stand(_ e: Double, _ t: Double) -> FilteredPoint {
            let c = at(e, 5); return FilteredPoint(t: t0 + t, lat: c.lat, lon: c.lon, rawLat: c.lat, rawLon: c.lon, hAcc: 10, speed: 0, kind: .still)
        }
        var a = piece(2400, 4500, after: 60), b = piece(5000, 7600, after: 200)
        a.lead = stand(2000, 0); a.tail = stand(8000, 400); b.lead = stand(2000, 0); b.tail = stand(8000, 400)
        let out = Transit.link([a, b], routes: [line(1)])
        XCTAssertEqual(out.map(\.piece), [0, 1])
        XCTAssertEqual(out[0].stretch.toM, out[1].stretch.fromM, accuracy: 1e-9)
        XCTAssertEqual(out.map { $0.stretch.toM - $0.stretch.fromM }.reduce(0, +), 6000, accuracy: 5)
    }

    func testOffTrackRejected() {
        // Fixes 400 m away from the track (a motorway beside it) are not this train.
        XCTAssertNil(Transit.match(ride(2000, 8000, offset: 400), routes: [line(1)]))
    }

    func testSharedTrackPicksStopsPassed() throws {
        // Two lines on one track; the express stops only at the ends, the local one at every station. A ride that halts
        // nowhere between still fits both; the one whose path matches is chosen, never nil for identical tracks.
        let express = Route(id: 2, mode: .train, stops: [line(1).stops[1], line(1).stops[4]], path: line(1).path)
        let m = try XCTUnwrap(Transit.match(ride(2000, 8000), routes: [line(1), express]))
        XCTAssertTrue([1, 2].contains(m.route.id))
    }

    func testSignalGapBetweenStations() throws {
        // A metro: fixes only near the two stations, none in between; ends at stations is enough.
        let m = try XCTUnwrap(Transit.match(ride(2000, 8000, gap: 2300...7700), routes: [line(3, .train)]))
        XCTAssertEqual(m.from, 1); XCTAssertEqual(m.to, 4)
    }

    func testBusNeedsCloseStops() {
        // A bus route's stops are 40 m wide: a ride starting 150 m from the stop is not this bus.
        let bus = line(4, .bus)
        XCTAssertNil(Transit.match(ride(2150, 8000, offset: 5), routes: [bus]))
        XCTAssertNotNil(Transit.match(ride(2000, 8000, offset: 5), routes: [bus]))
    }

    func testParseRoutesIndexAndGeometry() throws {
        let index = """
        {"elements":[{"type":"relation","id":7,"tags":{"type":"route","route":"train","name":"Utrecht - Amersfoort"},
          "members":[{"type":"node","ref":11,"role":"stop"},{"type":"way","ref":21,"role":""}]}]}
        """
        let i = try OSM.parseRoutes(Data(index.utf8))
        XCTAssertEqual(i.missing, [7]); XCTAssertTrue(i.routes.isEmpty)
        let geom = """
        {"elements":[{"type":"relation","id":7,"tags":{"type":"route","route":"train"},
          "members":[
            {"type":"node","ref":11,"role":"stop","lat":52.0,"lon":5.0},
            {"type":"node","ref":12,"role":"platform","lat":52.0,"lon":5.1},
            {"type":"node","ref":13,"role":"stop_exit_only","lat":52.0,"lon":5.2},
            {"type":"way","ref":22,"role":"","geometry":[{"lat":52.0,"lon":5.2},{"lat":52.0,"lon":5.1}]},
            {"type":"way","ref":21,"role":"","geometry":[{"lat":52.0,"lon":5.0},{"lat":52.0,"lon":5.1}]}]}]}
        """
        let g = try OSM.parseRoutes(Data(geom.utf8))
        let r = try XCTUnwrap(g.routes.first)
        XCTAssertEqual(r.mode, .train)
        XCTAssertEqual(r.stops.map(\.id), [11, 13])                 // stop roles; platforms only when a route has no stops
        XCTAssertEqual(r.path.first?.lon, 5.0); XCTAssertEqual(r.path.last?.lon, 5.2)   // ways joined end to end, reversed as needed
        XCTAssertEqual(r.path.count, 3)
    }

    /// A drive along a road that a bus line shares, but for a loop through a side street (900 m in and out): not that bus. A bus sent
    /// round a closed road, longer than its line, stays one.
    func testADriveThatSkipsTheLinesLoopIsNoBus() {
        let stops = [0.0, 6000].map { Route.Stop(id: Int64($0), lat: at($0).lat, lon: at($0).lon) }
        func fixes(_ corners: [(Double, Double)]) -> [FilteredPoint] {   // every 25 m
            var out: [FilteredPoint] = []
            for (a, b) in zip(corners, corners.dropFirst()) {
                let n = Int(max(abs(b.0 - a.0), abs(b.1 - a.1)) / 25)
                for k in 0..<n {
                    let f = Double(k) / Double(n), p = at(a.0 + f * (b.0 - a.0), a.1 + f * (b.1 - a.1))
                    out.append(FilteredPoint(t: t0 + Double(out.count) * 2, lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon, hAcc: 5, speed: 12, kind: .moving))
                }
            }
            return out
        }
        let straight = [(0.0, 0.0), (6000.0, 0.0)], loop = [(0.0, 0.0), (3000.0, 0.0), (3000.0, 400.0), (3300.0, 400.0), (3300.0, 0.0), (6000.0, 0.0)]
        func bus(_ line: [(Double, Double)]) -> Route { Route(id: 7, mode: .bus, stops: stops, path: line.map { at($0.0, $0.1) }) }
        let long = [(0.0, 0.0), (3000.0, 0.0), (3000.0, 900.0), (3300.0, 900.0), (3300.0, 0.0), (6000.0, 0.0)]
        XCTAssertNil(Transit.match(fixes(straight), routes: [bus(long)]))
        XCTAssertNotNil(Transit.match(fixes(loop), routes: [bus(loop)]))
        XCTAssertNotNil(Transit.match(fixes(loop), routes: [bus(straight)]))
    }

    /// You wait 90 m along the platform and GPS comes back with the train on its way: the ride has the rough fixes since the platform,
    /// starts beside where you stood and ends beside where the walk goes on. A ride GPS woke in keeps its whole track.
    func testARideStartsAndEndsWhereTheWalkHandsOver() {
        func fix(_ t: Double, _ e: Double, _ kind: PointKind = .moving) -> FilteredPoint {
            let p = at(e, 5); return FilteredPoint(t: t0 + t, lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon, hAcc: kind == .rough ? 500 : 10, speed: -1, kind: kind)
        }
        var trip: [FilteredPoint] = [fix(0, 2080), fix(20, 2090), fix(60, 2200, .rough), fix(80, 2700, .rough)]
        for k in 0..<12 { trip.append(fix(100 + Double(k) * 10, 3200 + Double(k) * 400)) }
        trip += [fix(220, 7941), fix(225, 7941), fix(240, 7950)]
        let modes = [ModeStretch(seq: 0, mode: .walk, confidence: 1, start: t0, end: t0 + 20), ModeStretch(seq: 1, mode: .run, confidence: 1, start: t0 + 60, end: t0 + 80),
                     ModeStretch(seq: 2, mode: .train, confidence: 1, start: t0 + 100, end: t0 + 220), ModeStretch(seq: 3, mode: .walk, confidence: 1, start: t0 + 225, end: t0 + 240)]
        let r = line(1), whole = Transit.stretch(r, from: 1, to: 4, start: t0 + 100, end: t0 + 220)
        var m = modes
        let s = Transit.placed(whole, on: r, &m, 2, trip, before: trip[1], after: trip[17])
        XCTAssertEqual(s.start, t0 + 60); XCTAssertEqual(m[2].start, t0 + 60)
        XCTAssertLessThan(m[1].end, m[1].start, "the run was the train")
        XCTAssertEqual(m[0].end, t0 + 20)
        XCTAssertEqual(s.fromM, 2090, accuracy: 5); XCTAssertEqual(s.toM, 7941, accuracy: 5)
        let far = fix(-300, -3000)
        m = [modes[2]]
        XCTAssertEqual(Transit.placed(whole, on: r, &m, 0, Array(trip[4...16]), before: far, after: nil), whole)
    }

    func testStretchAlongTrack() throws {
        let r = line(1)
        let m = try XCTUnwrap(Transit.match(ride(2000, 8000), routes: [r]))
        let s = Transit.stretch(m.route, from: m.from, to: m.to, start: t0, end: t0 + 240)
        XCTAssertEqual(s.wayId, -1)
        XCTAssertEqual(s.fromM, 2000, accuracy: 5); XCTAssertEqual(s.toM, 8000, accuracy: 5)
        XCTAssertEqual(s.confidence, 1)
    }

    func testParseRoutesJoinsUnevenWays() throws {
        // Three ways of 3, 4 and 2 vertices; the first points away from the second, the third is stored backwards.
        let geom = """
        {"elements":[{"type":"relation","id":8,"tags":{"type":"route","route":"tram"},
          "members":[
            {"type":"node","ref":1,"role":"stop","lat":52.0,"lon":5.0},
            {"type":"node","ref":2,"role":"stop","lat":52.0,"lon":5.6},
            {"type":"way","ref":31,"role":"","geometry":[{"lat":52.0,"lon":5.2},{"lat":52.0,"lon":5.1},{"lat":52.0,"lon":5.0}]},
            {"type":"way","ref":32,"role":"","geometry":[{"lat":52.0,"lon":5.2},{"lat":52.0,"lon":5.3},{"lat":52.0,"lon":5.4},{"lat":52.0,"lon":5.5}]},
            {"type":"way","ref":33,"role":"","geometry":[{"lat":52.0,"lon":5.6},{"lat":52.0,"lon":5.5}]}]}]}
        """
        let r = try XCTUnwrap(OSM.parseRoutes(Data(geom.utf8)).routes.first)
        XCTAssertEqual(r.path.map(\.lon), [5.0, 5.1, 5.2, 5.3, 5.4, 5.5, 5.6])   // one run east, no back-and-forth
    }

    /// The real Rotterdam-Utrecht case (2026-11-24): the ride's first fix is a rough one 2 km off and its precise fixes are few, so
    /// only the platform rest before it finds the boarding station; 27 s standing in the arrival station, 95 m off the route's
    /// stop, must not outvote the fixes along the track.
    func testRideAnchoredAtThePlatformAndNotOutvotedByTheStation() throws {
        func fix(_ t: Double, _ e: Double, _ n: Double, _ kind: PointKind, hAcc: Double = 20) -> FilteredPoint {
            let p = at(e, n); return FilteredPoint(t: t0 + t, lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon, hAcc: hAcc, speed: kind == .moving ? 25 : -1, kind: kind)
        }
        let rest = fix(-180, 2000, 40, .still, hAcc: 54)                           // on the platform at the 2 km stop, before the trip
        var ride: [FilteredPoint] = [fix(0, 3500, 2000, .rough, hAcc: 1232)]       // the trip's first fix: 2 km off
        for k in 1...5 { ride.append(fix(Double(k) * 4, 2000 + Double(k) * 100, 10, .moving)) }   // a few good fixes leaving the station
        for k in 1...6 { ride.append(fix(30 + Double(k) * 60, 2500 + Double(k) * 800, 900, .rough, hAcc: 1500)) }
        for k in 0..<27 { ride.append(fix(420 + Double(k), 8000, 95, .moving)) }    // standing in the 8 km station, 95 m off its stop
        XCTAssertNil(Transit.match(ride, routes: [line(1)]), "unanchored: no station near the rough first fix")
        let m = try XCTUnwrap(Transit.match(Transit.anchored([rest] + ride, from: ride[0].t, to: ride.last!.t), routes: [line(1)]))
        XCTAssertEqual(m.from, 1); XCTAssertEqual(m.to, 4)
        XCTAssertEqual(Transit.anchored([rest] + ride, from: ride[0].t, to: ride.last!.t).first, rest, "led by the platform rest")
    }
}
