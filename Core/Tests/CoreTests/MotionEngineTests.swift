import XCTest
@testable import Core

final class MotionEngineTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ t: TimeInterval) -> Date { t0.addingTimeInterval(t) }

    func fp(_ s: Sample) -> FilteredPoint {
        FilteredPoint(t: s.t, lat: s.lat, lon: s.lon, rawLat: s.lat, rawLon: s.lon, hAcc: s.hAcc, speed: s.speed, kind: .moving)
    }
    /// 1 Hz fixes along the east axis from `startEast` to `east`, noise 3 m (hAcc 4.5).
    func route(to east: Double, speed: Double, from start: TimeInterval = 0, startEast: Double = 0, seed: UInt64) -> [FilteredPoint] {
        walk(path: [(north: 0, east: startEast), (north: 0, east: east)], speed: speed, every: 1, noise: 3,
             seed: seed, start: at(start)).samples.map(fp)
    }
    /// A stationary fix with the same noise and hAcc as `route`.
    func standing(_ t: TimeInterval, north: Double = 0, east: Double, rng: inout SeededRandom) -> FilteredPoint {
        let p = Geo.offset(lat: 52.37, lon: 4.90, north: north + rng.gaussian() * 3, east: east + rng.gaussian() * 3)
        return FilteredPoint(t: at(t), lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon, hAcc: 4.5, speed: 0, kind: .moving)
    }
    @discardableResult
    func send(_ e: inout MotionEngine, _ ev: MotionEvent, _ t: TimeInterval) -> [Command] { e.handle(ev, at: at(t)) }
    /// Feeds fixes at their own time; returns when the engine first went Still and that call's commands.
    func feed(_ e: inout MotionEngine, _ fixes: [FilteredPoint]) -> (stillAt: TimeInterval?, commands: [Command]) {
        for p in fixes {
            let out = e.handle(.fix(p), at: p.t)
            if e.state == .still { return (p.t.timeIntervalSince(t0), out) }
        }
        return (nil, [])
    }
    /// Ticks every 30 s, calling `also` before each tick; returns when the engine first went Still and that tick's commands.
    func tickUntilStill(_ e: inout MotionEngine, from: TimeInterval, through: TimeInterval,
                        also: (inout MotionEngine, TimeInterval) -> Void = { _, _ in }) -> (stillAt: TimeInterval?, commands: [Command]) {
        for t in stride(from: from, through: through, by: 30) {
            also(&e, t)
            let out = send(&e, .tick, t)
            if e.state == .still { return (t, out) }
        }
        return (nil, [])
    }
    /// Walks 168 m east in 2 min (arrival at 120 s), then stands there with 1 Hz fixes until 700 s.
    func walkThenStand(_ e: inout MotionEngine) -> (stillAt: TimeInterval?, commands: [Command]) {
        var rng = SeededRandom(seed: 11)
        let stand = (121...700).map { standing(TimeInterval($0), east: 168, rng: &rng) }
        return feed(&e, route(to: 168, speed: 1.4, seed: 1) + stand)
    }
    func stillEngine(deepSleep: Bool = false) throws -> (MotionEngine, TimeInterval, [Command]) {
        var e = MotionEngine(deepSleep: deepSleep)
        let r = walkThenStand(&e)
        return (e, try XCTUnwrap(r.stillAt, "never went Still"), r.commands)
    }
    func stillPoints(_ out: [Command]) -> [FilteredPoint] { out.compactMap { if case .writeStillPoint(let p) = $0 { p } else { nil } } }
    func scheduled(_ out: [Command]) -> [TimeInterval] { out.compactMap { if case .scheduleSpotCheck(let d) = $0 { d } else { nil } } }
    func log(_ t: TimeInterval, _ kind: String, _ detail: String) -> Command { .log(LoggedEvent(t: at(t), kind: kind, detail: detail)) }

    func assertWoke(_ out: [Command], _ e: MotionEngine, reason: String, stillAt: TimeInterval, when t: TimeInterval,
                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(e.state, .moving, file: file, line: line)
        let expected: [Command] = [.startRecording, .disarmGeofence, .setKeepAlive(true),
                                   .resolveDeparture(stillSince: at(stillAt), until: at(t)), log(t, "wake", reason), log(t, "state", "moving")]
        for c in expected { XCTAssert(out.contains(c), "missing \(c) in \(out)", file: file, line: line) }
    }

    // MARK: stopping

    func testStopsAfterSevenMinutesAwayFromYourPlaces() throws {
        var e = MotionEngine(deepSleep: false)
        let r = walkThenStand(&e)
        let s = try XCTUnwrap(r.stillAt, "never went Still")
        XCTAssert((500.0...550.0).contains(s), "Still at \(s) s; arrived at 120 s")
        let f = try XCTUnwrap(e.fence)
        let stop = Geo.offset(lat: 52.37, lon: 4.90, north: 0, east: 168)
        XCTAssertLessThan(Geo.distance(f.lat, f.lon, stop.lat, stop.lon), 5)
        XCTAssertEqual(f.radius, 20)
        XCTAssert(r.commands.contains(.stopRecording))
        XCTAssert(r.commands.contains(.armGeofence(Fence(lat: f.lat, lon: f.lon, radius: 200))))
        XCTAssert(r.commands.contains(.scheduleSpotCheck(after: 15)))   // a fresh stop away from a known place
        XCTAssertFalse(r.commands.contains(.setKeepAlive(false)))
        XCTAssertEqual(stillPoints(r.commands), [FilteredPoint(t: at(s), lat: f.lat, lon: f.lon, rawLat: f.lat, rawLon: f.lon,
                                                                hAcc: 20, speed: 0, kind: .still)])
        XCTAssert(r.commands.contains(log(s, "state", "still")))
    }

    func testSettlingToleratesOneOutlierInTwenty() throws {
        /// Standing from the start with a fix every 6 s (about 20 per 2 min); optionally one fix 60 m off at 96 s.
        func run(outlier: Bool) -> (stillAt: TimeInterval?, stateLogs: [Command]) {
            var rng = SeededRandom(seed: 11)
            var e = MotionEngine(deepSleep: false)
            var logs: [Command] = []
            for t in stride(from: 0, through: 700, by: 6) {
                let p = standing(TimeInterval(t), north: outlier && t == 96 ? 60 : 0, east: 0, rng: &rng)
                logs += e.handle(.fix(p), at: p.t).filter { if case .log(let l) = $0 { l.kind == "state" } else { false } }
                if e.state == .still { return (TimeInterval(t), logs) }
            }
            return (nil, logs)
        }
        let base = run(outlier: false), with = run(outlier: true)
        XCTAssertNotNil(base.stillAt, "baseline never went Still")
        XCTAssertNotNil(with.stillAt, "never went Still with one outlier")
        XCTAssertLessThanOrEqual(with.stillAt ?? .infinity, (base.stillAt ?? 0) + 6, "one outlier delayed Still")
        XCTAssertEqual(with.stateLogs, base.stateLogs, "the tolerated outlier churned the state log")
    }

    /// Waiting on a platform keeps recording however long it takes, with fixes or without (a station hall).
    func testStationWaitKeepsRecording() throws {
        var e = MotionEngine(deepSleep: false)
        send(&e, .nearStation(true), 0)
        var rng = SeededRandom(seed: 11)
        let stand = (121...2000).map { standing(TimeInterval($0), east: 168, rng: &rng) }
        XCTAssertNil(feed(&e, route(to: 168, speed: 1.4, seed: 1) + stand).stillAt)
        var hall = MotionEngine(deepSleep: false)
        send(&hall, .nearStation(true), 0)
        XCTAssertNil(feed(&hall, route(to: 168, speed: 1.4, seed: 1)).stillAt)
        XCTAssertNil(tickUntilStill(&hall, from: 150, through: 2400).stillAt)
        // Away from the station again: the usual 7 min.
        var away = MotionEngine(deepSleep: false)
        send(&away, .nearStation(true), 0); send(&away, .nearStation(false), 60)
        XCTAssertNotNil(walkThenStand(&away).stillAt)
    }

    /// A rest that began before the station was known: a wake on the platform is no wander, recording goes on.
    func testNoWanderReturnAtStation() throws {
        var (e, s, _) = try stillEngine()
        send(&e, .steps(15), s + 60)
        XCTAssertEqual(e.state, .moving)
        send(&e, .nearStation(true), s + 61)
        var rng = SeededRandom(seed: 26)
        XCTAssertNil(feed(&e, (62...600).map { standing(s + Double($0), east: 168, rng: &rng) }).stillAt)
    }

    /// Leaves a station with only rough fixes and gets home, where only rough fixes arrive: the station's hold must not keep GPS on.
    func testStationLeftOnRoughFixesOnlyStillRests() throws {
        var e = MotionEngine(deepSleep: false)
        send(&e, .nearStation(true), 0)
        _ = ride(&e, activity: .stationary, until: 1200)
        let home = Geo.offset(lat: 52.37, lon: 4.90, north: 0, east: 36_000)
        send(&e, .activity(.walking, confident: true), 1210)
        var stillAt: TimeInterval?
        for t in stride(from: 1220.0, through: 5000, by: 10) where stillAt == nil {
            send(&e, .roughFix(Sample(t: at(t), lat: home.lat, lon: home.lon, hAcc: 100, speed: -1, course: -1)), t)
            if e.state == .still { stillAt = t }
        }
        XCTAssertLessThan(try XCTUnwrap(stillAt, "GPS stayed on at home"), 1220 + 2200)
    }

    /// A phone left in a car in a garage: rough fixes from one spot are no ride.
    func testRoughFixesInOnePlaceEndTheRide() throws {
        var e = MotionEngine(deepSleep: false)
        send(&e, .activity(.automotive, confident: true), 0)
        XCTAssertNil(feed(&e, route(to: 4500, speed: 15, seed: 5)).stillAt)
        let car = Geo.offset(lat: 52.37, lon: 4.90, north: 0, east: 4500)
        var stillAt: TimeInterval?
        for t in stride(from: 310.0, through: 7200, by: 10) where stillAt == nil {
            send(&e, .roughFix(Sample(t: at(t), lat: car.lat, lon: car.lon, hAcc: 100, speed: -1, course: -1)), t)
            if e.state == .still { stillAt = t }
        }
        let s = try XCTUnwrap(stillAt, "GPS stayed on in the garage")
        XCTAssert((2100.0...2500).contains(s), "Still at \(s) s")
    }

    /// One precise fix between rough ones in a train (19, 20, 27 Nov): no rest behind the train.
    func testOnePreciseFixInTrainStartsNoRest() {
        var e = MotionEngine(deepSleep: false)
        _ = ride(&e, until: 600)
        let p = route(to: 18_030, speed: 30, from: 600, startEast: 18_000, seed: 6)[0]
        send(&e, .fix(p), 600)
        XCTAssertEqual(e.state, .settling)
        for t in stride(from: 602.0, through: 1800, by: 2) {
            let r = Geo.offset(lat: 52.37, lon: 4.90, north: 0, east: 30 * t)
            send(&e, .roughFix(Sample(t: at(t), lat: r.lat, lon: r.lon, hAcc: 900, speed: -1, course: -1)), t)
            XCTAssertNotEqual(e.state, .still, "Still at \(t) s")
            if e.state == .still { return }
        }
    }

    /// Seven minutes at a stop, then a fix still on the spot but moving at 5 m/s (a bus pulling away): no rest (18 Nov 2026).
    func testNoRestOnAFixThatMoves() {
        func stop(_ speed: Double) -> MotionState {
            var e = MotionEngine(deepSleep: false)
            var rng = SeededRandom(seed: 31)
            for t in 0...400 { let p = standing(Double(t), east: 168, rng: &rng); send(&e, .fix(p), Double(t)) }
            var p = standing(425, east: 168, rng: &rng); p.speed = speed
            send(&e, .fix(p), 425); send(&e, .tick, 430)
            return e.state
        }
        XCTAssertEqual(stop(0), .still)
        XCTAssertEqual(stop(5), .settling)
    }

    /// One precise fix in a slow train, then rough ones whose error still reaches back to it: no rest (27 Nov 2026).
    func testRoughFixesAfterOnePreciseFixProveNoStop() {
        var e = MotionEngine(deepSleep: false)
        _ = ride(&e, until: 600)
        send(&e, .fix(route(to: 18_030, speed: 30, from: 600, startEast: 18_000, seed: 6)[0]), 600)
        XCTAssertEqual(e.state, .settling)
        for t in stride(from: 610.0, through: 900, by: 10) {
            let r = Geo.offset(lat: 52.37, lon: 4.90, north: 0, east: 18_000 + 4.5 * (t - 600))
            send(&e, .roughFix(Sample(t: at(t), lat: r.lat, lon: r.lon, hAcc: 1414, speed: -1, course: -1)), t)
            XCTAssertNotEqual(e.state, .still, "Still at \(t) s")
        }
    }

    /// Resting under a station roof, only cell positions claiming 1414 m: the train is noticed within 700 m, not after 1.4 km; the
    /// same readings jittering around the platform wake nothing.
    func testVagueReadingsNoticeADeparture() throws {
        func rest() throws -> (MotionEngine, Double) {
            let (e, s, _) = try stillEngine()
            return (e, s)
        }
        func vague(_ e: inout MotionEngine, _ east: Double, _ t: Double) {
            let r = Geo.offset(lat: 52.37, lon: 4.90, north: 0, east: 168 + east)
            send(&e, .confirmFix(Sample(t: at(t), lat: r.lat, lon: r.lon, hAcc: 1414, speed: -1, course: -1)), t)
        }
        var (train, s) = try rest()
        for d in stride(from: 0.0, through: 700, by: 100) where train.state == .still { s += 10; vague(&train, d, s) }
        XCTAssertEqual(train.state, .moving)
        var (stay, t) = try rest()
        for d in [0.0, 90, -80, 200, -150, 90, 0, 180] { t += 10; vague(&stay, d, t) }
        XCTAssertEqual(stay.state, .still)
    }

    /// A ride of only rough fixes, then on foot in a station hall without signal: no rest back where the ride began.
    func testNoRestAtTheStationTheRideLeft() {
        var e = MotionEngine(deepSleep: false)
        XCTAssertNil(feed(&e, route(to: 168, speed: 1.4, seed: 1)).stillAt)
        for t in stride(from: 130.0, through: 700, by: 15) {
            let r = Geo.offset(lat: 52.37, lon: 4.90, north: 0, east: 168 + 30 * (t - 130))
            send(&e, .roughFix(Sample(t: at(t), lat: r.lat, lon: r.lon, hAcc: 1414, speed: -1, course: -1)), t)
        }
        send(&e, .activity(.walking, confident: true), 705)
        XCTAssertNil(tickUntilStill(&e, from: 720, through: 1800).stillAt)
        _ = tickUntilStill(&e, from: 1830, through: 3000)
        XCTAssertEqual(e.state, .still)
        XCTAssertGreaterThan(Geo.distance(e.fence!.lat, e.fence!.lon, 52.37, 4.90), 15_000)
    }

    /// A ride of only vague positions, then hours under a station roof with the same: recording goes on however long the wait.
    func testWaitsUnderAStationRoofWithoutALimit() {
        var e = MotionEngine(deepSleep: false)
        XCTAssertNil(feed(&e, route(to: 168, speed: 1.4, seed: 1)).stillAt)
        for t in stride(from: 130.0, through: 3 * 3600, by: 15) {
            let jitter = Int(t / 15) % 3 * 120
            let r = Geo.offset(lat: 52.37, lon: 4.90, north: Double(jitter), east: 168 + 30 * (min(t, 730) - 130))
            if t > 730, Int(t) % 30 == 10 { send(&e, .nearStation(true), t) }   // the app's own check, on vague positions too
            send(&e, .roughFix(Sample(t: at(t), lat: r.lat, lon: r.lon, hAcc: 1414, speed: -1, course: -1)), t)
            XCTAssertNotEqual(e.state, .still, "Still at \(t) s")
        }
    }

    /// Indoors without GPS, cell positions jump between 0, 500 and 750 m for hours: they switch GPS on once, not all day.
    func testJumpingCellPositionsWakeOnce() throws {
        var (e, s, _) = try stillEngine()
        var wakes = 0
        for k in 1...720 {
            let t = s + Double(k) * 30, before = e.state
            let r = Geo.offset(lat: 52.37, lon: 4.90, north: 0, east: 168 + [0.0, 500, 750][k % 3])
            if before == .still { send(&e, .confirmFix(Sample(t: at(t), lat: r.lat, lon: r.lon, hAcc: 1414, speed: -1, course: -1)), t) } else { send(&e, .tick, t) }
            if before == .still, e.state != .still { wakes += 1 }
        }
        XCTAssertEqual(wakes, 1)
        XCTAssertEqual(e.state, .still)
    }

    func testRedLightNotStop() {
        var e = MotionEngine(deepSleep: false)
        var rng = SeededRandom(seed: 12)
        send(&e, .activity(.automotive, confident: true), 0)
        let wait = (301...480).map { standing(TimeInterval($0), east: 4500, rng: &rng) }   // 3 min: Still without the vehicle rule
        let r = feed(&e, route(to: 4500, speed: 15, seed: 2) + wait + route(to: 9000, speed: 15, from: 481, startEast: 4500, seed: 3))
        XCTAssertNil(r.stillAt)
        XCTAssertEqual(e.state, .moving)
    }

    func testStopAfterDriveNeedsSevenMinutes() throws {
        var e = MotionEngine(deepSleep: false)
        var rng = SeededRandom(seed: 14)
        send(&e, .activity(.automotive, confident: true), 0)
        let parked = (301...760).map { standing(TimeInterval($0), east: 4500, rng: &rng) }
        let s = try XCTUnwrap(feed(&e, route(to: 4500, speed: 15, seed: 4) + parked).stillAt, "never went Still")
        XCTAssert((700.0...730.0).contains(s), "Still at \(s) s; parked at 300 s")
    }

    /// Back at the parked car, a few steps, then 4 min of sitting before driving off: GPS is still on when it leaves (6 Dec 2026).
    func testStaysAwakeUntilTheCarLeaves() throws {
        var (e, s, _) = try stillEngine()
        send(&e, .steps(15), s + 300)
        XCTAssertEqual(e.state, .moving)
        var rng = SeededRandom(seed: 41)
        XCTAssertNil(feed(&e, (301...540).map { standing(s + Double($0), east: 168, rng: &rng) }).stillAt)
        XCTAssertNil(feed(&e, route(to: 1168, speed: 8, from: s + 541, startEast: 168, seed: 42)).stillAt)
    }

    func testIndoorNoFixFallsToStill() throws {
        var e = MotionEngine(deepSleep: false)
        XCTAssertNil(feed(&e, route(to: 168, speed: 1.4, seed: 1)).stillAt)   // fixes end at 120 s
        let r = tickUntilStill(&e, from: 150, through: 600)
        let s = try XCTUnwrap(r.stillAt, "never went Still")
        XCTAssert((420.0...450.0).contains(s), "Still at \(s) s; last fix at 120 s")
        XCTAssert(r.commands.contains(.stopRecording))
        XCTAssert(r.commands.contains(log(s, "state", "still")))
        // Pinned to where the walk ended, not to the trail's weighted centre.
        let f = try XCTUnwrap(e.fence)
        let end = Geo.offset(lat: 52.37, lon: 4.90, north: 0, east: 168)
        XCTAssertLessThan(Geo.distance(f.lat, f.lon, end.lat, end.lon), 20)
        XCTAssert(r.commands.contains(.armGeofence(Fence(lat: f.lat, lon: f.lon, radius: 200))))
        let check = Sample(t: at(s + 30), lat: end.lat, lon: end.lon, hAcc: 20, speed: -1, course: -1)
        XCTAssertEqual(send(&e, .wakeFix(check, reason: "spotcheck"), s + 30), [])
        XCTAssertEqual(e.state, .still)
    }

    func testIndoorWalkingAroundStillFallsBack() throws {
        var e = MotionEngine(deepSleep: false)
        XCTAssertNil(feed(&e, route(to: 168, speed: 1.4, seed: 1)).stillAt)
        let r = tickUntilStill(&e, from: 150, through: 600) { e, t in
            self.send(&e, .steps(Int(t)), t)
            self.send(&e, .activity(.walking, confident: true), t)
        }
        let s = try XCTUnwrap(r.stillAt, "never went Still")
        XCTAssert((420.0...450.0).contains(s), "Still at \(s) s; last fix at 120 s")
    }

    func testTunnelRideKeepsMovingWithoutFixes() throws {
        var e = MotionEngine(deepSleep: false)
        XCTAssertNil(feed(&e, route(to: 4500, speed: 15, seed: 5)).stillAt)  // fixes end at 300 s
        let riding = tickUntilStill(&e, from: 330, through: 780) { e, t in   // 8 min without fixes
            _ = self.send(&e, .activity(.automotive, confident: true), t)
        }
        XCTAssertNil(riding.stillAt)
        XCTAssertEqual(e.state, .moving)
        XCTAssertEqual(tickUntilStill(&e, from: 810, through: 2400).stillAt, 2100)   // 30 min after the last fix
    }

    func testColdStartNoFixFallsToStill() throws {
        var e = MotionEngine(deepSleep: false)
        let r = tickUntilStill(&e, from: 0, through: 400)
        XCTAssertEqual(r.stillAt, 300)
        XCTAssertNil(e.fence)
        XCTAssert(r.commands.contains(.stopRecording))
        XCTAssert(r.commands.contains(.scheduleSpotCheck(after: 30)))
        XCTAssert(r.commands.contains(log(300, "state", "still")))
        XCTAssertFalse(r.commands.contains { if case .armGeofence = $0 { true } else { false } })
        XCTAssertEqual(stillPoints(r.commands), [])
    }

    func testWakeFixSeedsFenceWhenNoneKnown() throws {
        let here = Geo.offset(lat: 52.37, lon: 4.90, north: 1000, east: 0)
        let away = Geo.offset(lat: here.lat, lon: here.lon, north: 200, east: 0)
        func fix(_ p: (lat: Double, lon: Double), hAcc: Double, _ t: TimeInterval) -> MotionEvent {
            .wakeFix(Sample(t: at(t), lat: p.lat, lon: p.lon, hAcc: hAcc, speed: -1, course: -1), reason: "spotcheck")
        }
        // Still with no position: the first wake fix pins the fence instead of waking.
        var e = MotionEngine(deepSleep: false)
        let s = try XCTUnwrap(tickUntilStill(&e, from: 0, through: 400).stillAt)
        let out = send(&e, fix(here, hAcc: 30, s + 30), s + 30)
        XCTAssertEqual(e.state, .still)
        XCTAssertFalse(out.contains(.startRecording))
        XCTAssertEqual(e.fence, Fence(lat: here.lat, lon: here.lon, radius: 30))
        XCTAssert(out.contains(.armGeofence(Fence(lat: here.lat, lon: here.lon, radius: 200))))
        assertWoke(send(&e, fix(away, hAcc: 20, s + 60), s + 60), e, reason: "spotcheck", stillAt: s, when: s + 60)
        // Moving with no fix: a wake fix seeds the position the fallback pins to.
        var m = MotionEngine(deepSleep: false)
        send(&m, .tick, 0)
        send(&m, fix(here, hAcc: 50, 10), 10)
        XCTAssertEqual(m.state, .moving)
        XCTAssertEqual(tickUntilStill(&m, from: 30, through: 400).stillAt, 300)
        XCTAssertEqual(m.fence, Fence(lat: here.lat, lon: here.lon, radius: 50))
    }

    func testNoFixAfterWakeReturnsToStillIn2Min() throws {
        var e = MotionEngine(deepSleep: false)
        XCTAssertNil(feed(&e, route(to: 168, speed: 1.4, seed: 1)).stillAt)
        let s = try XCTUnwrap(tickUntilStill(&e, from: 150, through: 600).stillAt, "never went Still")
        send(&e, .steps(15), s + 60)
        XCTAssertEqual(e.state, .moving)
        let back = tickUntilStill(&e, from: s + 90, through: s + 400)
        XCTAssertEqual(back.stillAt, s + 180)
        XCTAssert(back.commands.contains(log(s + 180, "state", "still")))
        XCTAssert(back.commands.contains(log(s + 180, "wake", "indoor-nofix")))
        // After a Still proven by fixes, a wake keeps the normal 5 min.
        var (f, fs, _) = try stillEngine()
        send(&f, .steps(15), fs + 60)
        XCTAssertNil(tickUntilStill(&f, from: fs + 90, through: fs + 330).stillAt)
    }

    func testIndoorNoFixReturnsRaiseStepThreshold() throws {
        var e = MotionEngine(deepSleep: false)
        XCTAssertNil(feed(&e, route(to: 168, speed: 1.4, seed: 1)).stillAt)
        var s = try XCTUnwrap(tickUntilStill(&e, from: 150, through: 600).stillAt, "never went Still")
        for n in [15, 50, 150] {
            XCTAssertEqual(send(&e, .steps(n - 1), s + 30), [], "\(n - 1) steps woke")
            send(&e, .steps(n), s + 60)
            XCTAssertEqual(e.state, .moving, "\(n) steps did not wake")
            let back = tickUntilStill(&e, from: s + 90, through: s + 400)
            XCTAssert(back.commands.contains(log(s + 180, "wake", "indoor-nofix")), "\(back.commands)")
            s = try XCTUnwrap(back.stillAt)
        }
        XCTAssertEqual(send(&e, .steps(149), s + 30), [])
    }

    func testInaccurateWakeFixDoesNotPin() throws {
        let far = Geo.offset(lat: 52.37, lon: 4.90, north: 1000, east: 0)
        func vague(_ t: TimeInterval) -> MotionEvent {
            .wakeFix(Sample(t: at(t), lat: far.lat, lon: far.lon, hAcc: 800, speed: -1, course: -1), reason: "slc")
        }
        // Moving with no fix: an 800 m wake fix seeds nothing for the fallback.
        var e = MotionEngine(deepSleep: false)
        send(&e, .tick, 0)
        send(&e, vague(10), 10)
        XCTAssertEqual(tickUntilStill(&e, from: 30, through: 400).stillAt, 300)
        XCTAssertNil(e.fence)
        // Still with no position: it does not pin the place either.
        XCTAssertEqual(send(&e, vague(330), 330), [])
        XCTAssertNil(e.fence)
    }

    // MARK: staying still

    func testSofaNoTrip() throws {
        var (e, s, _) = try stillEngine()
        let f = try XCTUnwrap(e.fence)
        var rng = SeededRandom(seed: 13)
        var out: [Command] = []
        for i in 1...120 {                                                    // 1 h of ticks every 30 s
            let t = s + Double(i) * 30
            out += send(&e, .tick, t)
            if i % 10 == 0 {                                                  // a spot check every 5 min
                let p = Geo.offset(lat: f.lat, lon: f.lon, north: .random(in: -30...30, using: &rng),
                                   east: .random(in: -30...30, using: &rng))
                out += send(&e, .spotCheckDue, t)
                out += send(&e, .wakeFix(Sample(t: at(t), lat: p.lat, lon: p.lon, hAcc: 40, speed: -1, course: -1),
                                         reason: "spotcheck"), t + 10)
                out += send(&e, .spotCheckEnded, t + 20)
            }
            if i % 12 == 0 { out += send(&e, .steps(i / 12), t) }             // up to 10 steps
        }
        XCTAssertEqual(e.state, .still)
        XCTAssertFalse(out.contains(.startRecording))
    }

    // MARK: waking

    func testFifteenStepsWakes() throws {
        var (e, s, _) = try stillEngine()
        XCTAssertEqual(send(&e, .steps(10), s + 10), [])
        XCTAssertEqual(send(&e, .steps(14), s + 20), [])
        assertWoke(send(&e, .steps(15), s + 30), e, reason: "steps", stillAt: s, when: s + 30)
        XCTAssertEqual(send(&e, .steps(30), s + 40), [])                      // already Moving: no second wake
    }

    func testSwivelInChairDoesNotWake() throws {
        var (e, s, _) = try stillEngine()
        for i in 1...20 {                                                     // walking flickers every 30 s for 10 min
            let t = s + Double(i) * 30
            if i % 4 == 0 { XCTAssertFalse(send(&e, .steps(i / 4), t - 5).contains(.startRecording)) }   // 5 steps in all
            XCTAssertFalse(send(&e, .activity(.walking, confident: true), t).contains(.startRecording), "woke at \(t - s)")
        }
        XCTAssertEqual(e.state, .still)
    }

    func testWalkingWithStepsWakes() throws {
        var (e, s, _) = try stillEngine()
        XCTAssertEqual(send(&e, .activity(.walking, confident: true), s + 30), [])
        assertWoke(send(&e, .steps(10), s + 45), e, reason: "activity", stillAt: s, when: s + 45)
        XCTAssertEqual(send(&e, .geofenceExit, s + 50), [])
        // Steps first, then the activity.
        var (f, fs, _) = try stillEngine()
        XCTAssertEqual(send(&f, .steps(10), fs + 30), [])
        assertWoke(send(&f, .activity(.running, confident: true), fs + 40), f, reason: "activity", stillAt: fs, when: fs + 40)
        // More than 20 s apart: no corroboration.
        var (g, gs, _) = try stillEngine()
        XCTAssertEqual(send(&g, .steps(10), gs + 30), [])
        XCTAssertEqual(send(&g, .activity(.walking, confident: true), gs + 55), [])
        XCTAssertEqual(g.state, .still)
    }

    func testRaisedThresholdIgnoresWalkingCorroboration() throws {
        // After the first 15 min of the stop, when the step backoff applies.
        var (e, s, _) = try stillEngine()
        var rng = SeededRandom(seed: 25)
        _ = wander(&e, at: s + 930, steps: 15, atLeast: 180, rng: &rng)                      // threshold 50
        let t = s + 1200
        XCTAssertEqual(send(&e, .activity(.walking, confident: true), t), [])
        XCTAssertEqual(send(&e, .steps(10), t + 20), [])
        XCTAssertEqual(e.state, .still)
    }

    func testVehicleActivityStillWakesAlone() throws {
        var (e, s, _) = try stillEngine()
        assertWoke(send(&e, .activity(.cycling, confident: true), s + 30), e, reason: "activity", stillAt: s, when: s + 30)
        var (f, fs, _) = try stillEngine()
        assertWoke(send(&f, .activity(.automotive, confident: true), fs + 30), f, reason: "activity", stillAt: fs, when: fs + 30)
    }

    func testUnconfidentActivityIgnored() throws {
        var (e, s, _) = try stillEngine()
        XCTAssertEqual(send(&e, .activity(.automotive, confident: false), s + 10), [])
        XCTAssertEqual(send(&e, .activity(.walking, confident: false), s + 20), [])
        XCTAssertEqual(send(&e, .activity(.stationary, confident: true), s + 30), [])
        XCTAssertEqual(send(&e, .activity(.unknown, confident: true), s + 40), [])
        XCTAssertEqual(e.state, .still)
    }

    func testWakeFixOutsideFenceWakes() throws {
        var (e, s, _) = try stillEngine()
        let f = try XCTUnwrap(e.fence)
        func fix(north: Double, hAcc: Double) -> MotionEvent {
            let p = Geo.offset(lat: f.lat, lon: f.lon, north: north, east: 0)
            return .wakeFix(Sample(t: at(s + 60), lat: p.lat, lon: p.lon, hAcc: hAcc, speed: -1, course: -1), reason: "spotcheck")
        }
        XCTAssertEqual(send(&e, fix(north: 25, hAcc: 10), s + 60), [])        // 25 - 10 = 15 <= 20
        XCTAssertEqual(send(&e, fix(north: 60, hAcc: 45), s + 70), [])        // far, but too vague
        assertWoke(send(&e, fix(north: 100, hAcc: 30), s + 80), e, reason: "spotcheck", stillAt: s, when: s + 80)
    }

    func testGeofenceExitWakes() throws {
        var (e, s, _) = try stillEngine()
        assertWoke(send(&e, .geofenceExit, s + 30), e, reason: "geofence", stillAt: s, when: s + 30)
    }

    func testExitAtTheMomentOfRestIsNoDeparture() throws {
        var (e, s, _) = try stillEngine()
        let f = try XCTUnwrap(e.fence)
        XCTAssertEqual(send(&e, .geofenceExit, s + 0.03), [.armGeofence(Fence(lat: f.lat, lon: f.lon, radius: 200)), log(s + 0.03, "still", "fence misplaced")])
        XCTAssertEqual(e.state, .still)
        assertWoke(send(&e, .geofenceExit, s + 30), e, reason: "geofence", stillAt: s, when: s + 30)
    }

    // MARK: wandering

    /// Wakes with `n` steps at `t`, then stands inside the fence at 1 Hz; returns the commands of the fix that made it Still.
    func wander(_ e: inout MotionEngine, at t: TimeInterval, steps n: Int, atLeast: Int = 420, rng: inout SeededRandom) -> [Command] {
        send(&e, .steps(n), t)
        XCTAssertEqual(e.state, .moving, "\(n) steps at \(t) did not wake")
        for i in 1...(atLeast + 30) {
            let out = e.handle(.fix(standing(t + Double(i), east: 168, rng: &rng)), at: at(t + Double(i)))
            if e.state == .still { XCTAssert(i >= atLeast, "back in Still after \(i) s"); return out }
        }
        XCTFail("never returned to Still")
        return []
    }

    func testWanderInsideFenceReturnsToStillAfter7Min() throws {
        var (e, s, _) = try stillEngine()
        let fence = try XCTUnwrap(e.fence)
        var rng = SeededRandom(seed: 21)
        let out = wander(&e, at: s + 30, steps: 15, rng: &rng)
        XCTAssertEqual(e.fence, fence)
        XCTAssertFalse(out.contains { if case .writeStillPoint = $0 { true } else { false } }, "wander-return wrote a still point")
        XCTAssert(out.contains(.stopRecording))
        XCTAssert(out.contains(.armGeofence(Fence(lat: fence.lat, lon: fence.lon, radius: 200))))
        XCTAssert(out.contains(log(s + 450, "state", "still")), "\(out)")
        XCTAssert(out.contains(log(s + 450, "wake", "wander-return")), "\(out)")
    }

    func testWanderStepThresholdRises() throws {
        var (e, s, _) = try stillEngine()
        var rng = SeededRandom(seed: 22)
        var t = s + 930   // after the first 15 min of the stop
        _ = wander(&e, at: t, steps: 15, atLeast: 180, rng: &rng); t += 220
        XCTAssertEqual(send(&e, .steps(49), t), []); t += 10
        _ = wander(&e, at: t, steps: 50, atLeast: 180, rng: &rng); t += 220
        XCTAssertEqual(send(&e, .steps(149), t), []); t += 10
        _ = wander(&e, at: t, steps: 150, atLeast: 180, rng: &rng); t += 220
        XCTAssertEqual(send(&e, .steps(149), t), []); t += 10
        _ = wander(&e, at: t, steps: 150, atLeast: 180, rng: &rng)
    }

    func testShortStopWakesOn15Steps() throws {
        // A wander-return in the first 15 min of a stop keeps the threshold at 15: the next walk away wakes at once.
        var (e, s, _) = try stillEngine()
        var rng = SeededRandom(seed: 24)
        _ = wander(&e, at: s + 30, steps: 15, rng: &rng)
        XCTAssertEqual(e.state, .still)
        send(&e, .steps(15), s + 500)
        XCTAssertEqual(e.state, .moving)
    }

    func testLeavingFenceResetsThreshold() throws {
        var (e, s, _) = try stillEngine()
        var rng = SeededRandom(seed: 23)
        _ = wander(&e, at: s + 30, steps: 15, rng: &rng)                      // threshold 50
        send(&e, .steps(50), s + 490)
        XCTAssertEqual(e.state, .moving)
        // Walks 300 m north and settles there: a new visit starts at 15 steps.
        let far = (1...500).map { standing(s + 490 + Double($0), north: 300, east: 168, rng: &rng) }
        let still = try XCTUnwrap(feed(&e, far).stillAt, "never settled at the new place")
        assertWoke(send(&e, .steps(15), still + 10), e, reason: "steps", stillAt: still, when: still + 10)
    }

    func testWalkAwayFromVisitStillWakes() throws {
        var (e, s, _) = try stillEngine()
        var rng = SeededRandom(seed: 24)
        _ = wander(&e, at: s + 30, steps: 15, rng: &rng)
        _ = wander(&e, at: s + 490, steps: 50, atLeast: 400, rng: &rng)
        let f = try XCTUnwrap(e.fence)
        let p = Geo.offset(lat: f.lat, lon: f.lon, north: 300, east: 0)
        let out = send(&e, .wakeFix(Sample(t: at(s + 960), lat: p.lat, lon: p.lon, hAcc: 10, speed: -1, course: -1), reason: "spotcheck"), s + 960)
        XCTAssertEqual(e.state, .moving)
        XCTAssert(out.contains(log(s + 960, "wake", "spotcheck")), "\(out)")
    }

    func testGeofenceWakeThenNewVisitResetsThreshold() throws {
        var (e, s, _) = try stillEngine()
        var rng = SeededRandom(seed: 25)
        _ = wander(&e, at: s + 30, steps: 15, rng: &rng)
        _ = wander(&e, at: s + 490, steps: 50, atLeast: 400, rng: &rng)                     // threshold 150
        send(&e, .geofenceExit, s + 960)
        XCTAssertEqual(e.state, .moving)
        let far = (1...500).map { standing(s + 960 + Double($0), north: 300, east: 168, rng: &rng) }
        let still = try XCTUnwrap(feed(&e, far).stillAt, "never settled at the new place")
        assertWoke(send(&e, .steps(15), still + 10), e, reason: "steps", stillAt: still, when: still + 10)
    }

    /// A walk resumed after a short pause, between buildings where fixes barely move: steps at walking pace are no wander.
    func testSteadyStepsBlockWanderReturn() throws {
        var (e, s, _) = try stillEngine()
        var rng = SeededRandom(seed: 28)
        send(&e, .steps(15), s + 30)
        for i in 1...150 {
            let t = s + 30 + Double(i)
            if i % 5 == 0 { send(&e, .steps(15 + i * 2), t) }                // ~2 steps/s, reported every 5 s
            send(&e, .fix(standing(t, east: 168, rng: &rng)), t)
            XCTAssertNotEqual(e.state, .still, "wander-return while walking at \(t - s)")
        }
        // The steps stop (a real browse): back to Still 7 min after the wake.
        var t = s + 181
        while e.state != .still && t < s + 600 { send(&e, .fix(standing(t, east: 168, rng: &rng)), t); t += 1 }
        XCTAssertEqual(e.state, .still)
        XCTAssertLessThanOrEqual(t - s, 30 + 420 + 31)
    }

    func testLateFirstFixIsNoWanderReturn() throws {
        var (e, s, _) = try stillEngine()
        var rng = SeededRandom(seed: 26)
        send(&e, .steps(15), s + 30)
        for t in stride(from: s + 120, through: s + 180, by: 1) {             // first fix 90 s after the wake
            send(&e, .fix(standing(t, east: 168, rng: &rng)), t)
            XCTAssertNotEqual(e.state, .still, "wander-return at \(t - s)")
        }
    }

    func testVehicleDuringWanderCancelsIt() throws {
        var (e, s, _) = try stillEngine()
        var rng = SeededRandom(seed: 27)
        send(&e, .steps(15), s + 30)
        send(&e, .activity(.automotive, confident: true), s + 50)
        for t in stride(from: s + 31, through: s + 100, by: 1) {
            send(&e, .fix(standing(t, east: 168, rng: &rng)), t)
            XCTAssertNotEqual(e.state, .still, "wander-return at \(t - s)")
        }
    }

    func testVehicleWakeBlocksNoFixReturn() throws {
        var e = MotionEngine(deepSleep: false)
        XCTAssertNil(feed(&e, route(to: 168, speed: 1.4, seed: 1)).stillAt)
        let s = try XCTUnwrap(tickUntilStill(&e, from: 150, through: 600).stillAt, "never went Still")
        send(&e, .activity(.automotive, confident: true), s + 60)             // underground garage departure
        XCTAssertEqual(e.state, .moving)
        XCTAssertNil(tickUntilStill(&e, from: s + 90, through: s + 330).stillAt)   // past the 2 min after a fallback wake
        XCTAssertEqual(tickUntilStill(&e, from: s + 360, through: s + 420).stillAt, s + 360)
    }

    // MARK: pottering or leaving

    /// Spec fixture: 5 min of slow random-direction pottering (1 step/s, 0.7 m/step, reported every 5 s; the counter restarts
    /// at each Still entry) with indoor fixes jumping up to 50 m (hAcc 30-50), away from a known place: back to Still after 3 min each time.
    func testPotteringReturnsAfter3Min() throws {
        var (e, s, _) = try stillEngine()
        let c = try XCTUnwrap(e.fence)
        var rng = SeededRandom(seed: 41)
        var steps = 0, gpsOn = 0.0, out: [Command] = []
        for i in 1...300 {
            let t = s + 900 + Double(i), before = e.state   // after the first 15 min of the stop
            steps += 1
            if i % 5 == 0 { out += send(&e, .steps(steps), t); out += send(&e, .walked(Double(steps) * 0.7), t) }
            if e.state != .still {
                gpsOn += 1
                let a = Double.random(in: 0..<(2 * .pi), using: &rng), r = Double.random(in: 0...50, using: &rng)
                let p = Geo.offset(lat: c.lat, lon: c.lon, north: r * cos(a), east: r * sin(a))
                let f = FilteredPoint(t: at(t), lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon,
                                      hAcc: Double.random(in: 30...50, using: &rng), speed: -1, kind: .moving)
                out += send(&e, .fix(f), t)
            }
            if before != .still && e.state == .still { steps = 0 }
        }
        XCTAssertLessThanOrEqual(gpsOn, 250)
        XCTAssert(out.contains { if case .log(let l) = $0 { l.detail == "potter-return" } else { false } }, "\(out)")
    }

    /// Walking straight out at 1.3 m/s between buildings (biased bursts, small hAcc): leaving is decided within 40 s of the
    /// true distance passing radius + N + 15 m, although single fixes jump back and forth.
    func testDriftOutwardIsLeaving() throws {
        var (e, s, _) = try stillEngine()
        let c = try XCTUnwrap(e.fence)
        var rng = SeededRandom(seed: 42)
        send(&e, .steps(15), s + 30)
        var left: TimeInterval?
        for i in 1...120 {
            let t = s + 30 + Double(i)
            if i % 5 == 0 { send(&e, .steps(15 + i * 2), t); send(&e, .walked(Double(15 + i * 2) * 0.7), t) }
            let bias = (i / 10) % 3 == 0 ? 30.0 : 0
            let p = Geo.offset(lat: c.lat, lon: c.lon, north: bias + rng.gaussian() * 8, east: 1.3 * Double(i) + rng.gaussian() * 8)
            let out = send(&e, .fix(FilteredPoint(t: at(t), lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon, hAcc: 10, speed: -1, kind: .moving)), t)
            XCTAssertNotEqual(e.state, .still, "returned to Still at \(i) s")
            if out.contains(log(t, "wake", "leave-drift")) { left = Double(i); break }
        }
        let crossed = (c.radius + 10 + 15) / 1.3
        let l = try XCTUnwrap(left, "never decided leaving")
        XCTAssertLessThanOrEqual(l, crossed + 40)
        XCTAssertFalse(e.wandering)
    }

    func testBackoffResetsAfter30MinRest() throws {
        // After the first 15 min of the stop, when the step backoff applies.
        var (e, s, _) = try stillEngine()
        var rng = SeededRandom(seed: 43)
        _ = wander(&e, at: s + 930, steps: 15, atLeast: 180, rng: &rng)
        _ = wander(&e, at: s + 1150, steps: 50, atLeast: 180, rng: &rng)       // threshold 150, Still again by s + 1360
        XCTAssertEqual(send(&e, .steps(15), s + 1400), [])
        for t in stride(from: s + 1430, through: s + 3150, by: 300) { send(&e, .tick, t) }
        send(&e, .steps(30), s + 3170)
        XCTAssertEqual(e.state, .moving)
    }

    // MARK: spot checks and still points

    func testSpotCheckBackoff() throws {
        var (e, s, entry) = try stillEngine()
        var delays = scheduled(entry)
        var t = s
        while t < s + 1800 {
            t += delays.last ?? 15
            XCTAssertEqual(send(&e, .spotCheckDue, t), [.startSpotCheck])
            t += 20
            let out = send(&e, .spotCheckEnded, t)
            XCTAssert(out.contains(.stopSpotCheck))
            delays += scheduled(out)
        }
        // Every 15 s for the first 15 min of the stop, then the old doubling from 30.
        let fresh = delays.prefix { $0 == 15 }
        XCTAssertGreaterThanOrEqual(fresh.count, 20)
        XCTAssertEqual(Array(delays.dropFirst(fresh.count).prefix(4)), [30, 60, 120, 240])

        send(&e, .geofenceExit, t + 1)                                       // leave, stop somewhere else
        var rng = SeededRandom(seed: 15)
        let stand = (2...500).map { standing(t + Double($0), north: 500, east: 168, rng: &rng) }
        let r = feed(&e, stand)
        XCTAssertNotNil(r.stillAt)
        XCTAssertEqual(scheduled(r.commands), [15])
    }

    func testStillPointEveryFiveMinutes() throws {
        var (e, s, entry) = try stillEngine()
        let f = try XCTUnwrap(e.fence)
        var points = stillPoints(entry)
        for i in 1...40 { points += stillPoints(send(&e, .tick, s + Double(i) * 30)) }
        XCTAssertEqual(points.map(\.t), [0, 300, 600, 900, 1200].map { at(s + $0) })
        XCTAssert(points.allSatisfy { $0.kind == .still && $0.hAcc == f.radius && $0.lat == f.lat && $0.lon == f.lon })
    }

    // MARK: no motion, deep sleep

    func testNoMotionStillStopsAndWakes() throws {
        var (e, s, _) = try stillEngine()
        let f = try XCTUnwrap(e.fence)
        let p = Geo.offset(lat: f.lat, lon: f.lon, north: 300, east: 0)
        let out = send(&e, .wakeFix(Sample(t: at(s + 60), lat: p.lat, lon: p.lon, hAcc: 20, speed: -1, course: -1),
                                    reason: "spotcheck"), s + 60)
        assertWoke(out, e, reason: "spotcheck", stillAt: s, when: s + 60)
    }

    func testDeepSleepKeepsKeepAliveAndSlowsSpotChecks() throws {
        var (e, s, entry) = try stillEngine(deepSleep: true)
        XCTAssertFalse(entry.contains(.setKeepAlive(false)))                 // keeps the app alive for spot checks
        XCTAssertEqual(scheduled(entry), [60])                               // a fresh stop checks back every minute, not every 15 min
        XCTAssertEqual(send(&e, .spotCheckDue, s + 60), [.startSpotCheck])
        XCTAssertEqual(scheduled(send(&e, .spotCheckEnded, s + 80)), [60])
        XCTAssertEqual(send(&e, .spotCheckDue, s + 900), [.startSpotCheck])
        XCTAssertEqual(scheduled(send(&e, .spotCheckEnded, s + 920)), [900]) // after 15 min spot checks go on, every 15 min
        XCTAssertEqual(e.state, .still)
    }

    func testDeepSleepToggleWhileStill() throws {
        var (e, s, _) = try stillEngine()
        let on = send(&e, .deepSleepChanged(true), s + 10)
        XCTAssertFalse(on.contains(.setKeepAlive(false)))
        XCTAssert(on.contains(log(s + 10, "deepSleep", "on")))
        XCTAssertEqual(scheduled(on), [60])                                  // still a fresh stop
        let off = send(&e, .deepSleepChanged(false), s + 100)
        XCTAssert(off.contains(.setKeepAlive(true)))
        XCTAssertEqual(scheduled(off), [30])
        XCTAssertEqual(send(&e, .spotCheckDue, s + 130), [.startSpotCheck])
    }

    // MARK: confirmed presence

    /// A reading `north` m from the fence centre, as keep-alive (`.confirmFix`) or spot check (`.wakeFix`).
    func reading(_ f: Fence, north: Double, hAcc: Double, _ t: TimeInterval, wake: Bool = false) -> MotionEvent {
        let p = Geo.offset(lat: f.lat, lon: f.lon, north: north, east: 0)
        let s = Sample(t: at(t), lat: p.lat, lon: p.lon, hAcc: hAcc, speed: -1, course: -1)
        return wake ? .wakeFix(s, reason: "spotcheck") : .confirmFix(s)
    }
    func fills(_ out: [Command]) -> [(Date, Date)] { out.compactMap { if case .fillUnconfirmed(let a, let b) = $0 { (a, b) } else { nil } } }

    func testNoConfirmationStopsStillPoints() throws {
        var (e, s, entry) = try stillEngine()
        var points = stillPoints(entry), logs: [Command] = []
        for i in 1...90 {                                                     // 45 min, no reading
            let out = send(&e, .tick, s + Double(i) * 30)
            points += stillPoints(out); logs += out.filter { if case .log = $0 { true } else { false } }
        }
        XCTAssertEqual(points.map(\.t), stride(from: 0.0, through: 1800, by: 300).map { at(s + $0) })
        XCTAssertEqual(e.state, .still)
        XCTAssertEqual(logs.filter { $0 == log(s + 2100, "still", "unconfirmed") }.count, 1)   // logged once, at the first missed point
    }

    func testConfirmFixInsideAreaKeepsStillPoints() throws {
        var (e, s, entry) = try stillEngine()
        let f = try XCTUnwrap(e.fence)
        var points = stillPoints(entry), out: [Command] = []
        for i in 1...180 {                                                    // 90 min; a keep-alive reading every 10 min
            let t = s + Double(i) * 30
            let c = i % 20 == 0 ? send(&e, reading(f, north: 60, hAcc: 65, t), t) : send(&e, .tick, t)
            points += stillPoints(c); out += c
        }
        XCTAssertEqual(points.map(\.t), stride(from: 0.0, through: 5400, by: 300).map { at(s + $0) })
        XCTAssert(fills(out).isEmpty)
        XCTAssertEqual(e.state, .still)
    }

    func testInaccurateReadingDoesNotConfirm() throws {
        var (e, s, entry) = try stillEngine()
        let f = try XCTUnwrap(e.fence)
        var points = stillPoints(entry), out: [Command] = []
        for i in 1...120 {
            let t = s + Double(i) * 30
            let c = i % 20 == 0 ? send(&e, reading(f, north: 0, hAcc: 2000, t), t) : send(&e, .tick, t)
            points += stillPoints(c); out += c
        }
        XCTAssertEqual(points.last?.t, at(s + 1800))
        XCTAssert(fills(out).isEmpty)
        XCTAssertEqual(e.state, .still)
    }

    func testConfirmationAfterGapRequestsFill() throws {
        var (e, s, _) = try stillEngine()
        let f = try XCTUnwrap(e.fence)
        for i in 1...90 { send(&e, .tick, s + Double(i) * 30) }
        let out = send(&e, reading(f, north: 10, hAcc: 30, s + 2710), s + 2710)
        XCTAssertEqual(out, [.fillUnconfirmed(from: at(s + 1800), to: at(s + 2710)), .writeStillPoint(f.stillPoint(at: at(s + 2710)))])
        XCTAssertEqual(stillPoints(send(&e, .tick, s + 3010)).map(\.t), [at(s + 3010)])   // live points resume
        // A spot-check fix inside the area confirms too.
        for i in 1...70 { send(&e, .tick, s + 3010 + Double(i) * 30) }
        let spot = send(&e, reading(f, north: 0, hAcc: 15, s + 6000, wake: true), s + 6000)
        XCTAssertEqual(fills(spot).map(\.0), [at(s + 4510)])
        XCTAssertEqual(e.state, .still)
    }

    func testReadingElsewhereAfterGapWakes() throws {
        var (e, s, _) = try stillEngine()
        let f = try XCTUnwrap(e.fence)
        for i in 1...90 { send(&e, .tick, s + Double(i) * 30) }
        let out = send(&e, reading(f, north: 300, hAcc: 20, s + 2710, wake: true), s + 2710)
        XCTAssertEqual(e.state, .moving)
        XCTAssert(out.contains(.startRecording))
        XCTAssert(out.contains(log(s + 2710, "wake", "spotcheck")))
        XCTAssert(fills(out).isEmpty)
        // Nothing confirmed the unconfirmed stretch: the departure backfill stops at the confirmed window.
        XCTAssert(out.contains(.resolveDeparture(stillSince: at(s), until: at(s + 1800))), "\(out)")
    }

    func testAirplaneModeNightIsNotAssumed() throws {
        var (e, s, _) = try stillEngine()
        let f = try XCTUnwrap(e.fence)
        XCTAssertEqual(stillPoints(send(&e, .tick, s + 3600)), [])            // a stray tick in the night writes nothing
        let out = send(&e, reading(f, north: 0, hAcc: 20, s + 28800), s + 28800)
        XCTAssertEqual(fills(out).map(\.0), [at(s)])
        XCTAssertEqual(fills(out).map(\.1), [at(s + 28800)])
    }

    func testFallbackAfterWakeDoesNotConfirm() throws {
        var (e, s, _) = try stillEngine()
        for i in 1...90 { send(&e, .tick, s + Double(i) * 30) }               // 45 min, no reading
        send(&e, .steps(15), s + 2730)                                        // a bathroom trip, no fix indoors
        XCTAssertEqual(e.state, .moving)
        var out: [Command] = []
        for i in 1...80 { out += send(&e, .tick, s + 2730 + Double(i) * 30) }
        XCTAssertEqual(e.state, .still)                                       // back by the no-fix fallback
        XCTAssertEqual(stillPoints(out), [])
    }

    func testDeepSleepDuringUnconfirmedStretchWritesNothing() throws {
        var (e, s, _) = try stillEngine()
        for i in 1...90 { send(&e, .tick, s + Double(i) * 30) }
        var out = send(&e, .deepSleepChanged(true), s + 2730)
        for i in 1...80 { out += send(&e, .tick, s + 2730 + Double(i) * 30) }
        XCTAssertEqual(stillPoints(out), [])
        let wake = send(&e, .geofenceExit, s + 6000)
        XCTAssert(wake.contains(.resolveDeparture(stillSince: at(s), until: at(s + 1800))), "\(wake)")
    }

    // MARK: known places

    /// The stop of `walkThenStand` (168 m east) plus a garden reaching 60 m north; pin 10 m north of the stop.
    func home() -> PlaceShape {
        var cells = Set<PlaceCell>()
        for n in stride(from: -10.0, through: 60, by: 5) { for east in stride(from: 153.0, through: 183, by: 5) {
            let p = Geo.offset(lat: 52.37, lon: 4.90, north: n, east: east)
            cells.insert(PlaceGrid.cell(lat: p.lat, lon: p.lon))
        } }
        let pin = Geo.offset(lat: 52.37, lon: 4.90, north: 10, east: 168)
        return PlaceShape(region: cells, pin: (pin.lat, pin.lon))
    }
    /// `walkThenStand`, with the Recorder's `.enteredPlace` when Settling begins.
    func stillAtHome() throws -> (MotionEngine, TimeInterval, [Command]) {
        var e = MotionEngine(deepSleep: false)
        var rng = SeededRandom(seed: 11)
        let fixes = route(to: 168, speed: 1.4, seed: 1) + (121...300).map { standing(TimeInterval($0), east: 168, rng: &rng) }
        for p in fixes {
            let before = e.state
            let out = e.handle(.fix(p), at: p.t)
            if e.state == .settling && before == .moving { _ = e.handle(.enteredPlace(home()), at: p.t) }
            if e.state == .still { return (e, p.t.timeIntervalSince(t0), out) }
        }
        XCTFail("never went Still")
        throw CocoaError(.featureUnsupported)
    }
    func sample(north: Double, east: Double = 168, hAcc: Double, _ t: TimeInterval) -> Sample {
        let p = Geo.offset(lat: 52.37, lon: 4.90, north: north, east: east)
        return Sample(t: at(t), lat: p.lat, lon: p.lon, hAcc: hAcc, speed: -1, course: -1)
    }

    func testKnownPlaceUsesShapeNotCircle() throws {
        var (e, s, _) = try stillAtHome()
        XCTAssertEqual(try XCTUnwrap(e.fence).radius, 20)
        XCTAssertEqual(send(&e, .wakeFix(sample(north: 50, hAcc: 5, s + 60), reason: "spotcheck"), s + 60), [])   // the garden
        XCTAssertEqual(e.state, .still)
        // Unconfirmed after 30 min, then a reading in the garden confirms presence again.
        for i in 1...80 { send(&e, .tick, s + 60 + Double(i) * 30) }
        let out = send(&e, .confirmFix(sample(north: 50, hAcc: 5, s + 2500)), s + 2500)
        XCTAssert(out.contains(.fillUnconfirmed(from: at(s + 1800), to: at(s + 2500))), "\(out)")
    }

    func testStillPointAtPin() throws {
        var (e, s, entry) = try stillAtHome()
        let pin = home().pin
        let points = stillPoints(entry) + stillPoints(send(&e, .tick, s + 300))
        XCTAssertEqual(points.count, 2)
        XCTAssert(points.allSatisfy { $0.lat == pin.lat && $0.lon == pin.lon && $0.kind == .still }, "\(points)")
    }

    func testPotteringAtPlaceNeedsFiftySteps() throws {
        var (e, s, _) = try stillAtHome()
        XCTAssertEqual(send(&e, .steps(15), s + 30), [])
        send(&e, .activity(.walking, confident: true), s + 35)
        XCTAssertEqual(send(&e, .steps(49), s + 40), [])
        send(&e, .confirmFix(sample(north: 200, hAcc: 30, s + 45)), s + 45)   // no steps wake yet: a keep-alive reading alone wakes nothing
        XCTAssertEqual(e.state, .still)
        send(&e, .steps(50), s + 60)
        send(&e, .confirmFix(sample(north: 200, hAcc: 30, s + 65)), s + 65)
        XCTAssertEqual(e.state, .moving)
    }

    /// Away from your places keep-alive readings come every ~10 s: a wrong one, or the same one repeated, is no departure; moving away is.
    func testKeepAliveAwayWakesOnlyWhenMovingAway() throws {
        var (e, s, _) = try stillEngine()
        let f = try XCTUnwrap(e.fence)
        for i in 1...60 { send(&e, reading(f, north: 400, hAcc: 65, s + Double(i) * 10), s + Double(i) * 10) }
        XCTAssertEqual(e.state, .still, "a repeated wrong position woke GPS")
        send(&e, reading(f, north: 10, hAcc: 65, s + 610), s + 610)
        send(&e, reading(f, north: 700, hAcc: 65, s + 620), s + 620)           // back inside in between: starts over
        XCTAssertEqual(e.state, .still)
        assertWoke(send(&e, reading(f, north: 1000, hAcc: 65, s + 630), s + 630), e, reason: "keepalive", stillAt: s, when: s + 630)
    }

    /// At a visible pin a steps wake runs on keep-alive readings first: no GPS until one lies outside the shape.
    func testKnownPlaceStepsWakeUsesKeepAliveFirst() throws {
        var (e, s, _) = try stillAtHome()
        var out = send(&e, .steps(50), s + 30)
        for i in 1...30 { out += send(&e, .steps(50 + i * 10), s + 30 + Double(i) * 5) }       // walking pace up to s + 180
        out += send(&e, .confirmFix(sample(north: 50, hAcc: 30, s + 181)), s + 181)            // the garden: still home
        XCTAssertFalse(out.contains(.startRecording), "\(out)")
        XCTAssertEqual(e.state, .still)
        assertWoke(send(&e, .confirmFix(sample(north: 200, hAcc: 30, s + 185)), s + 185), e, reason: "keepalive", stillAt: s, when: s + 185)

        // Or 3 min of walking pace without any outside reading.
        var (f, s2, _) = try stillAtHome()
        var started: TimeInterval?
        for i in 0...60 {
            let t = s2 + 30 + Double(i) * 5
            if send(&f, .steps(50 + i * 10), t).contains(.startRecording) { started = Double(i) * 5; break }
        }
        let after = try XCTUnwrap(started, "walking pace never started GPS")
        XCTAssert((180...215).contains(after), "GPS after \(after) s of steps")
    }

    func testKnownPlaceArmsGeofenceOnPin() throws {
        let (_, _, entry) = try stillAtHome()
        let pin = home().pin
        XCTAssert(entry.contains(.armGeofence(Fence(lat: pin.lat, lon: pin.lon, radius: 200))), "\(entry)")
    }

    // MARK: struggle mode

    /// Rides in a vehicle from 0: 60 s of precise fixes, then only rough fixes every 2 s until `end`; returns all commands with times.
    func ride(_ e: inout MotionEngine, activity: Activity = .automotive, until end: TimeInterval = 3600) -> [(TimeInterval, Command)] {
        var out: [(TimeInterval, Command)] = []
        out += send(&e, .activity(activity, confident: true), 0).map { (0, $0) }
        let precise = route(to: 60 * 30, speed: 30, seed: 5)
        for p in precise { out += send(&e, .fix(p), p.t.timeIntervalSince(t0)).map { (p.t.timeIntervalSince(t0), $0) } }
        for t in stride(from: 62.0, through: end, by: 2) {
            let r = Geo.offset(lat: precise[0].lat, lon: precise[0].lon, north: 0, east: 30 * t)   // the train runs on, ~1 km "accuracy"
            out += send(&e, .roughFix(Sample(t: at(t), lat: r.lat, lon: r.lon, hAcc: 900, speed: -1, course: -1)), t).map { (t, $0) }
            XCTAssertNotEqual(e.state, .still, "Still at \(t) s")
            if e.state == .still { break }
        }
        return out
    }

    func testStruggleAfterThreeRoughMinutesInVehicle() {
        var e = MotionEngine(deepSleep: false)
        let out = ride(&e)
        let on = out.filter { $0.1 == .setStruggle(true) }.map(\.0)
        XCTAssertEqual(on, [242])
        XCTAssert(out.contains { $0 == (242, log(242, "struggle", "on")) })
    }

    func testProbeEveryFiveMinutes() {
        var e = MotionEngine(deepSleep: false)
        let probes = ride(&e).filter { $0.1 == .probe }.map(\.0)
        XCTAssertEqual(probes, Array(stride(from: 542.0, through: 3600, by: 300)))
    }

    func testGoodFixEndsStruggle() {
        var e = MotionEngine(deepSleep: false)
        _ = ride(&e, until: 300)
        let p = route(to: 9000 + 30, speed: 30, from: 300, startEast: 9000, seed: 6)[0]
        let out = send(&e, .fix(p), 300)
        XCTAssert(out.contains(.setStruggle(false)), "\(out)")
        XCTAssert(out.contains(log(300, "struggle", "off")), "\(out)")
    }

    /// CoreMotion often reads a train as stationary: rough fixes running away from the platform still keep the ride alive.
    func testTrainReadAsStationaryStaysOneRide() {
        var e = MotionEngine(deepSleep: false)
        let out = ride(&e, activity: .stationary)
        XCTAssertNotEqual(e.state, .still)
        XCTAssert(out.contains { $0.1 == .setStruggle(true) }, "no struggle mode on a stationary-read train")
    }

    func testNoStruggleOnFoot() {
        var e = MotionEngine(deepSleep: false)
        var out: [Command] = send(&e, .activity(.walking, confident: true), 0)
        for t in stride(from: 2.0, through: 600, by: 2) { out += send(&e, .roughFix(Sample(t: at(t), lat: 52, lon: 5, hAcc: 900, speed: -1, course: -1)), t) }
        XCTAssertFalse(out.contains(.setStruggle(true)), "\(out)")
        XCTAssertEqual(e.state, .still, "rough fixes on foot kept GPS on")   // only a vehicle ride is kept alive by rough fixes
    }

    func testSpotCheckCapRisesAtPlace() throws {
        var (e, s, entry) = try stillAtHome()
        var delays = scheduled(entry)
        var t = s
        for _ in 0..<10 {
            t += delays.last ?? 30
            send(&e, .spotCheckDue, t)
            t += 20
            delays += scheduled(send(&e, .spotCheckEnded, t))
        }
        XCTAssertEqual(delays, [30, 60, 120, 240, 300, 300, 300, 300, 600, 900, 900])
    }

    func testLeavingPlaceStillWakesFast() throws {
        var (e, s, _) = try stillAtHome()
        let out = send(&e, .wakeFix(sample(north: 140, hAcc: 10, s + 60), reason: "spotcheck"), s + 60)   // 80 m past the garden
        assertWoke(out, e, reason: "spotcheck", stillAt: s, when: s + 60)
    }

    func testCandidateIsNotAPlace() throws {
        let now = t0, c = PlaceGrid.cell(lat: 52.37, lon: 4.90)
        var p = Place(id: 1, name: nil, cells: [c: 100], updatedAt: now, lastVisit: now, totalSeconds: 3600, visits: 1,
                      isCandidate: true, realDays: [Places.day(now)])
        XCTAssertNil(PlaceShape(p, at: now))
        p.isCandidate = false
        XCTAssertEqual(try XCTUnwrap(PlaceShape(p, at: now)).region, [c])
        p.realDays = []                                                       // a hidden pin
        XCTAssertNil(PlaceShape(p, at: now))
    }
}
