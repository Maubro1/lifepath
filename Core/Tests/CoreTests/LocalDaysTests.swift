import Foundation
import XCTest
@testable import Core

final class LocalDaysTests: XCTestCase {
    private let iso = ISO8601DateFormatter()
    private func t(_ s: String) -> Date { iso.date(from: s)! }
    private func day(_ s: String, _ zone: String) -> LocalDay { Zones([(.distantPast, zone)]).days(from: t(s), to: t(s))[0] }
    private func span(_ k: Span.Kind, _ a: String, _ b: String, _ lat: Double = 52, _ lon: Double = 5) -> Span {
        Span(kind: k, start: t(a), end: t(b), lat: lat, lon: lon)
    }

    func testSunAgainstOfficialTimes() {
        // US Naval Observatory / national services, to the minute.
        func check(_ d: LocalDay, _ lat: Double, _ lon: Double, _ rise: Double, _ set: Double, line: UInt = #line) {
            guard case let .up(a, b) = Sun.light(on: d, lat: lat, lon: lon) else { return XCTFail("no sun", line: line) }
            XCTAssertEqual(d.clock(a), rise, accuracy: 0.06, line: line); XCTAssertEqual(d.clock(b), set, accuracy: 0.06, line: line)
        }
        check(day("2026-12-21T12:00:00Z", "Europe/Amsterdam"), 52.1, 5.1, 8.75, 16.5)
        check(day("2026-06-21T12:00:00Z", "Europe/Amsterdam"), 52.1, 5.1, 5.31, 22.05)
        if case let .up(a, b) = Sun.light(on: day("2026-12-21T12:00:00Z", "Europe/Amsterdam"), lat: 52.1, lon: 5.1),
           case let .up(c, d) = Sun.light(on: day("2026-12-21T12:00:00Z", "Europe/Amsterdam"), lat: 52.1, lon: 5.1, dusk: true) {
            XCTAssertEqual(a.timeIntervalSince(c) / 60, 39, accuracy: 4); XCTAssertEqual(d.timeIntervalSince(b) / 60, 39, accuracy: 4)
        } else { XCTFail("no sun") }
        XCTAssertEqual(Sun.light(on: day("2026-06-21T12:00:00Z", "Europe/Oslo"), lat: 69.6, lon: 18.9), .always)
        XCTAssertEqual(Sun.light(on: day("2026-12-21T12:00:00Z", "Europe/Oslo"), lat: 69.6, lon: 18.9), .never)
        // Far from Greenwich the sun still belongs to the local day.
        guard case let .up(a, b) = Sun.light(on: day("2026-03-20T12:00:00Z", "Pacific/Auckland"), lat: -36.8, lon: 174.8) else { return XCTFail() }
        let nz = day("2026-03-20T12:00:00Z", "Pacific/Auckland")
        XCTAssertTrue(a > nz.start && b < nz.end)
    }

    func testDaysFollowTheClockChangeAndTheFlight() {
        let short = day("2026-03-29T12:00:00Z", "Europe/Amsterdam")
        XCTAssertEqual(short.end.timeIntervalSince(short.start), 23 * 3600)
        XCTAssertEqual(short.clock(t("2026-03-29T10:00:00Z")), 12)
        XCTAssertEqual(short.clock(short.start), 0)
        let z = Zones([(t("2026-01-01T00:00:00Z"), "Europe/Amsterdam"), (t("2026-05-10T08:00:00Z"), "Asia/Shanghai"), (t("2026-05-14T08:00:00Z"), "Europe/Amsterdam")])
        let d = z.days(from: t("2026-05-08T12:00:00Z"), to: t("2026-05-16T12:00:00Z"))
        XCTAssertEqual(d.map(\.key), (8...16).map { String(format: "2026-05-%02d", $0) })
        for (a, b) in zip(d, d.dropFirst()) { XCTAssertEqual(a.end, b.start) }
        XCTAssertEqual(d[4].clock(t("2026-05-12T04:00:00Z")), 12)   // noon in China
    }

    func testAnOutingIsSplitWhereTheSunGoesDown() {
        let days = Zones([(.distantPast, "Europe/Amsterdam")]).days(from: t("2026-12-21T12:00:00Z"), to: t("2026-12-21T12:00:00Z"))
        let o = Outside.days(days, [span(.recorded, "2026-12-20T23:00:00Z", "2026-12-21T23:00:00Z"), span(.outside, "2026-12-21T15:00:00Z", "2026-12-21T17:00:00Z")])
        XCTAssertEqual(o[0].recorded, [0...24])
        XCTAssertEqual(o[0].light[0].upperBound, 16.5, accuracy: 0.06)
        XCTAssertEqual(o[0].dark[0].upperBound, 18)
    }

