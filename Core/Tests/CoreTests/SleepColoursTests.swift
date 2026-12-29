import XCTest
@testable import Core

final class SleepColoursTests: XCTestCase {
    private func spots(_ n: Int) -> [SleepSpot] { (0..<n).map { SleepSpot(lat: 10 + Double($0), lon: 20, placeId: nil, nights: 9) } }

    func testAChoiceChangesOnlyTheOneThatHadThatColour() {
        let s = spots(5)
        XCTAssertEqual(SleepColours.of(s, []), [0, 1, 2, 3, 4])
        let c = SleepColours.choosing(3, for: s[0], in: [])
        XCTAssertEqual(SleepColours.of(s, c), [3, 1, 2, 0, 4])
    }

    func testChoosingAgainReplacesEvenWhenThePlaceMovedALittle() {
        var s = spots(2)
        let c = SleepColours.choosing(5, for: s[1], in: [])
        s[1].lat += 0.001   // 111 m
        XCTAssertEqual(SleepColours.of(s, c), [0, 5])
        XCTAssertEqual(SleepColours.choosing(7, for: s[1], in: c).map(\.colour), [7])
    }

    func testMorePlacesThanColoursAndAnUnknownChoice() {
        let n = SleepColours.all.count, s = spots(n + 2)
        XCTAssertEqual(SleepColours.of(s, []).filter { $0 == nil }.count, 2)
        XCTAssertEqual(SleepColours.of(spots(1), [.init(lat: 10, lon: 20, colour: 99)]), [0])
    }
}
