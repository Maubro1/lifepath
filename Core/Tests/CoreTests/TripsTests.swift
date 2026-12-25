import XCTest
@testable import Core

final class TripsTests: XCTestCase {
    // ~11 m per 0.0001 deg lat; points every 10 s.
    func pt(_ i: Int, dt: Double? = nil, dLat: Double? = nil, kind: PointKind = .moving) -> FilteredPoint {
        let lat = 50 + (dLat ?? Double(i) * 0.0001)
        return FilteredPoint(t: Date(timeIntervalSince1970: dt ?? Double(i) * 10), lat: lat, lon: 4, rawLat: lat, rawLon: 4, hAcc: 5, speed: 1, kind: kind)
    }

    /// A train ride: rough fixes up to 1 km off, between precise ones, stay inside one trip.
    func testRoughDoesNotSplitTrip() {
        var rough = (3..<8).map { pt($0, dLat: 0.0003 + (Double($0 % 2) * 0.009), kind: .rough) }   // ~1 km zigzag
        for i in rough.indices { rough[i].hAcc = 1200 }
        let pts = (0..<3).map { pt($0) } + rough + (8..<11).map { pt($0) }
        let trips = Trips.split(pts)
        XCTAssertEqual(trips.count, 1)
        XCTAssertEqual(trips.first?.points.count, 11)
        let straight = Geo.distance(pts[2].lat, pts[2].lon, pts[8].lat, pts[8].lon)
        XCTAssertLessThan(trips.first?.distance ?? .infinity, 30 + straight * 2)   // the 1 km rough zigzag adds nothing
    }

    /// `Diary.repairRests` moves a rest but keeps its raw position: the smoothed line must still end at the rest, not in the other town.
    func testTripEndsAtACorrectedRest() throws {
        var rest = pt(20, kind: .still); rest.rawLat += 0.4
        let trip = try XCTUnwrap(Trips.split((0..<20).map { pt($0) } + [rest]).first)
        let line = TripSmoother.smooth(trip.points.map { Sample(t: $0.t, lat: $0.rawLat, lon: $0.rawLon, hAcc: $0.hAcc, speed: $0.speed, course: $0.course) })
        XCTAssertEqual(trip.end, rest.t)
        XCTAssertTrue(line.allSatisfy { $0.lat < 50.003 }, "\(line.map(\.lat).max() ?? 0)")
    }

    /// A clock set by hand made LifePath fill in rests during rides: a rest you drove through never cuts the trip.
    func testARestInTheMiddleOfADriveIsIgnored() {
        func drive(_ speed: Double) -> [FilteredPoint] {
            var p = (0..<20).map { i in var q = pt(i, dt: Double(i), dLat: 0.001 + Double(i - 10) * 0.00001 * speed); q.speed = speed; return q }
            p.insert(pt(0, dt: 10.3, dLat: 0.001, kind: .still), at: 11)
            return p
        }
        XCTAssertEqual(Trips.split(drive(11)).count, 1)
        XCTAssertEqual(Trips.split(drive(0.5)).count, 2)   // slow on both sides: a real stop
    }

    /// The same rest, moved onto the fix before it by `RestCheck`, with no speed known: you went on, so it cuts nothing; a real stop does.
    func testARestMovedOntoARideIsIgnored() {
        func ride(_ step: Double) -> [FilteredPoint] {
            var p = (0..<60).map { i in var q = pt(i, dt: Double(i) * 2, dLat: Double(i) * step); q.speed = -1; return q }
            var rest = p[30]; rest.t += 1; rest.kind = .still
            p.insert(rest, at: 31)
            return p
        }
        XCTAssertEqual(Trips.split(ride(0.0001)).count, 1)
        XCTAssertEqual(Trips.split(ride(0.00001)).count, 2)   // 1 m every 2 s: hardly moving
    }