    func testUsualHoursCountDaysNotMinutes() {
        let days = Zones([(.distantPast, "Europe/Amsterdam")]).days(from: t("2026-11-02T12:00:00Z"), to: t("2026-12-06T12:00:00Z"))
        XCTAssertEqual(days.count, 35)   // Monday to Sunday, five weeks
        // One long afternoon, and a short walk at 18:00 on every other day; one day hardly recorded.
        let set = OutsideDays(days.enumerated().map { i, d in
            OutsideDay(day: d, recorded: i == 3 ? [0...5] : [0...24], sun: 8...17, light: i == 0 ? [12...17] : [], dark: i == 0 || i == 3 ? [] : [18.1...18.6])
        })
        XCTAssertEqual(set.weeks.map(\.days.count), [7, 7, 7, 7, 7]); XCTAssertEqual(set.months.map(\.days.count), [29, 6])
        let f = set.facts(0..<35)
        XCTAssertEqual(f.peak, 18..<19); XCTAssertEqual(f.hours[18].out, 33); XCTAssertEqual(f.hours[18].of, 34)
        XCTAssertEqual(f.usual!, 0.5, accuracy: 0.001); XCTAssertEqual(f.full, 34); XCTAssertEqual(f.daylight!, 5 / (5 + 33 * 0.5), accuracy: 0.001)
        XCTAssertNil(set.facts(0..<6).peak); XCTAssertNil(set.facts(0..<4).usual)
        XCTAssertTrue(set.ready); XCTAssertNil(set.weeks[0].quarters.first(where: { $0 == nil }) ?? nil)
        XCTAssertGreaterThan(set.weeks[1].quarters[73]!, 0.9); XCTAssertEqual(OutsideDays([]).facts(0..<0).full, 0)
    }

    func testNightsAtAPinAtANamelessSpotFilledInAndUnknown() {
        let days = Zones([(.distantPast, "Europe/Amsterdam")]).days(from: t("2026-11-01T12:00:00Z"), to: t("2026-11-05T12:00:00Z"))
        let stays = [span(.stay, "2026-11-01T21:00:00Z", "2026-11-02T07:00:00Z"), span(.stay, "2026-11-02T21:00:00Z", "2026-11-03T07:00:00Z", 51, 4),
                     span(.stay, "2026-11-04T05:00:00Z", "2026-11-04T06:00:00Z")]
        let r = Nights.find(days, stays: stays.map { ($0, nil) }, pins: [(7, 52.0005, 5)], fixed: ["2026-11-04": (51.0003, 4)])
        XCTAssertEqual(r.nights.map(\.spot), [0, 1, nil, 1])
        XCTAssertEqual(r.nights.map(\.byHand), [false, false, false, true])
        XCTAssertEqual(r.spots.map(\.placeId), [7, nil]); XCTAssertEqual(r.spots.map(\.nights), [1, 2])
    }

    func testOutsideIsWalkingAndNotRidingOrSitting() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func run(_ a: Double, _ b: Double, _ speed: Double, from: Double) -> [FilteredPoint] {
            stride(from: a, to: b, by: 10).map { s in
                let lat = 10 + (from + (s - a) * speed) / 111_195
                return FilteredPoint(t: t0.addingTimeInterval(s), lat: lat, lon: 20, rawLat: lat, rawLon: 20, hAcc: 10, speed: speed, kind: .moving)
            }
        }
        let walk = run(1200, 2400, 1.4, from: 0), sit = run(0, 1200, 0, from: 0)
        let out = Spans.find(sit + walk + run(2400, 3600, 20, from: 1680), vehicles: []).filter { $0.kind == .outside }
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].start.timeIntervalSince(t0), 1200, accuracy: 120); XCTAssertEqual(out[0].end.timeIntervalSince(t0), 2400, accuracy: 180)
        XCTAssertTrue(Spans.outside(sit + walk, vehicles: [(t0, t0 + 9000)]).isEmpty)
        XCTAssertEqual(Spans.recorded(sit + walk).last!.end, walk.last!.t)
    }
}
