import XCTest
@testable import Core

final class MapNamesTests: XCTestCase {
    func testTheImportantNameWinsAndNoneOverlap() {
        let a = MapNames.Name(width: 100, height: 14, gap: 4, spots: [.init(x: 0, y: 0)])
        let b = MapNames.Name(width: 100, height: 14, gap: 4, spots: [.init(x: 40, y: 10), .init(x: 40, y: 30)])
        let placed = MapNames.placed([a, b])
        XCTAssertEqual(placed.map(\.name), [0, 1])
        XCTAssertEqual(placed[1].spot.y, 30)   // moved on to its next spot
        XCTAssertEqual(MapNames.placed([b], taken: [a]).first?.spot.y, 30)
        // Side by side but turned: the boxes around them overlap, the names don't.
        let up = MapNames.Name(width: 100, height: 14, gap: 0, spots: [.init(x: 0, y: 0, angle: .pi / 4)])
        let next = MapNames.Name(width: 100, height: 14, gap: 0, spots: [.init(x: 20, y: -20, angle: .pi / 4), .init(x: 20, y: 0, angle: .pi / 4)])
        XCTAssertEqual(MapNames.placed([up, next]).last?.spot.y, -20)
        let beside = MapNames.Name(width: 100, height: 14, gap: 0, spots: [.init(x: 12, y: -12 + 24, angle: .pi / 4), .init(x: 12, y: -12, angle: .pi / 4)])
        XCTAssertEqual(MapNames.placed([up, beside]).last?.spot.y, -12)
    }

    func testANameFollowsItsStreet() {
        let street: [MapNames.Point] = [(0, 0), (300, 0), (300, 300)]
        let spots = MapNames.along(street, width: 100)
        XCTAssertFalse(spots.isEmpty)
        for s in spots { XCTAssertTrue(s.y == 0 && s.angle == 0 && s.x <= 250 || s.x == 300 && abs(abs(s.angle) - .pi / 2) < 1e-9 && s.y >= 50, "\(s)") }   // never across the corner
        XCTAssertTrue(MapNames.along([(0, 0), (80, 0)], width: 100).isEmpty)
        XCTAssertEqual(MapNames.along([(300, 0), (0, 0)], width: 100).first?.angle, 0)   // drawn from right to left, still readable
        let kept = MapNames.along([(0, 0), (1000, 0)], width: 100, kept: [(123, 4)])
        XCTAssertEqual(kept.first?.x ?? 0, 123, accuracy: 1e-9)   // stays where it stood
    }

    func testALongStreetIsNamedAgain() {
        let n = MapNames.Name(width: 100, height: 14, gap: 4, spots: MapNames.along([(0, 0), (2000, 0)], width: 100), again: 450)
        let xs = MapNames.placed([n]).map(\.spot.x).sorted()
        XCTAssertGreaterThan(xs.count, 2)
        for (a, b) in zip(xs, xs.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, 450) }
    }

    func testPiecesOfAStreetJoin() {
        let lines = MapNames.joined([(2, 3, [(10, 0), (20, 0)]), (2, 1, [(10, 0), (0, 0)]), (3, 4, [(20, 0), (30, 0)]), (8, 9, [(90, 0), (99, 0)])])
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].map(\.x).sorted(), [0, 10, 20, 30])
        XCTAssertEqual(MapNames.joined([(1, 1, [(0, 0), (5, 5), (0, 0)])]).count, 1)   // a loop ends
        XCTAssertEqual(MapNames.wrapped("Breedstraat en Plompetorengracht en omgeving", most: 17), ["Breedstraat en", "Plompetorengracht", "en omgeving"])
    }
}
