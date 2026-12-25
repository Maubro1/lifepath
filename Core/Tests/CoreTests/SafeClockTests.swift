import XCTest
@testable import Core

final class SafeClockTests: XCTestCase {
    private let day = 86_400.0
    private func w(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_796_345_000 + s) }

    func testAShortChangeNeverReachesTheDiary() {
        var c = SafeClock()
        XCTAssertEqual(c.read(wall: w(0), steady: 0), w(0))
        XCTAssertEqual(c.read(wall: w(28_800.4), steady: 28_800), w(28_800.4), "a night asleep and a small correction are no change")
        // A day ahead, another day, and back, within three minutes.
        XCTAssertEqual(c.read(wall: w(28_860 + day), steady: 28_860).timeIntervalSince(w(28_860)), 0, accuracy: 1)
        XCTAssertEqual(c.offset, day, accuracy: 1)
        XCTAssertEqual(c.read(wall: w(28_900 + 2 * day), steady: 28_900).timeIntervalSince(w(28_900)), 0, accuracy: 1)
        XCTAssertNil(c.follow())
        XCTAssertEqual(c.read(wall: w(29_000), steady: 29_000), w(29_000))
        XCTAssertEqual(c.offset, 0)
        XCTAssertNil(c.follow())
    }

    func testAChangeThatStaysIsFollowedAndSettingItBackIsBelievedAtOnce() {
        for shift in [day, -day] {
            var c = SafeClock()
            _ = c.read(wall: w(0), steady: 0)
            _ = c.read(wall: w(10 + shift), steady: 10)
            XCTAssertNil(c.follow())
            XCTAssertEqual(c.read(wall: w(3700 + shift), steady: 3700), w(3700))
            XCTAssertEqual(c.follow(), shift)
            XCTAssertEqual(c.read(wall: w(3710 + shift), steady: 3710), w(3710 + shift))
            _ = c.read(wall: w(9000), steady: 9000)
            XCTAssertEqual(c.follow(), -shift)
            XCTAssertEqual(c.read(wall: w(9010), steady: 9010), w(9010))
            XCTAssertNil(c.follow())
        }
    }

    /// A night through the engine: with the phone's own clock it asks to fill a day of rest, then writes nothing for two days.
    func testAClockSetAheadAndBackDuringARest() {
        func night(safe: Bool) -> (filled: Double, stills: [Date]) {
            var e = MotionEngine(deepSleep: false), c = SafeClock(), filled = 0.0, stills: [Date] = []
            func send(_ event: MotionEvent, _ s: Double, ahead: Double = 0) {
                let now = safe ? c.read(wall: w(s + ahead), steady: s) : w(s + ahead)
                for case let cmd in e.handle(event, at: now) {
                    if case .fillUnconfirmed(let a, let b) = cmd { filled += b.timeIntervalSince(a) }
                    if case .writeStillPoint(let p) = cmd { stills.append(p.t) }
                }
            }
            for i in 0...200 { let t = c.read(wall: w(Double(i)), steady: Double(i)); send(.fix(FilteredPoint(t: t, lat: 52, lon: 5, rawLat: 52, rawLon: 5, hAcc: 10, speed: 0, kind: .moving)), Double(i)) }
            let here = Sample(t: w(0), lat: 52, lon: 5, hAcc: 40, speed: -1, course: -1)
            for s in stride(from: 210.0, through: 14_400, by: 30) {
                send(.confirmFix(here), s, ahead: (3600..<3660).contains(s) ? day : (3660..<3780).contains(s) ? 2 * day : 0)
            }
            return (filled, stills)
        }
        let plain = night(safe: false), safe = night(safe: true)
        XCTAssertGreaterThan(plain.filled, 1.9 * day, "what happened")
        XCTAssertEqual(safe.filled, 0)
        XCTAssertLessThanOrEqual(safe.stills.max()!, w(14_400))
        XCTAssertGreaterThan(safe.stills.filter { $0 > w(3800) }.count, 30, "the rest goes on being recorded")
        XCTAssertTrue(plain.stills.filter { $0 > w(3800) && $0 < w(14_400) }.isEmpty)
    }

    /// A clock set back while moving: every fix is older than the last one, so the filter stored nothing until time caught up.
    func testAClockSetBackWhileMovingLosesNoFix() {
        func stored(safe: Bool) -> Int {
            var f = TrackFilter(quality: .balanced), c = SafeClock(), n = 0
            for i in 0..<120 {
                let wall = w(Double(i) - (i < 60 ? 0 : 7200)), now = c.read(wall: wall, steady: Double(i))
                let s = Sample(t: safe ? now : wall, lat: 52 + Double(i) * 1e-5, lon: 5, hAcc: 8, speed: 1.1, course: 0)
                if f.process(s, receivedAt: safe ? now : wall, activity: .walking) != nil { n += 1 }
            }
            return n
        }
        XCTAssertEqual(stored(safe: false), 60)
        XCTAssertEqual(stored(safe: true), 120)
    }
}