    /// Standing beside the car, GPS out, back 200 m on for a few seconds before the drive: the gap is the drive's, not a walk of its own.
    /// A walk to the car stays a walk, up to the gap.
    func testGapBeforeADriveBelongsToTheDrive() throws {
        func leave(_ walk: Double) -> [FilteredPoint] {
            var p = legs([(300, walk), (20, 0), (600, 20)])
            for i in p.indices where i >= 30 { p[i].t += 200; p[i].lat += 0.0018; p[i].rawLat = p[i].lat }
            return p
        }
        XCTAssertEqual(Trips.split(leave(0)).count, 1)
        let p = leave(1.4), trips = Trips.split(p)
        XCTAssertEqual(trips.map(\.start), [p[0].t, p[29].t])
        XCTAssertEqual(Trips.split(trips[1].points), [trips[1]])   // read on its own, the same trip
    }

    /// A train stops at 9000 m, GPS runs on past the platform and slides back at 5 m/s while it reports standing: no point past the platform is
    /// left, in one read or in pieces, and the walk after it starts there. Walking on at a walk's speed, or getting off farther on, stays.
    func testGPSRunningPastTheStationIsLeftOut() {
        func arrive(back: Double, speed: Double) -> [FilteredPoint] {
            var p: [FilteredPoint] = [], t = 0.0
            func add(_ m: Double, _ v: Double) { p.append(at(t, 52 + m / 111_195, 5)); p[p.count - 1].speed = v }
            for i in 0..<306 { add(Double(i) * 30, 30); t += 1 }   // to 9150 m: 9000 is the platform
            for i in 0..<30 { add(9180 - back * Double(i), speed); t += 1 }
            for i in 0..<300 { add(9180 - back * 30 - 1.4 * Double(i), 1.4); t += 1 }
            return p
        }
        let north = { (trips: [Trip]) -> Double in (trips.flatMap(\.points).map(\.lat).max()! - 52) * 111_195 }
        let p = arrive(back: 6, speed: 0.5), whole = Trips.split(p)
        XCTAssertLessThan(north(whole), 9035)
        XCTAssertEqual(whole.count, 2)
        for size in [50, 311, 317, 330] {
            var carry: [FilteredPoint] = [], got: [Trip] = []
            for start in stride(from: 0, to: p.count, by: size) { got += Trips.split(chunk: Array(p[start..<min(p.count, start + size)]), carry: &carry) }
            XCTAssertEqual(got + Trips.split(carry), whole, "chunk size \(size)")
        }
        XCTAssertEqual(north(Trips.split(arrive(back: 1.4, speed: 1.4))), 9180, accuracy: 1)
        XCTAssertEqual(north(Trips.split(arrive(back: -1.4, speed: 1.4))), 9180 + 1.4 * 30, accuracy: 30)
    }

    /// GPS wakes 90 m off and slides back to the rest you never left: no trip. A walk that then follows starts at the rest.
    func testGPSWakingBesideARestIsNoTrip() {
        var rest = at(0, 52, 5, kind: .still, hAcc: 20)
        let wake = (0..<12).map { i -> FilteredPoint in var q = at(60 + Double(i) * 2, 52 + max(0, 90 - Double(i) * 10) / 111_195, 5); q.speed = i < 3 ? -1 : 0.3; return q }
        var end = rest; end.t = Date(timeIntervalSince1970: 200)
        XCTAssertTrue(Trips.split([rest] + wake + [end]).isEmpty)
        let walk = (0..<30).map { at(90 + Double($0) * 10, 52 - Double($0) * 14 / 111_195, 5) }
        rest.t = Date(timeIntervalSince1970: 10)
        XCTAssertLessThan(Trips.split([rest] + wake + walk)[0].points.map(\.lat).max()!, 52 + 25 / 111_195)
    }

    func testGapSplitsTrip() {
        let pts = (0..<3).map { pt($0) } + (0..<3).map { pt($0, dt: 2000 + Double($0) * 10, dLat: 0.0003 + Double($0) * 0.0001) }
        XCTAssertEqual(Trips.split(pts).map(\.points.count), [3, 3])
    }

    func testJumpSplitsTrip() {
        let pts = (0..<3).map { pt($0) } + (3..<6).map { pt($0, dLat: 0.1 + Double($0) * 0.0001) }
        XCTAssertEqual(Trips.split(pts).map(\.points.count), [3, 3])
    }

