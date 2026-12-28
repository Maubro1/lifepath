import Foundation
import XCTest
@testable import Core

final class StaysTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    /// Every 10 s from `a` to `b` seconds, metres north of a made-up spot.
    private func run(_ a: Double, _ b: Double, _ kind: PointKind = .moving, north: (Double) -> Double = { _ in 0 }) -> [FilteredPoint] {
        stride(from: a, to: b, by: 10).map { s in
            let lat = 10 + north(s) / 111_195
            return FilteredPoint(t: t0.addingTimeInterval(s), lat: lat, lon: 20, rawLat: lat, rawLon: 20, hAcc: 10, speed: 0, kind: kind)
        }
    }
    private func times(_ s: [Stay]) -> [[Double]] { s.map { [$0.start.timeIntervalSince(t0), $0.end.timeIntervalSince(t0)] } }

    func testANightSavedAsMovingIsAStay() {
        XCTAssertEqual(times(Stays.find(run(0, 28_800))), [[0, 28_790]])
    }

    func testAWalkIsNoStay() {
        XCTAssertEqual(Stays.find(run(0, 3600) { $0 * 1.3 }), [])
    }

    func testAShortStopIsNoStayAndALeavingEndsAtTheLastFixInside() {
        XCTAssertEqual(Stays.find(run(0, 540)), [])
        let s = Stays.find(run(0, 1200) + run(1200, 2400) { ($0 - 1200) * 1.3 })
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].end.timeIntervalSince(t0), 1280, accuracy: 20)   // 105 m at walking pace
    }

    func testBackWithinTwentyMinutesIsOneStay() {
        let out = run(1200, 1800) { _ in 400 }
        XCTAssertEqual(times(Stays.find(run(0, 1200) + out + run(1800, 3600))), [[0, 3590]])
    }

    func testOneWildFixChangesNothingAndLongSilenceSplits() {
        let wild = run(600, 610) { _ in 700 }
        XCTAssertEqual(times(Stays.find(run(0, 600) + wild + run(610, 3000))), [[0, 2990]])
        let day = 14 * 3600.0
        XCTAssertEqual(times(Stays.find(run(0, 1200) + run(day, day + 1200))), [[0, 1190], [day, day + 1190]])
    }
}
