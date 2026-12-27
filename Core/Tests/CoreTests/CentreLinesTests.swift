import XCTest
@testable import Core

final class CentreLinesTests: XCTestCase {
    private func of(_ t: [[CentreLines.Point]]) -> [CentreLines.Line] { CentreLines.of(t, width: 400, height: 300, reach: 7, hole: 12, beside: 4) }
    private func across(_ y: Double) -> [CentreLines.Point] { [(20, y), (380, y)] }

    func testTripsBesideEachOtherAreOneLineInTheMiddle() {
        let l = of((0..<10).map { across(100 + Double($0)) })
        XCTAssertEqual(l.count, 1)
        XCTAssertTrue(l[0].points.dropFirst(3).dropLast(3).allSatisfy { abs($0.y - 105) < 1.5 })
        XCTAssertEqual(l[0].passes[l[0].passes.count / 2], 10, accuracy: 2)
        XCTAssertGreaterThan(l[0].points.map(\.x).max()! - l[0].points.map(\.x).min()!, 350)
    }

    func testBothSidesOfACanalStayApart() {
        let l = of([across(100), across(120)])
        XCTAssertEqual(l.count, 2)
        XCTAssertTrue(l.allSatisfy { $0.passes.allSatisfy { $0 < 1.5 } })
    }

    func testACrossingStaysJoinedWithoutKinks() {
        let l = of([across(150), [(200, 20), (200, 280)]])
        XCTAssertEqual(l.count, 2)   // both go straight on
        for s in l {
            for i in s.points.indices.dropFirst().dropLast() {
                let a = s.points[i - 1], b = s.points[i], c = s.points[i + 1]
                XCTAssertLessThan(abs(atan2((b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x), (b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y))), 0.6)
            }
        }
    }

    func testAShortDeadEndStays() {
        let l = of([[(20, 100), (200, 100), (200, 130), (200, 100), (380, 100)]])
        XCTAssertGreaterThan(l.flatMap(\.points).map(\.y).max()!, 126)
    }

    func testSliderPlaceAndThicknessAgree() {
        for w in [0.4, 0.8, 2.6, 5] { XCTAssertEqual(LineLook.width(at: LineLook.place(w)), w, accuracy: 0.001) }
        XCTAssertEqual(LineLook.width(at: -1), 0.4)
        XCTAssertEqual(LineLook.width(at: 2), 5)
    }

    func testThicknessGrowsFromOnceToOften() {
        XCTAssertEqual(LineLook.width(1, once: 0.8, often: 2), 0.8)
        XCTAssertEqual(LineLook.width(400, once: 0.8, often: 2), 2)
        XCTAssertLessThan(LineLook.width(2, once: 0.8, often: 2), 0.95)
    }
}