    func testStillPointsAreNotTrips() {
        XCTAssertTrue(Trips.split((0..<5).map { pt($0, kind: .still) }).isEmpty)
        let pts = [pt(0), pt(1), pt(2, kind: .still), pt(3), pt(4)]
        XCTAssertEqual(Trips.split(pts).map(\.points.count), [3, 2])  // first trip ends at the still point
        XCTAssertEqual(Trips.split([pt(0), pt(1, kind: .still), pt(2)]).map(\.points.count), [2])  // lone point + still dot
        XCTAssertTrue(Trips.split([pt(0, kind: .still), pt(1)]).isEmpty)  // single point dropped
    }

    func at(_ t: Double, _ lat: Double, _ lon: Double, kind: PointKind = .moving, hAcc: Double = 5) -> FilteredPoint {
        FilteredPoint(t: Date(timeIntervalSince1970: t), lat: lat, lon: lon, rawLat: lat, rawLon: lon, hAcc: hAcc, speed: 1, kind: kind)
    }

    func testSettlingTailIsTrimmed() throws {
        // Walk north toward a still point at lat 50.003, then 120 fixes wandering within ~26 m of it at <= 3 m steps, then the still point.
        let walk = (0...26).map { at(Double($0) * 10, 50 + Double($0) * 0.0001, 4) }   // last fix ~44 m short
        let settle = (0..<120).map { (k: Int) -> FilteredPoint in
            let turn = Double(k) * 0.1, t = 270 + Double(k + 1) * 10
            return at(t, 50.003 + 0.0002 * sin(turn), 4 + 0.0002 * cos(turn))
        }
        let still = at(1500, 50.003, 4, kind: .still, hAcc: 40)
        let trip = try XCTUnwrap(Trips.split(walk + settle + [still]).first)
        XCTAssertEqual(trip.points.count, walk.count + 2)  // walk, first settle fix (46 m jump, kept), still
        XCTAssertEqual(trip.points[walk.count - 1], walk.last)
        XCTAssertEqual(trip.points.last?.lat, still.lat)
        XCTAssertEqual(trip.points.last?.lon, still.lon)
    }

    func testShortWalkToShopSurvives() throws {
        let walk = (0..<8).map { at(Double($0) * 10, 50 + Double($0) * 0.00008, 4) }   // ~60 m
        let still = at(100, 50.00064, 4, kind: .still, hAcc: 80)
        let trip = try XCTUnwrap(Trips.split(walk + [still]).first)
        XCTAssertEqual(trip.points.count, 9)
        XCTAssertEqual(trip.points.last?.lat, still.lat)
    }

    func testFinalApproachKept() throws {
        let walk = (0..<20).map { at(Double($0) * 10, 50 + Double($0) * 0.000063, 4) }   // ~7 m steps
        let still = at(200, 50 + 20 * 0.000063, 4, kind: .still, hAcc: 100)
        let trip = try XCTUnwrap(Trips.split(walk + [still]).first)
        XCTAssertEqual(Array(trip.points.dropLast()), walk)
    }

    func testDistanceAndMovingTime() throws {
        let pts = (0..<4).map { pt($0) }
        let t = try XCTUnwrap(Trips.split(pts).first)
        let expected = Geo.distance(pts[0].lat, 4, pts[3].lat, 4)
        XCTAssertEqual(t.distance, expected, accuracy: 0.01)
        XCTAssertEqual(t.movingTime, 30, accuracy: 0.001)
        XCTAssertEqual(t.start, pts[0].t)
        XCTAssertEqual(t.end, pts[3].t)
    }

    func testChunkedSplitMatchesWhole() {
        // Moving runs, a gap, a jump, still points and a lone fix, cut at every chunk size.
        var pts = (0..<8).map { pt($0) } + [pt(8, kind: .still), pt(9, kind: .still)] + (10..<15).map { pt($0) }
        pts += (15..<20).map { pt($0, dt: 2000 + Double($0) * 10) } + (20..<24).map { pt($0, dLat: 0.1 + Double($0) * 0.0001) }
        pts += [pt(24, kind: .still), pt(25), pt(26, kind: .still)] + (27..<31).map { pt($0) }
        let whole = Trips.split(pts)
        for size in 1...pts.count {
            var carry: [FilteredPoint] = [], got: [Trip] = []
            for start in stride(from: 0, to: pts.count, by: size) {
                got += Trips.split(chunk: Array(pts[start..<min(pts.count, start + size)]), carry: &carry)
            }
            got += Trips.split(carry)
            XCTAssertEqual(got, whole, "chunk size \(size)")
        }
    }

