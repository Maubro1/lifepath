import XCTest
@testable import Core

final class DayPartsTests: XCTestCase {
    func testCutsTheDay() {
        let r = DayParts(stays: [(0...8, 1), (8.5...9, 2), (9.04...12, 2), (13...13.2, nil)], recorded: [8...8.5, 9...9.04, 12...12.25], end: 15)
        XCTAssertEqual(r.pieces.map(\.kind), [.stay(0), .moving, .stay(1), .moving, .unknown, .stay(3), .unknown])
        XCTAssertEqual(r.pieces.last?.to, 15)
        XCTAssertEqual(r.pieces[2].to, 12, accuracy: 0.02)
    }

    func testHalfAnHourOfSilenceIsOnTheWay() {
        XCTAssertEqual(DayParts(stays: [(0...8, 1), (8.5...24, 2)], recorded: []).pieces.map(\.kind), [.stay(0), .moving, .stay(1)])
        XCTAssertEqual(DayParts(stays: [(0...8, 1), (8.6...24, 2)], recorded: []).pieces.map(\.kind), [.stay(0), .unknown, .stay(1)])
        XCTAssertEqual(DayParts(stays: [(0.2...24, 1)], recorded: []).pieces.map(\.kind), [.unknown, .stay(0)])   // before the first moment nothing is known
        XCTAssertEqual(DayParts(stays: [], recorded: []).pieces.map(\.kind), [.unknown])
        XCTAssertTrue(DayParts(stays: [], recorded: [], end: 0).pieces.isEmpty)
    }

    func testAShortStopHasRoomForAThumb() {
        let r = DayParts(stays: [(0...8, 1), (12...12.1, 2), (12.3...12.4, 3), (18...24, 1)], recorded: [8...12, 12.1...12.3, 12.4...18])
        let inside = stride(from: 0.0, through: 24, by: 0.01).filter { let h = r.hour(finger: $0); return h >= 12 && h <= 12.1 }.count
        XCTAssertGreaterThan(inside, 25)   // a quarter of an hour on the bar for six minutes
        var last = -1.0
        for x in stride(from: 0.0, through: 24, by: 0.01) { let h = r.hour(finger: x); XCTAssertGreaterThanOrEqual(h, last); last = h }
        XCTAssertEqual(r.hour(finger: 24), 24)
    }

    func testFollowsALineThereAndBack() {
        let out = (0...50).map { (lat: 52.0, lon: 5 + Double($0) * 0.001) }, line = out + out.reversed().dropFirst()
        let track = stride(from: 0, to: line.count, by: 10).map { (lat: line[$0].lat + 0.0002, lon: line[$0].lon) }
        XCTAssertEqual(DayParts.follow(line, track), Array(stride(from: 0, to: line.count, by: 10)))
        XCTAssertEqual(DayParts.follow([], track), [])
    }
}
