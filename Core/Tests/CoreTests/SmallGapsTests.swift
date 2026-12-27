import XCTest
@testable import Core

final class SmallGapsTests: XCTestCase {
    /// A narrow slit and a small hole fill; a wide gap, the outside and the soft edge of a slanted line stay exactly as they were.
    func testOnlySmallGapsFill() {
        let w = 80, h = 80
        func run(_ line: (Int, Int) -> UInt8) -> (before: [UInt8], after: [UInt8]) {
            let a = (0..<w * h).map { line($0 % w, $0 / w) }; var b = a
            b.withUnsafeMutableBufferPointer { SmallGaps.fill($0.baseAddress!, width: w, height: h, radius: 4) }
            return (a, b)
        }
        let slit = run { x, _ in (20..<30).contains(x) || (35..<45).contains(x) ? 255 : 0 }.after   // 5 wide
        XCTAssertTrue((20..<45).allSatisfy { slit[40 * w + $0] == 255 }); XCTAssertEqual(slit[40 * w + 19], 0); XCTAssertEqual(slit[40 * w + 45], 0)
        let hole = run { x, y in (20..<50).contains(x) && (20..<50).contains(y) && !((33..<38).contains(x) && (33..<38).contains(y)) ? 255 : 0 }.after
        XCTAssertEqual(hole[35 * w + 35], 255)
        let hair = run { x, _ in (20..<30).contains(x) || (31..<41).contains(x) ? 255 : x == 30 ? 140 : 0 }.after   // a faint slit of one pixel
        XCTAssertEqual(hair[40 * w + 30], 255)
        func block(_ size: Int) -> [UInt8] { run { x, y in (10..<70).contains(x) && (10..<70).contains(y) && !((30..<(30 + size)).contains(x) && (30..<(30 + size)).contains(y)) ? 255 : 0 }.after }
        XCTAssertEqual(block(16)[38 * w + 38], 255, "a small hole"); XCTAssertEqual(block(24)[42 * w + 42], 0, "a city block")
        let wide = run { x, _ in (20..<30).contains(x) || (42..<52).contains(x) ? 255 : 0 }   // 12 wide
        XCTAssertEqual(wide.before, wide.after)
        let slanted = run { x, y in UInt8(max(0, min(255, (6 - abs(Double(x) - 0.4 * Double(y) - 20)) * 200 + 128))) }
        XCTAssertEqual(slanted.before, slanted.after)
    }

    /// A band 20 pixels wide loses 3 on both sides, the middle stays full.
    func testInsetCutsEveryEdge() {
        let w = 60, h = 40
        var m = (0..<w * h).map { i -> UInt8 in (20..<40).contains(i % w) ? 255 : 0 }
        m.withUnsafeMutableBufferPointer { SmallGaps.inset($0.baseAddress!, width: w, height: h, by: 3) }
        for y in 1..<(h - 1) { XCTAssertEqual((0..<w).filter { m[y * w + $0] >= 128 }, Array(23..<37)) }
    }

    /// Shrinking averages: a slanted edge keeps in-between shades instead of steps, and full and empty stay so.
    func testShrinkingKeepsEdgesSoft() {
        let w = 60, h = 60
        var m = (0..<w * h).map { i -> UInt8 in Double(i % w) < 20 + 0.3 * Double(i / w) ? 255 : 0 }
        m.withUnsafeMutableBufferPointer { SmallGaps.shrink($0.baseAddress!, width: w, height: h, by: 3) }
        for y in 0..<20 {
            let row = (0..<20).map { Double(m[y * 20 + $0]) }, edge = (20 + 0.3 * (3 * Double(y) + 1)) / 3
            XCTAssertEqual(row.reduce(0, +) / 255, edge, accuracy: 0.2)
            XCTAssertEqual(row[2], 255); XCTAssertEqual(row[17], 0)
        }
        XCTAssertGreaterThan(Set(m[0..<400]).count, 4)
    }
}
