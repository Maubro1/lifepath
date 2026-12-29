import Foundation
import XCTest
@testable import Core

final class EdgesTests: XCTestCase {
    private func day(_ n: Int) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + Double(n) * 86_400) }

    func testTheOutlineKnowsItsDaysAndAJourneyStaysApart() {
        var lines: [(day: Date, coords: [(lat: Double, lon: Double)])] = [(day(0), [(10, 20), (10.1, 20), (10.05, 20.05)])]
        lines.append((day(2), [(10, 20), (10.05, 20.2)]))
        lines += (3..<40).map { (day($0), [(10, 20), (10.02, 20.02)]) }
        let home = (lat: 10.0, lon: 20.0)
        let e = Edges.find(lines, home: home)!
        XCTAssertEqual(e.everyday.count, 3); XCTAssertNil(e.furthest); XCTAssertEqual(e.all, e.everyday)
        XCTAssertEqual(e.everyday.max { $0.lon < $1.lon }?.day, day(2))
        XCTAssertEqual(e.steps.map(\.day), [day(0), day(2)])   // the days after it stayed within
        XCTAssertEqual(e.at(day(1))?.outline.map(\.day), [day(0), day(0), day(0)]); XCTAssertNil(e.at(day(-1)))
        XCTAssertEqual(e.steps[1].across, Geo.distance(10, 20, 10.05, 20.2), accuracy: 1)
        XCTAssertEqual(Edges.gap(e.everyday, EdgeCorner(lat: 10.05, lon: 20.1, day: day(0))), 0)
        XCTAssertEqual(Edges.gap(e.everyday, EdgeCorner(lat: 10.2, lon: 20, day: day(0))), 11_120, accuracy: 30)
        // 200 m further is no new edge.
        XCTAssertEqual(Edges.find(lines + [(day(40), [(10, 20), (10.1018, 20)])], home: home)!.steps.count, 2)
        XCTAssertEqual(Edges.find([(day(0), [(10, 20), (10.0001, 20)])], home: home)!.steps.count, 1)
        let far = Edges.find(lines + [(day(41), [(10, 20), (25, 30)])], home: home)!
        XCTAssertEqual(far.everyday, e.everyday); XCTAssertEqual(far.furthest?.day, day(41))
        XCTAssertNil(Edges.find([], home: home))
    }
}
