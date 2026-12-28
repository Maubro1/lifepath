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
        XCTAssertEqual(e.stages.map(\.label), [.day(1), .week(1), .month(1), .now])
        XCTAssertEqual(e.stages[0].outline.map(\.day), [day(0), day(0), day(0)])
        let far = Edges.find(lines + [(day(41), [(10, 20), (25, 30)])], home: home)!
        XCTAssertEqual(far.everyday, e.everyday); XCTAssertEqual(far.furthest?.day, day(41))
        XCTAssertNil(Edges.find([], home: home))
    }
}