    /// Points every 10 s along a line north, each leg (seconds, m/s) at its speed: the Doppler speed matches the motion.
    func legs(_ l: [(s: Double, v: Double)]) -> [FilteredPoint] {
        var out: [FilteredPoint] = [], t = 0.0, lat = 52.0
        for leg in l {
            for _ in 0..<Int(leg.s / 10) {
                out.append(FilteredPoint(t: Date(timeIntervalSince1970: t), lat: lat, lon: 5, rawLat: lat, rawLon: 5, hAcc: 5, speed: leg.v, kind: .moving))
                t += 10; lat += leg.v * 10 / 111_320
            }
        }
        return out
    }

    /// Walk to the station, wait on the platform, ride, stand at the next station, walk on: walk, ride and walk are three trips,
    /// the ride from its platform to the next; a drive through town onto the motorway stays one trip.
    func testTrainRideIsItsOwnTrip() throws {
        let pts = legs([(300, 1.4), (180, 0), (600, 25), (60, 0), (300, 1.4)])
        let trips = Trips.split(pts)
        XCTAssertEqual(trips.count, 3)
        let ride = trips[1]
        XCTAssertEqual(ride.start, pts[47].t)   // last platform point before the train moves
        XCTAssertEqual(ride.end, pts[108].t)    // first point standing at the next station
        XCTAssertEqual(trips[0].end, ride.start)
        XCTAssertEqual(trips[2].start, ride.end)
        XCTAssertLessThan(TripLines.topSpeed(trips[0].points), 40 / 3.6)
        for size in [7, 50] {   // chunked reads cut it the same way
            var carry: [FilteredPoint] = [], got: [Trip] = []
            for start in stride(from: 0, to: pts.count, by: size) { got += Trips.split(chunk: Array(pts[start..<min(pts.count, start + size)]), carry: &carry) }
            XCTAssertEqual(got + Trips.split(carry), trips, "chunk size \(size)")
        }
        // The ride read on its own is the same trip (the street matcher reads it so).
        XCTAssertEqual(Trips.split(ride.points), [ride])
        XCTAssertEqual(Trips.split(legs([(180, 9), (30, 0), (300, 25), (120, 9)])).count, 1)
    }

    /// Fast, then slower without ever stopping for over 5 min, then fast again is one ride (it crashed the app, v0.9.24 to v0.9.28).
    func testFastSlowerFastWithoutAStopIsOneRide() throws {
        let trips = Trips.split(legs([(300, 1.4), (30, 0), (200, 25), (400, 8), (200, 25), (30, 0), (300, 1.4)]))
        XCTAssertEqual(trips.count, 3)
        XCTAssertGreaterThan(trips[1].distance, 12_000)
    }

    /// The last hop into the terminus (30 km/h after a stop) belongs to the ride, so the walk after it is still cut off.
    func testSlowLastHopBelongsToTheRide() {
        let trips = Trips.split(legs([(300, 25), (30, 0), (100, 9), (30, 0), (300, 1.4)]))
        XCTAssertEqual(trips.count, 2)
        XCTAssertLessThan(TripLines.topSpeed(trips[1].points), 3)
    }

    /// Kilometre-wide fixes stored as moving (battery saving) jump around: they are rough and never cut a trip.
    func testCoarseMovingFixesDoNotCutATrip() {
        let p = (0..<20).map { k in var q = pt(k, dt: Double(k) * 15, dLat: Double(k) * 0.01); q.hAcc = 1414; q.speed = -1; return q }
        let trips = Trips.split(p)
        XCTAssertEqual(trips.count, 1)
        XCTAssertTrue(trips[0].points.allSatisfy { $0.kind == .rough })
    }


