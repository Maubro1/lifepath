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

    func testTripsAlongAStreetCount() {
        var p = MapPasses(cell: 9)
        for off in [0.0, 4, -5] { p.add([[(0, off), (300, off)], [(300, off), (0, off)]]) }   // up and down is one trip
        p.add([[(150, -200), (150, 200)]])   // across
        XCTAssertEqual(p.along((50, 0), (200, 0)), 3)
        XCTAssertEqual(p.along((200, 2), (50, 2)), 3)
        XCTAssertEqual(p.along((0, 60), (300, 60)), 0)
        XCTAssertEqual(p.along((150, 40), (150, 160)), 1)
        XCTAssertTrue(p.near([(100, 20)])); XCTAssertFalse(p.near([(5000, 5000)]))
    }

    func testPiecesOfAStreetJoin() {
        // At a fork the straight one, not the first.
        XCTAssertEqual(MapNames.joined([(1, 2, [(0, 0), (10, 0)]), (2, 3, [(10, 0), (10, 9)]), (2, 4, [(10, 0), (20, 1)])]).first?.map(\.x).max(), 20)

        let lines = MapNames.joined([(2, 3, [(10, 0), (20, 0)]), (2, 1, [(10, 0), (0, 0)]), (3, 4, [(20, 0), (30, 0)]), (8, 9, [(90, 0), (99, 0)])])
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].map(\.x).sorted(), [0, 10, 20, 30])
        XCTAssertEqual(MapNames.joined([(1, 1, [(0, 0), (5, 5), (0, 0)])]).count, 1)   // a loop ends
        XCTAssertEqual(MapNames.wrapped("Breedstraat en Plompetorengracht en omgeving", most: 17), ["Breedstraat en", "Plompetorengracht", "en omgeving"])
    }

    func testANameStepsAsideForAMainRoad() {
        let wide = MapNames.Name(width: 40, height: 10, gap: 5, spots: [.init(x: 0, y: 0), .init(x: 0, y: 50)])
        var short = MapNames.Name(width: 40, height: 10, gap: 5, spots: [.init(x: 10, y: 0)])
        XCTAssertEqual(MapNames.placed([wide, short]).map(\.name), [0])
        short.main = true
        let r = MapNames.placed([wide, short])
        XCTAssertEqual(r.map(\.name), [0, 1])
        XCTAssertEqual(r.map(\.spot.y), [50, 0])
    }

    func testNamesOnTheMapStayPut() {
        func name(_ x: Double, held: [MapNames.Spot] = []) -> MapNames.Name { .init(width: 40, height: 10, gap: 5, spots: [.init(x: x, y: 0), .init(x: x + 100, y: 0)], held: held) }
        // A more important new name in the way: the one that stands there stays, the new one looks elsewhere.
        let r = MapNames.placed([name(0), name(500, held: [.init(x: 10, y: 0)])])
        XCTAssertEqual(r.first { $0.name == 1 }?.spot.x, 10)
        XCTAssertEqual(r.first { $0.name == 0 }?.spot.x, 100)
        // Closer than a new name may come is fine, touching is not: then the less important one goes, and nothing new comes while zooming.
        XCTAssertEqual(MapNames.placed([name(0, held: [.init(x: 0, y: 0)]), name(500, held: [.init(x: 41, y: 0)]), name(900)], onlyHeld: true).map(\.name), [0, 1])
        XCTAssertEqual(MapNames.placed([name(0, held: [.init(x: 0, y: 0)]), name(500, held: [.init(x: 39, y: 0)])], onlyHeld: true).map(\.name), [0])
    }
}
