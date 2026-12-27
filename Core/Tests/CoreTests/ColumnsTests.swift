import XCTest
@testable import Core

final class ColumnsTests: XCTestCase {
    private struct Dice: RandomNumberGenerator {   // the same numbers every run
        var state: UInt64 = 42
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testExactValuesComeBackBitForBit() throws {
        var dice = Dice()
        let odd: [Double?] = [0, -0.0, nil, 1, -1, .greatestFiniteMagnitude, -.greatestFiniteMagnitude, .leastNonzeroMagnitude, .infinity, -.infinity, nil, 1_798_000_000.123456]
        let times = (0..<5000).map { i -> Double? in 1_798_000_000 + Double(i) + Double.random(in: 0..<1, using: &dice) }
        for values in [odd, times, [], [nil], [nil, nil], [5]] {
            let back = try XCTUnwrap(Columns.unpack(Columns.pack(values, perUnit: nil).data, count: values.count, perUnit: nil)).values
            XCTAssertEqual(back.map { $0?.bitPattern }, values.map { $0?.bitPattern })
        }
    }

    func testStepsStayWithinHalfAStepAndPackAgainTheSame() throws {
        var dice = Dice()
        for (range, perUnit) in [(-180.0...180, 1e7), (-1...80, 100), (-1...360, 10), (0...5000, 1)] {
            let values = (0..<3000).map { _ -> Double? in Int.random(in: 0..<9, using: &dice) == 0 ? nil : Double.random(in: range, using: &dice) }
            let packed = Columns.pack(values, perUnit: perUnit)
            let back = try XCTUnwrap(Columns.unpack(packed.data, count: values.count, perUnit: perUnit))
            XCTAssertEqual(back.steps, packed.steps)
            for (a, b) in zip(values, back.values) {
                XCTAssertEqual(a == nil, b == nil)
                if let a, let b { XCTAssertEqual(a, b, accuracy: 0.5001 / perUnit) }
            }
            XCTAssertEqual(Columns.pack(back.values, perUnit: perUnit).data, packed.data)   // a backup of a restored diary loses nothing more
        }
        XCTAssertEqual(Columns.unpack(Columns.pack([-1, 0, 7], perUnit: 100).data, count: 3, perUnit: 100)?.values, [-1, 0, 7])
    }

    func testAgainstAnotherColumn() throws {
        let lat: [Double?] = [52.0901234, 52.0901299, nil, 52.09], raw: [Double?] = [52.0901301, nil, 52.1, 52.0899999]
        let a = Columns.pack(lat, perUnit: 1e7), b = Columns.pack(raw, perUnit: 1e7, against: a.steps)
        let steps = try XCTUnwrap(Columns.unpack(a.data, count: 4, perUnit: 1e7)).steps
        XCTAssertEqual(Columns.unpack(b.data, count: 4, perUnit: 1e7, against: steps)?.values, raw)
    }

    func testValuesNoStepCanHoldDoNotCrash() {
        for v in [1e300, -1e300, .infinity, -.infinity] { XCTAssertNotNil(Columns.unpack(Columns.pack([v, 1], perUnit: 1e7).data, count: 2, perUnit: 1e7)) }
    }

    func testDamagedBytesAreRefused() {
        let data = Columns.pack([1, 2, nil, 400], perUnit: 1).data
        for cut in 0..<data.count { XCTAssertNil(Columns.unpack(data.prefix(cut), count: 4, perUnit: 1)) }
        XCTAssertNil(Columns.unpack(data + [0], count: 4, perUnit: 1))
        XCTAssertNil(Columns.unpack(data, count: 5, perUnit: 1))
        XCTAssertNil(Columns.unpack(data, count: -1, perUnit: 1))
        XCTAssertNil(Columns.unpack(Data([0, 200]), count: 0, perUnit: 1))
        XCTAssertNil(Columns.unpack(data, count: 4, perUnit: 1, against: [1]))
    }
}
