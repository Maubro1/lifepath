import XCTest
@testable import Core

final class HeatRampTests: XCTestCase {
    func testRampTransparentAtZero() {
        XCTAssertEqual(HeatRamp.colour(0).a, 0)
        XCTAssertGreaterThan(HeatRamp.colour(0.05).a, 0)
    }

    func testRampEndsLight() {
        // The most-walked routes glow with a light core, lighter than cherry.
        let top = HeatRamp.colour(1)
        XCTAssertEqual(top.a, 1, accuracy: 1e-9)
        XCTAssertGreaterThan(top.r + top.g + top.b, Double(0xB2 + 0x36 + 0x2C) / 255)
    }

    func testRampPassesThroughPalette() {
        let mid = HeatRamp.colour(0.5)
        XCTAssertGreaterThan(mid.r, mid.b)   // warm all the way
    }

    func testLevelLog() {
        XCTAssertEqual(HeatRamp.level(count: 0, max: 50), 0)
        XCTAssertEqual(HeatRamp.level(count: 50, max: 50), 1, accuracy: 1e-9)
        XCTAssertLessThan(HeatRamp.level(count: 5, max: 50), HeatRamp.level(count: 6, max: 50))
        XCTAssertGreaterThan(HeatRamp.level(count: 5, max: 50), 0.3)   // a few walks already show clearly (log, not linear)
        XCTAssertLessThan(HeatRamp.level(count: 40, max: 450), 0.6)    // the hottest spot sets the scale: 40 passes are no longer full heat
        XCTAssertLessThan(HeatRamp.level(count: 200, max: 450), 0.9)   // number two stays below number one
        XCTAssertEqual(HeatRamp.level(count: 1, max: 100_000), HeatRamp.level(count: 1, max: 50), accuracy: 1e-9)   // one walk never fades away
        XCTAssertEqual(HeatRamp.level(count: 80, max: 50), 1)        // clamped
        XCTAssertEqual(HeatRamp.level(count: 3, max: 0), 0)
    }

    func testOftenAndLongBothHeat() {
        func at(_ h: Double) -> Date { Date(timeIntervalSince1970: h * 3600) }
        let v = [Visit(start: at(0), end: at(1), placeId: 1), Visit(start: at(5), end: at(6), placeId: 1), Visit(start: at(10), end: at(12), placeId: 2),
                 Visit(start: at(20), end: at(30), placeId: 3), Visit(start: at(0), end: at(9), placeId: nil)]
        let s = HeatRamp.stays(v, from: at(0.5), to: at(24))
        XCTAssertEqual(s[1] ?? 0, 3.5, accuracy: 1e-9)   // twice, and only the time inside the period
        XCTAssertEqual(s[2] ?? 0, 3, accuracy: 1e-9)
        XCTAssertEqual(s[3] ?? 0, 5, accuracy: 1e-9)     // still there when the period ends
        XCTAssertEqual(s.count, 3)
    }

    func testOneWalkStaysFaint() {
        // A young diary: the busiest spot has one pass, yet that pass must not saturate.
        let one = HeatRamp.level(count: 1, max: 1)
        XCTAssertLessThan(one, 0.25)
        XCTAssertLessThan(HeatRamp.colour(one).a, 0.2)   // half of v0.9.0's first trace
        XCTAssertLessThan(one, HeatRamp.level(count: 5, max: 5))
        XCTAssertLessThan(HeatRamp.level(count: 5, max: 5), HeatRamp.level(count: 40, max: 40))
        XCTAssertEqual(HeatRamp.level(count: 40, max: 40), 1, accuracy: 1e-9)
    }
}
