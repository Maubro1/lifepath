import XCTest
@testable import Core

final class TallyTests: XCTestCase {
    func testARunCutOffGoesOnWhereItWas() {
        let first = Tally(left: 400, job: "9.8", stored: nil)
        XCTAssertEqual([first.done, first.total], [0, 400])
        let next = Tally(left: 135, job: "9.8", stored: first.text("9.8"))
        XCTAssertEqual([next.done, next.total], [265, 400])
        XCTAssertEqual(next.share(35), 0.75)
        XCTAssertEqual(Tally(left: 450, job: "9.8", stored: first.text("9.8")).total, 450)   // more than it began with
        XCTAssertEqual(Tally(left: 135, job: "9.9", stored: first.text("9.8")).total, 135)   // another job
    }
}
