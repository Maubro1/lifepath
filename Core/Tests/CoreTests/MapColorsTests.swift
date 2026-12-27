import XCTest
@testable import Core

final class MapColorsTests: XCTestCase {
    func testUnknownSpeedsTakeMedian() {
        XCTAssertEqual(MapColors.filledSpeeds([-1, 1, 5, 3, -1]), [3, 1, 5, 3, 3])
        XCTAssertEqual(MapColors.filledSpeeds([-1, -1]), [0, 0])
    }

    func testPointModesAndDominant() {
        func d(_ i: Int) -> Date { Date(timeIntervalSince1970: Double(i) * 10) }
        let s = [ModeStretch(seq: 0, mode: .walk, confidence: 0.9, start: d(0), end: d(1)),
                 ModeStretch(seq: 1, mode: .car, confidence: 0.3, start: d(2), end: d(3)),
                 ModeStretch(seq: 2, mode: .bike, confidence: 0.8, start: d(4), end: d(9))]
        XCTAssertEqual(MapColors.pointModes(s, times: (0..<5).map(d)), [.walk, .walk, nil, nil, .bike])
        XCTAssertEqual(MapColors.pointModes(s, times: (4..<10).map(d)), [TravelMode?](repeating: .bike, count: 6))   // a part of the trip lines up
        XCTAssertEqual(MapColors.dominantMode(s), .bike)
        XCTAssertNil(MapColors.dominantMode([s[1]]))
    }
}
