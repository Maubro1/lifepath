import XCTest
@testable import Core

final class CentreLinesTests: XCTestCase {
    private func of(_ t: [[CentreLines.Point]], soft: Double = 0) -> [CentreLines.Line] {
        CentreLines.of(t, width: 400, height: 300, soft: soft, beside: 2)
    }
    private func across(_ y: Double) -> [CentreLines.Point] { [(20, y), (380, y)] }
    private func middle(_ l: CentreLines.Line) -> [CentreLines.Point] { l.points.filter { $0.x > 60 && $0.x < 340 } }

    /// The bug of 0.9.47 and 0.9.48: a track beside a busy street pulled the street aside, or was pulled onto it.
    func testATrackBesideABusyStreetMovesNothing() {
        let beside: [CentreLines.Point] = [(20, 100), (120, 100), (160, 110), (240, 110), (280, 100), (380, 100)]
        let l = of(Array(repeating: across(100), count: 30) + [beside])
        XCTAssertEqual(l.count, 31)
        for t in l.prefix(30) { XCTAssertTrue(middle(t).allSatisfy { abs($0.y - 100) < 0.01 }) }
        XCTAssertTrue(l[30].points.contains { hypot($0.x - 240, $0.y - 110) < 0.01 })
    }

    func testATripOnItsOwnStaysExactlyWhereItWas() {
        let l = of([[(20, 60), (200, 60), (200, 200), (380, 240)], across(20)])
        XCTAssertEqual(l.count, 2)
        for p in l[0].points where p.x < 199 { XCTAssertEqual(p.y, 60, accuracy: 0.01) }
        XCTAssertTrue(l[0].points.contains { hypot($0.x - 200, $0.y - 200) < 0.01 })
        XCTAssertTrue(l[0].passes.allSatisfy { $0 < 2.1 })
    }

    func testBothSidesOfACanalStayApart() {
        let l = of(Array(repeating: across(100), count: 5) + Array(repeating: across(120), count: 5))
        for (i, t) in l.enumerated() { XCTAssertTrue(middle(t).allSatisfy { abs($0.y - (i < 5 ? 100 : 120)) < 2 }) }
    }

    func testPassesAreCountedAndNoTripIsLost() {
        let l = of(Array(repeating: across(150), count: 10) + [[(200, 20), (200, 280)]], soft: 5)
        XCTAssertEqual(l.count, 11)
        XCTAssertEqual(l[0].passes[l[0].passes.count / 2], 10, accuracy: 2)
        for t in l.prefix(10) { XCTAssertEqual(t.points[0].x, 20, accuracy: 0.1); XCTAssertEqual(t.points.last!.x, 380, accuracy: 0.1) }
        XCTAssertLessThan(l[10].passes[0], 2)
    }

    func testAShortDeadEndStays() {
        let l = of([[(20, 100), (200, 100), (200, 130), (200, 100), (380, 100)]], soft: 5)
        XCTAssertGreaterThan(l.flatMap(\.points).map(\.y).max()!, 120)
    }

    func testSliderPlaceAndThicknessAgree() {
        for w in [0.35, 0.8, 2.6, 5, 9] { XCTAssertEqual(LineLook.width(at: LineLook.place(w)), w, accuracy: 0.001) }
        XCTAssertEqual(LineLook.width(at: -1), 0.35)
        XCTAssertEqual(LineLook.width(at: 2), 9)
    }

    func testThicknessGrowsFromOnceToOften() {
        XCTAssertEqual(LineLook.width(1, once: 0.8, often: 2), 0.8)
        XCTAssertEqual(LineLook.width(400, once: 0.8, often: 2), 2)
        XCTAssertLessThan(LineLook.width(2, once: 0.8, often: 2), 0.95)
    }
}
