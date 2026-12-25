import XCTest
@testable import Core

final class StationsTests: XCTestCase {
    func testNearestStationWithinRadius() throws {
        var data = Data()
        for v in [5_200_000, 500_000, 5_200_100, 500_000, 5_300_000, 500_000] as [Int32] { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let s = Stations(data)
        XCTAssertEqual(s.count, 3)
        XCTAssertEqual(try XCTUnwrap(s.distance(lat: 52.0012, lon: 5, within: 300)), 22, accuracy: 1)
        XCTAssertNil(s.distance(lat: 52.01, lon: 5, within: 300))
        XCTAssertNil(s.distance(lat: 52, lon: 5.01, within: 300))
        XCTAssertNil(Stations(Data()).distance(lat: 52, lon: 5, within: 300))
    }
}
