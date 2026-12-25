import XCTest
@testable import Core

final class MapIndexTests: XCTestCase {
    private func index(format: Int = 1, file: String = "at-2026-01-05.sqlite", bounds: String = ",\"bounds\":[46.3,9.5,49.1,17.2]") -> Data {
        Data("{\"format\":\(format),\"regions\":[{\"id\":\"at\",\"name\":\"Austria\",\"date\":\"2026-01-05\",\"file\":\"\(file)\",\"bytes\":5,\"sha256\":\"ab\"\(bounds)}]}".utf8)
    }

    func testReadsRegionsAndRefusesUnsafeNames() throws {
        XCTAssertEqual(try MapIndex.regions(index()).first?.bounds, [46.3, 9.5, 49.1, 17.2])
        XCTAssertEqual(try MapIndex.regions(index(bounds: "")).first?.name, "Austria")
        for bad in ["../at-1.sqlite", "at-/../x.sqlite", "de-2026-01-05.sqlite", "at-2026-01-05.zip"] {
            XCTAssertTrue(try MapIndex.regions(index(file: bad)).isEmpty, bad)
        }
        XCTAssertTrue(try MapIndex.regions(index(bounds: ",\"bounds\":[1]")).isEmpty)
        XCTAssertThrowsError(try MapIndex.regions(index(format: 2))) { XCTAssertTrue($0 is MapIndex.NeedsUpdate) }
    }

    func testDueWhenMissingOrTwoMonthsNewer() {
        XCTAssertTrue(MapIndex.due(installed: nil, offered: "2026-01-05"))
        XCTAssertFalse(MapIndex.due(installed: "2026-01-05", offered: "2026-01-05"))
        XCTAssertFalse(MapIndex.due(installed: "2026-01-05", offered: "2026-03-05"))   // 59 days
        XCTAssertTrue(MapIndex.due(installed: "2026-01-05", offered: "2026-03-06"))
        XCTAssertFalse(MapIndex.due(installed: "2026-03-06", offered: "2026-01-05"))
    }
}
