import XCTest
@testable import Core

final class MapAreaTests: XCTestCase {
    func view(_ x: Double, _ y: Double, scale: Double = 12) -> MapArea.Box {   // a phone screen, `scale` map points per screen point
        MapArea.Box(minX: x, minY: y, maxX: x + 393 * scale, maxY: y + 852 * scale)
    }

    func testAPanLoadsAheadAndRarely() {
        var x = 1.4e8, area = MapArea(around: view(x, 9e7), width: 393), loads = 0
        for _ in 0..<400 {   // ten screens to the east, a frame at a time
            x += 393 * 12 / 40
            if !area.holds(view(x, 9e7)) {
                XCTAssertTrue(area.holds(view(x, 9e7), margin: 0.45))   // the next load starts long before the edge
                area = MapArea(around: view(x, 9e7), width: 393); loads += 1
                XCTAssertTrue(area.covers(view(x, 9e7), width: 393))
            }
        }
        XCTAssertLessThanOrEqual(loads, 9)
    }

    func testSamePlaceSameArea() {
        XCTAssertEqual(MapArea(around: view(1.4e8, 9e7), width: 393), MapArea(around: view(1.4e8 + 1, 9e7 + 1), width: 393))
        let area = MapArea(around: view(1.4e8, 9e7), width: 393), closer = view(1.4e8, 9e7, scale: 6)
        XCTAssertTrue(area.holds(closer)); XCTAssertFalse(area.covers(closer, width: 393))   // zooming in: lines are there, only the detail reloads
        let world = MapArea.Box(minX: 0, minY: 0, maxX: MapArea.world, maxY: MapArea.world)
        XCTAssertTrue(MapArea(around: world, width: 393).covers(world, width: 393))   // zoomed out all the way: no endless loading
    }

    func testUpCloseNothingLoadsAgain() {   // the lines keep the shape of step 5 there, so zooming in must not bring other ones
        let far = view(1.4e8, 9e7, scale: 30), area = MapArea(around: far, width: 393, closest: 5)
        XCTAssertEqual(area, MapArea(around: far, width: 393))
        for scale in [15.0, 7, 3, 1, 0.3] {
            let near = view(1.4e8 + 393 * 15, 9e7 + 852 * 15, scale: scale)
            XCTAssertTrue(area.covers(near, width: 393, closest: 5))
            let direct = MapArea(around: near, width: 393, closest: 5)
            XCTAssertEqual(direct.step, 5); XCTAssertTrue(direct.holds(far, margin: 0))   // coming from elsewhere: as much around it
        }
    }

    func testFarChangesStayApart() {
        let a = MapArea.Box(minX: 0, minY: 0, maxX: 10, maxY: 10), b = MapArea.Box(minX: 5, minY: 0, maxX: 15, maxY: 10)
        let far = MapArea.Box(minX: 1000, minY: 1000, maxX: 1010, maxY: 1010)
        XCTAssertEqual(MapArea.joined([a, far, b]).count, 2)
        let many = (0..<500).map { MapArea.Box(minX: Double($0) * 100, minY: 0, maxX: Double($0) * 100 + 1, maxY: 1) }
        let j = MapArea.joined(many)
        XCTAssertLessThanOrEqual(j.count, 12)
        XCTAssertTrue(many.allSatisfy { m in j.contains { $0.holds(m) } })   // nothing changed is forgotten
    }
}
