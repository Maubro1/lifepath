import XCTest
@testable import Core

final class ContoursTests: XCTestCase {
    /// A soft-edged picture of `inside(distance) > 0`, half bright on the edge.
    private func shapes(_ w: Int, _ h: Int, _ depth: (Double, Double) -> Double) -> [Contours.Shape] {
        let f = (0..<w * h).map { UInt8(max(0, min(255, 127.5 + 50 * depth(Double($0 % w), Double($0 / w))))) }
        return f.withUnsafeBufferPointer { Contours.shapes($0, width: w, height: h, cut: 127.5, within: 0.03, least: 2) }
    }

    func testRingWithAnIslandInItsHole() {
        let s = shapes(80, 70) { x, y in
            let d = hypot(x - 40, y - 35)
            return max(min(30 - d, d - 20), 6 - d)
        }.sorted { $0.outer.count > $1.outer.count }
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s.map(\.holes.count), [1, 0])   // the hole belongs to the ring, not to the island in it
        for (ring, r) in [(s[0].outer, 30.0), (s[0].holes[0], 20), (s[1].outer, 6)] {
            for p in ring { XCTAssertEqual(hypot(p.x - 40, p.y - 35), r, accuracy: 0.06) }
        }
        XCTAssertLessThan(s[0].outer.count, 130)   // about 240 pixel borders crossed
    }

    func testEdgeOfThePictureClosesAndSpecksGo() {
        let s = shapes(40, 40) { x, y in max(3 - abs(y - 20 - x * 0.25), 0.6 - hypot(x - 30, y - 5)) }
        XCTAssertEqual(s.count, 1)   // a band from side to side; the speck is left out
        XCTAssertLessThan(s[0].outer.count, 20)
        // Two corners touching: every ring still closes.
        let d = shapes(12, 12) { x, y in (x < 6) == (y < 6) && x > 1 && y > 1 && x < 10 && y < 10 ? 1 : -1 }
        XCTAssertEqual(d.count, 2)
    }
}
