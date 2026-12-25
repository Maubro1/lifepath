import XCTest
@testable import Core

final class DayStoryTests: XCTestCase {
    // 2027-01-15 00:00 UTC; the tests use UTC days.
    let day = Date(timeIntervalSince1970: 1_800_000_000 - 1_800_000_000.truncatingRemainder(dividingBy: 86_400))
    let h = 3600.0
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    func place(_ id: Int64, _ name: String?) -> Place {
        Place(id: id, name: name, cells: [PlaceGrid.cell(lat: 48.2, lon: 16.37): 3600], updatedAt: day, lastVisit: day,
              totalSeconds: 3600, visits: 1, isCandidate: false)
    }

    /// A trip drawn `metres` long; its stored distance is 0, as for a train ride with rough fixes only.
    func line(_ a: Double, _ b: Double, _ metres: Double) -> TripLine {
        let e = Geo.offset(lat: 48.2, lon: 16.37, north: metres, east: 0)
        return TripLine(start: day + a, end: day + b, minLat: 48.2, maxLat: e.lat, minLon: 16.37, maxLon: 16.37, distance: 0,
                        coords: [(48.2, 16.37, 1), (e.lat, e.lon, 1)])
    }

    /// A point every 10 min from `a` to `b` (hours).
    func points(_ a: Double, _ b: Double) -> [Date] { stride(from: a * h, through: b * h, by: 600).map { day + $0 } }

    func build(_ visits: [Visit], _ lines: [TripLine], _ recorded: [Date], now: Double = 48, street: String? = nil) -> [StoryItem] {
        let story = DayStory.build(day: day, now: day + now * h, calendar: cal, visits: visits, places: [place(1, "Home"), place(2, nil)],
                                   lines: lines, recorded: recorded, nearestStreet: { _, _ in street })
        return story.map { if case let .trip(a, b, t, d) = $0 { .trip(start: a, end: b, time: t, distance: d.rounded()) } else { $0 } }
    }

    func testStoryOrderAndNaming() {
        let story = build([Visit(start: day, end: day + 8 * h, placeId: 1), Visit(start: day + 9 * h, end: day + 24 * h, placeId: 2)],
                          [line(8 * h, 9 * h, 4000)], points(0, 24), street: "Leuvenlaan")
        XCTAssertEqual(story, [
            .stay(name: "Home", placeId: 1, start: day, end: day + 8 * h),
            .trip(start: day + 8 * h, end: day + 9 * h, time: h, distance: 4000),
            .stay(name: "near Leuvenlaan", placeId: 2, start: day + 9 * h, end: day + 24 * h),
        ])
    }

    /// A 5 min wait counts as travelling, a 20 min stop that is no place does not; a trip before the first and after the last place stays.
    func testTripsInARowAreOne() {
        let story = build([Visit(start: day + 2 * h, end: day + 3 * h, placeId: nil)],
                          [line(0, 600, 1000), line(900, 1500, 2000), line(2700, 3300, 500), line(3 * h, 3 * h + 600, 700)], points(0, 24))
        XCTAssertEqual(story, [.trip(start: day, end: day + 3300, time: 2100, distance: 3500),
                               .stay(name: "A place", placeId: nil, start: day + 2 * h, end: day + 3 * h),
                               .trip(start: day + 3 * h, end: day + 3 * h + 600, time: 600, distance: 700)])
    }

    /// Moving about at a place is no trip, and the stays around it are one; a gap keeps them apart.
    func testShufflesAndGaps() {
        let visits = [Visit(start: day, end: day + 2 * h, placeId: 1), Visit(start: day + 2.2 * h, end: day + 4 * h, placeId: 1),
                      Visit(start: day + 6 * h, end: day + 7 * h, placeId: 1)]
        let recorded = points(0, 4) + points(6, 7)
        let start: [StoryItem] = [.stay(name: "Home", placeId: 1, start: day, end: day + 4 * h), .gap(start: day + 4 * h, end: day + 6 * h),
                                  .stay(name: "Home", placeId: 1, start: day + 6 * h, end: day + 7 * h)]
        XCTAssertEqual(build(visits, [line(2 * h, 2.1 * h, 40)], recorded), start + [.gap(start: day + 7 * h, end: day + 24 * h)])
        XCTAssertEqual(build(visits, [], recorded, now: 9), start, "today is not over")
        XCTAssertEqual(build([], [], recorded), [])
    }

    func testClippedAtMidnight() {
        let story = build([Visit(start: day + h, end: day + 23 * h, placeId: 1)], [line(-h, h, 4000), line(23 * h, 25 * h, 6000)], points(0, 24))
        XCTAssertEqual(story, [.trip(start: day, end: day + h, time: h, distance: 2000),
                               .stay(name: "Home", placeId: 1, start: day + h, end: day + 23 * h),
                               .trip(start: day + 23 * h, end: day + 24 * h, time: h, distance: 3000)])
    }
}