    /// Rest at home, a minute of wandering fixes within 20 m, rest at home again: no trip. A walk 300 m out and back is one.
    func testPotteringBetweenRestsAtOneSpotIsNoTrip() {
        func still(_ t: Double) -> FilteredPoint { var p = pt(0, dt: t, dLat: 0); p.kind = .still; p.hAcc = 25; return p }
        let potter = (1...10).map { pt($0, dt: 300 + Double($0) * 6, dLat: Double($0 % 3) * 0.0001) }   // within ~22 m
        XCTAssertTrue(Trips.split([still(0), still(300)] + potter + [still(700)]).isEmpty)
        let out = (1...30).map { pt($0, dt: 300 + Double($0) * 10, dLat: Double(min($0, 30 - $0)) * 0.0002) }   // ~330 m out and back
        XCTAssertEqual(Trips.split([still(0), still(300)] + out + [still(700)]).count, 1)
        // Without a rest before it (a trip read on its own), nothing is dropped.
        XCTAssertEqual(Trips.split(potter + [still(700)]).count, 1)
        // Chunked reads judge it the same way: the rest before an open run travels in the carry.
        var carry: [FilteredPoint] = []
        let all = [still(0), still(300)] + potter + [still(700)]
        var got = Trips.split(chunk: Array(all[..<6]), carry: &carry)
        got += Trips.split(chunk: Array(all[6...]), carry: &carry) + Trips.split(carry)
        XCTAssertTrue(got.isEmpty)
    }

    /// Whenever the app is opened, and closed halfway through its work, the stored trips end up equal to one clean build. v0.9.24
    /// restarted at the newest piece of a journey, so a ride kept only its last minutes. The store follows SmoothingService and
    /// Diary.replaceTripLines / deleteTripLines.
    func testStoredTripsMatchACleanBuildWheneverTheAppIsOpened() {
        for seed in 1...150 {
            var g = Seeded(s: UInt64(seed)), pts: [FilteredPoint] = [], t = 0.0, lat = 0.0
            func move(_ s: Double, _ v: Double, _ kind: PointKind = .moving) {
                for _ in 0..<Int(s / 10) {
                    t += 10; lat += v * 10 / 111_195
                    pts.append(FilteredPoint(t: Date(timeIntervalSince1970: t), lat: lat, lon: 0, rawLat: lat, rawLon: 0, hAcc: 25, speed: v, kind: kind))
                }
            }
            for _ in 0..<12 {
                switch Int.random(in: 0...5, using: &g) {
                case 0: move(.random(in: 60...400, using: &g), 1.4)                                                // walk
                case 1: move(300, 1.4); move(60, 0); move(.random(in: 120...400, using: &g), 25); move(40, 0); move(300, 1.4)   // walk, train, walk
                case 2: move(.random(in: 10...400, using: &g), 0)                                                  // wait
                case 3: move(10, 0, .still)                                                                        // rest
                case 4: move(10, 0, .still); move(.random(in: 20...1500, using: &g), 0.01); move(10, 0, .still)    // pottering
                default: t += .random(in: 300...4000, using: &g)                                                   // no signal
                }
            }
            guard let end = pts.last?.t else { continue }
            var stored: [Trip] = []
            for open in (0..<Int.random(in: 3...20, using: &g)).map({ _ in pts.randomElement(using: &g)!.t }).sorted() + [end] {
                let from = TripLines.restart(stored.map { ($0.start, $0.end) }) ?? .distantPast
                let closed = open == end || Bool.random(using: &g) ? Int.max : Int.random(in: 0...2, using: &g)   // saves before the app is closed
                let journeys = TripLines.journeys(Trips.split(pts.filter { $0.t >= from.addingTimeInterval(-1800) && $0.t <= open })).filter { $0.last!.end >= from }
                var lastEnd = from
                for j in journeys.prefix(closed) {
                    stored.removeAll { $0.end > lastEnd && $0.start <= j.last!.end || j.map(\.start).contains($0.start) }
                    stored = (stored + j).sorted { $0.start < $1.start }
                    lastEnd = j.last!.end
                }
                guard closed >= journeys.count else { continue }
                let kept = Set(journeys.joined().map(\.start))
                stored.removeAll { $0.start >= from && !kept.contains($0.start) }
                XCTAssertEqual(stored, Trips.split(pts.filter { $0.t <= open }), "seed \(seed)")
            }
        }
    }

    struct Seeded: RandomNumberGenerator {   // SplitMix64
        var s: UInt64
        mutating func next() -> UInt64 {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
