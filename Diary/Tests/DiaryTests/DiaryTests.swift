import XCTest
import GRDB
import Core
@testable import Diary

final class DiaryTests: XCTestCase {
    private func tempPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("diary-\(UUID().uuidString).sqlite").path
    }
    private func pt(_ t: Double, lat: Double = 1) -> FilteredPoint {
        FilteredPoint(t: Date(timeIntervalSince1970: t), lat: lat, lon: 2, rawLat: 3, rawLon: 4, hAcc: 5, speed: 6, kind: .still)
    }
    private func d(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }

    func testAppendAndReadBack() throws {
        let diary = try Diary(path: tempPath())
        let pts = [pt(100), pt(200), pt(300)]
        try diary.append(pts)
        XCTAssertEqual(try diary.points(from: d(100), to: d(250)), [pts[0], pts[1]])
        let e = LoggedEvent(t: d(150), kind: "state", detail: "moving")
        try diary.log([e])
        XCTAssertEqual(try diary.events(from: d(0), to: d(1000)), [e])
    }

    func testDuplicateTimestampIgnored() throws {
        let diary = try Diary(path: tempPath())
        try diary.append([pt(100, lat: 1)])
        try diary.append([pt(100, lat: 9)])
        let got = try diary.points(from: d(0), to: d(1000))
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got.first?.lat, 1)
    }

    func testLastPoint() throws {
        let diary = try Diary(path: tempPath())
        XCTAssertNil(try diary.lastPoint())
        try diary.append([pt(300), pt(100), pt(200)])
        XCTAssertEqual(try diary.lastPoint(), pt(300))
    }

    func testPruneEvents() throws {
        let diary = try Diary(path: tempPath())
        try diary.log([LoggedEvent(t: d(10), kind: "a", detail: ""), LoggedEvent(t: d(20), kind: "b", detail: "")])
        try diary.pruneEvents(olderThan: d(15))
        XCTAssertEqual(try diary.events(from: d(0), to: d(100)).map(\.kind), ["b"])
    }

    func testReopenKeepsData() throws {
        let path = tempPath()
        do {
            let diary = try Diary(path: path)
            try diary.append([pt(100)])
        }
        let reopened = try Diary(path: path)
        XCTAssertEqual(try reopened.lastPoint(), pt(100))
    }

    private func sum(_ day: String, _ dist: Double = 100) -> DaySummary {
        DaySummary(day: day, distance: dist, movingTime: 60, walked: dist / 2, points: 10)
    }

    func testSaveDaysReplacesFromDay() throws {
        let diary = try Diary(path: tempPath())
        try diary.saveDays([sum("2026-11-01"), sum("2026-11-02"), sum("2026-11-03")], from: "2026-11-01")
        try diary.saveDays([sum("2026-11-02", 999)], from: "2026-11-02")
        XCTAssertEqual(try diary.days().map(\.summary), [sum("2026-11-02", 999), sum("2026-11-01")])
    }

    func testDaysJoinSteps() throws {
        let diary = try Diary(path: tempPath())
        try diary.saveDays([sum("2026-11-01"), sum("2026-11-02")], from: "2026-11-01")
        try diary.saveSteps([DaySteps(day: "2026-11-02", steps: 777, distance: nil, floorsUp: nil)])
        let days = try diary.days()
        XCTAssertEqual(days.map(\.summary.day), ["2026-11-02", "2026-11-01"])
        XCTAssertEqual(days.map(\.steps), [777, nil])
    }

    func testStepsNeverLowered() throws {
        let path = tempPath()
        let diary = try Diary(path: path)
        func row() throws -> Row {
            try DatabaseQueue(path: path).read { try Row.fetchOne($0, sql: "SELECT * FROM daySteps")! }
        }
        try diary.saveSteps([DaySteps(day: "2026-11-01", steps: 5000, distance: 3000, floorsUp: 4)])
        try diary.saveSteps([DaySteps(day: "2026-11-01", steps: 4000, distance: nil, floorsUp: nil)])
        var r = try row()
        XCTAssertEqual(r["steps"] as Int, 5000)
        XCTAssertEqual(r["distance"] as Double?, 3000)
        XCTAssertEqual(r["floorsUp"] as Int?, 4)
        try diary.saveSteps([DaySteps(day: "2026-11-01", steps: 6000, distance: nil, floorsUp: nil)])
        r = try row()
        XCTAssertEqual(r["steps"] as Int, 6000)
    }

    func testLifeStats() throws {
        let diary = try Diary(path: tempPath())
        let empty = try diary.lifeStats()
        XCTAssertNil(empty.steps)
        XCTAssertEqual(empty.days, 0)
        try diary.saveDays([sum("2026-11-01", 100), sum("2026-11-02", 300)], from: "2026-11-01")
        try diary.saveSteps([DaySteps(day: "2026-11-02", steps: 10, distance: nil, floorsUp: 2),
                             DaySteps(day: "2026-11-01", steps: 20, distance: nil, floorsUp: nil)])
        XCTAssertEqual(try diary.lifeStats(),
                       LifeStats(distance: 400, walked: 200, days: 2, points: 20, steps: 30, floorsUp: 2, stepsSince: "2026-11-01"))
    }

    func testTripLinesByDay() throws {
        let diary = try Diary(path: tempPath())
        let day = 10.0 * 86400
        let a = line(day - 3 * 86400 + 100, day - 3 * 86400 + 200)
        let b = line(day - 600, day + 600)
        let c = line(day + 43200, day + 43300)
        try diary.saveTripLines([a, b, c], replacingFrom: d(0))
        XCTAssertEqual(try diary.tripLines(from: d(day), to: d(day + 86400)), [b, c])
    }

    func testV8DiaryMigrates() throws {
        let path = tempPath()
        do { let diary = try Diary(path: path); try diary.append([pt(100)]) }
        let reopened = try Diary(path: path)
        XCTAssertEqual(try reopened.points(from: d(0), to: d(1000)), [pt(100)])
        XCTAssertEqual(try reopened.days().count, 0)
    }

    func testCourseRoundTrip() throws {
        let diary = try Diary(path: tempPath())
        var a = pt(100); a.course = 123.5
        let b = pt(200)   // default course -1
        try diary.append([a, b])
        XCTAssertEqual(try diary.points(from: d(0), to: d(1000)), [a, b])
    }

    func testOldRowsReadCourseAsInvalid() throws {
        let path = tempPath()
        do {   // a v1 database exactly as v1 created it
            let q = try DatabaseQueue(path: path)
            try q.write { db in
                try db.execute(sql: """
                    CREATE TABLE point(
                        t REAL PRIMARY KEY, lat REAL, lon REAL, rawLat REAL, rawLon REAL,
                        hAcc REAL, speed REAL, kind TEXT);
                    CREATE TABLE event(
                        id INTEGER PRIMARY KEY AUTOINCREMENT, t REAL, kind TEXT, detail TEXT);
                    CREATE INDEX event_t ON event(t);
                    CREATE TABLE grdb_migrations(identifier TEXT NOT NULL PRIMARY KEY);
                    INSERT INTO grdb_migrations VALUES ('v1');
                    INSERT INTO point VALUES (100, 1, 2, 3, 4, 5, 6, 'still');
                    """)
            }
        }
        let diary = try Diary(path: path)
        XCTAssertEqual(try diary.points(from: d(0), to: d(1000)), [pt(100)])
        XCTAssertEqual(try diary.lastPoint()?.course, -1)
    }

    func testPointsInBox() throws {
        let diary = try Diary(path: tempPath())
        func at(_ t: Double, _ lat: Double, _ lon: Double) -> FilteredPoint {
            FilteredPoint(t: d(t), lat: lat, lon: lon, rawLat: lat, rawLon: lon, hAcc: 5, speed: 0, kind: .moving)
        }
        let inside = at(100, 52.0, 4.0), late = at(500, 52.0, 4.0)
        try diary.append([inside, at(200, 53.0, 4.0), at(300, 52.0, 5.0), late])
        XCTAssertEqual(try diary.points(minLat: 51.5, maxLat: 52.5, minLon: 3.5, maxLon: 4.5, after: d(0), to: d(400), limit: 10), [inside])
    }

    func testPointsInBoxChunksByCursor() throws {
        let diary = try Diary(path: tempPath())
        let pts = (1...5).map { FilteredPoint(t: d(Double($0) * 100), lat: 52.0, lon: 4.0, rawLat: 52.0, rawLon: 4.0, hAcc: 5, speed: 0, kind: .moving) }
        try diary.append(pts + [FilteredPoint(t: d(250), lat: 53.0, lon: 4.0, rawLat: 53.0, rawLon: 4.0, hAcc: 5, speed: 0, kind: .moving)])
        func chunk(_ after: Double) throws -> [FilteredPoint] {
            try diary.points(minLat: 51.5, maxLat: 52.5, minLon: 3.5, maxLon: 4.5, after: d(after), to: d(1000), limit: 2)
        }
        XCTAssertEqual(try chunk(0), Array(pts[0..<2]))     // oldest first; the out-of-box point never counts
        XCTAssertEqual(try chunk(200), Array(pts[2..<4]))   // cursor is exclusive
        XCTAssertEqual(try chunk(400), [pts[4]])
    }

    func testSmoothedReplace() throws {
        let diary = try Diary(path: tempPath())
        try diary.saveSmoothed([(d(100), 1, 2), (d(200), 3, 4)])
        try diary.saveSmoothed([(d(200), 5, 6)])   // replaces t=200
        let got = try diary.smoothed(from: d(0), to: d(1000))
        XCTAssertEqual(got.map(\.t), [d(100), d(200)])
        XCTAssertEqual(got.map(\.lat), [1, 5])
        XCTAssertEqual(try diary.smoothed(from: d(150), to: d(1000)).count, 1)
    }

    private func line(_ start: Double, _ end: Double, lat: ClosedRange<Double> = 52...53, lon: ClosedRange<Double> = 4...5) -> TripLine {
        TripLine(start: d(start), end: d(end), minLat: lat.lowerBound, maxLat: lat.upperBound,
                 minLon: lon.lowerBound, maxLon: lon.upperBound, distance: 1234.5,
                 coords: [(lat.lowerBound, lon.lowerBound, 1.5), (lat.upperBound, lon.upperBound, -1)])
    }

    func testTripLineRoundTrip() throws {
        let diary = try Diary(path: tempPath())
        XCTAssertNil(try diary.tripLinesUntil())
        var a = line(100, 200); let b = line(300, 400)
        a.topSpeed = 12.5   // b keeps -1 (unknown)
        try diary.saveTripLines([b, a], replacingFrom: d(0))
        XCTAssertEqual(try diary.tripLines(minLat: 0, maxLat: 90, minLon: 0, maxLon: 90, from: d(0), to: d(1000)), [a, b])
        XCTAssertEqual(try diary.tripLinesUntil(), d(400))
        XCTAssertEqual(try diary.tripLinesSince(), d(100))
        XCTAssertEqual(try diary.tripLinesSpan(from: .distantPast, to: .distantFuture)?.lowerBound, d(100))
        XCTAssertNil(try diary.tripLinesSpan(from: .distantPast, to: d(1)))
    }

    /// Train, 2 min at a stop, last hop at 27 km/h, a fast bike ride home, and a drive an hour later: only the hop counts as the train, wherever you look.
    func testLastHopCountsWithItsRide() throws {
        let diary = try Diary(path: tempPath())
        var lines = [line(100, 1000), line(1120, 1300, lat: 60...61), line(1300, 1500), line(5000, 5100)]
        for (i, v) in [20, 7.5, 7.2, 8].enumerated() { lines[i].topSpeed = v }
        try diary.saveTripLines(lines, replacingFrom: d(0))
        for (l, m) in zip(lines, [TravelMode.train, .train, .bike, .car]) {
            try diary.saveMatches(tripStart: l.start, [], modes: [ModeStretch(seq: 0, mode: m, confidence: 1, start: l.start, end: l.end)])
        }
        XCTAssertEqual(try diary.tripLines(minLat: 0, maxLat: 90, minLon: 0, maxLon: 90, from: d(0), to: d(9000)).map(\.topSpeed), [20, 20, 7.2, 8])
        XCTAssertEqual(try diary.tripLines(minLat: 60, maxLat: 61, minLon: 0, maxLon: 90, from: d(0), to: d(9000)).map(\.topSpeed), [20])
    }

    func testTripLineOverlapQueries() throws {
        let diary = try Diary(path: tempPath())
        try diary.saveTripLines([line(100, 200)], replacingFrom: d(0))
        func q(_ minLat: Double, _ maxLat: Double, _ minLon: Double, _ maxLon: Double, _ from: Double, _ to: Double) throws -> Int {
            try diary.tripLines(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon, from: d(from), to: d(to)).count
        }
        XCTAssertEqual(try q(53, 54, 4, 5, 0, 1000), 1)      // touches at max lat
        XCTAssertEqual(try q(51, 52, 4, 5, 0, 1000), 1)      // touches at min lat
        XCTAssertEqual(try q(52, 53, 5, 6, 0, 1000), 1)      // touches at max lon
        XCTAssertEqual(try q(52, 53, 3, 4, 0, 1000), 1)      // touches at min lon
        XCTAssertEqual(try q(53.1, 54, 4, 5, 0, 1000), 0)
        XCTAssertEqual(try q(50, 51.9, 4, 5, 0, 1000), 0)
        XCTAssertEqual(try q(52, 53, 5.1, 6, 0, 1000), 0)
        XCTAssertEqual(try q(52, 53, 3, 3.9, 0, 1000), 0)
        XCTAssertEqual(try q(52, 53, 4, 5, 200, 300), 1)     // touches at end
        XCTAssertEqual(try q(52, 53, 4, 5, 0, 100), 1)       // touches at start
        XCTAssertEqual(try q(52, 53, 4, 5, 201, 300), 0)
        XCTAssertEqual(try q(52, 53, 4, 5, 0, 99), 0)
    }

    func testReplacingTripLinesLeavesNoDuplicates() throws {
        let diary = try Diary(path: tempPath())
        try diary.saveTripLines([line(100, 200), line(300, 400)], replacingFrom: d(0))
        let newer = line(300, 450)
        try diary.saveTripLines([newer, line(500, 600)], replacingFrom: d(250))
        let got = try diary.tripLines(minLat: 0, maxLat: 90, minLon: 0, maxLon: 90, from: d(0), to: d(1000))
        XCTAssertEqual(got.map(\.start), [d(100), d(300), d(500)])
        XCTAssertEqual(got[1], newer)
        try diary.saveTripLines([newer], replacingFrom: d(300))   // same start again: still one row
        XCTAssertEqual(try diary.tripLines(minLat: 0, maxLat: 90, minLon: 0, maxLon: 90, from: d(0), to: d(1000)).count, 2)
    }

    func testV2UpgradeKeepsPointsAndSmoothed() throws {
        let path = tempPath()
        do {   // a v2 database exactly as v2 left it
            let q = try DatabaseQueue(path: path)
            try q.write { db in
                try db.execute(sql: """
                    CREATE TABLE point(
                        t REAL PRIMARY KEY, lat REAL, lon REAL, rawLat REAL, rawLon REAL,
                        hAcc REAL, speed REAL, kind TEXT, course REAL);
                    CREATE TABLE event(
                        id INTEGER PRIMARY KEY AUTOINCREMENT, t REAL, kind TEXT, detail TEXT);
                    CREATE INDEX event_t ON event(t);
                    CREATE TABLE smoothedPoint(t REAL PRIMARY KEY, lat REAL, lon REAL);
                    CREATE TABLE grdb_migrations(identifier TEXT NOT NULL PRIMARY KEY);
                    INSERT INTO grdb_migrations VALUES ('v1');
                    INSERT INTO grdb_migrations VALUES ('v2');
                    INSERT INTO point VALUES (100, 1, 2, 3, 4, 5, 6, 'still', -1);
                    INSERT INTO smoothedPoint VALUES (100, 7, 8);
                    """)
            }
        }
        let diary = try Diary(path: path)
        XCTAssertEqual(try diary.points(from: d(0), to: d(1000)), [pt(100)])
        XCTAssertEqual(try diary.smoothed(from: d(0), to: d(1000)).map(\.lat), [7])
        XCTAssertNil(try diary.tripLinesUntil())
        try diary.saveTripLines([line(1, 2)], replacingFrom: d(0))
        XCTAssertEqual(try diary.tripLinesUntil(), d(2))
    }

    private func place(_ id: Int64, name: String? = nil, cells: [PlaceCell: Double]) -> Place {
        var p = Place(id: id, name: name, cells: cells, recent: [PlaceCell(x: 1, y: 1): 0.5], visitDays: [20_000, 20_003],
                      updatedAt: d(500), lastVisit: d(400), totalSeconds: 900, visits: 3, isCandidate: false, realDays: [20_000, 20_003])
        p.recentDurations = [18_000.5, 0.1 + 0.2, 21_600]   // awkward doubles must survive the text column exactly
        return p
    }

    func testRewindMetaOnlyMovesBackAndBackupReopens() throws {
        let diary = try Diary(path: tempPath())
        try diary.setMeta("cursor", "1000.0")
        try diary.rewindMeta("cursor", to: d(2000))
        XCTAssertEqual(try diary.meta("cursor"), "1000.0")
        try diary.rewindMeta("cursor", to: Date(timeIntervalSince1970: 400))
        XCTAssertEqual(try diary.meta("cursor"), "400.0")
        try diary.rewindMeta("missing", to: d(0))
        XCTAssertNil(try diary.meta("missing"))

        let a = place(1, cells: [PlaceCell(x: 1, y: 1): 2])
        try diary.savePlaces([a], removing: [])
        let copy = URL(fileURLWithPath: tempPath())
        try diary.backup(to: copy)
        XCTAssertEqual(try Diary(path: copy.path).places(), [a])
    }

    func testPlacesRoundTripMergeRenameVisitsMeta() throws {
        let diary = try Diary(path: tempPath())
        let a = place(1, name: "Home", cells: [PlaceCell(x: 1, y: 1): 2, PlaceCell(x: 2, y: 1): 1])
        let b = place(2, cells: [PlaceCell(x: 9, y: 9): 4])
        try diary.savePlaces([a, b], removing: [])
        XCTAssertEqual(try diary.places(), [a, b])

        var merged = a
        merged.cells[PlaceCell(x: 9, y: 9)] = 4
        try diary.savePlaces([merged], removing: [2])   // survivor keeps all cells, loser gone
        XCTAssertEqual(try diary.places(), [merged])

        try diary.renamePlace(1, to: "Flat")
        XCTAssertEqual(try diary.places().first?.name, "Flat")
        try diary.savePlaces([merged], removing: [])   // a learning run with the copy from before the rename
        XCTAssertEqual(try diary.places().first?.name, "Flat")
        try diary.renamePlace(1, to: nil)
        XCTAssertNil(try diary.places().first?.name)

        try diary.saveVisits([Visit(start: d(10), end: d(20), placeId: 1), Visit(start: d(100), end: d(200), placeId: nil)])
        try diary.saveVisits([Visit(start: d(10), end: d(30), placeId: 1)])
        XCTAssertEqual(try diary.visits(from: d(0), to: d(50)), [Visit(start: d(10), end: d(30), placeId: 1)])
        XCTAssertEqual(try diary.visits(from: d(0), to: d(1000)).count, 2)

        XCTAssertNil(try diary.meta("k"))
        try diary.setMeta("k", "1"); try diary.setMeta("k", "2")
        XCTAssertEqual(try diary.meta("k"), "2")
    }

    func testSaveLearnedWritesPlacesVisitsAndCursorTogether() throws {
        let diary = try Diary(path: tempPath())
        let a = place(1, cells: [PlaceCell(x: 1, y: 1): 2]), b = place(2, cells: [PlaceCell(x: 9, y: 9): 4])
        try diary.savePlaces([a, b], removing: [])
        try diary.saveLearned(places: [a], removing: [2], visits: [Visit(start: d(10), end: d(20), placeId: 1)], meta: "placesProcessedUntil", "20")
        XCTAssertEqual(try diary.places(), [a])
        XCTAssertEqual(try diary.visits(from: d(0), to: d(50)), [Visit(start: d(10), end: d(20), placeId: 1)])
        XCTAssertEqual(try diary.meta("placesProcessedUntil"), "20")
    }

    func testV3UpgradeKeepsPointsSmoothedAndTripLines() throws {
        let path = tempPath()
        do {
            let q = try DatabaseQueue(path: path)
            try q.write { db in
                try db.execute(sql: """
                    CREATE TABLE point(
                        t REAL PRIMARY KEY, lat REAL, lon REAL, rawLat REAL, rawLon REAL,
                        hAcc REAL, speed REAL, kind TEXT, course REAL);
                    CREATE TABLE event(
                        id INTEGER PRIMARY KEY AUTOINCREMENT, t REAL, kind TEXT, detail TEXT);
                    CREATE INDEX event_t ON event(t);
                    CREATE TABLE smoothedPoint(t REAL PRIMARY KEY, lat REAL, lon REAL);
                    CREATE TABLE tripLine(
                        start REAL PRIMARY KEY, end REAL, minLat REAL, maxLat REAL, minLon REAL, maxLon REAL,
                        distance REAL, coords BLOB);
                    CREATE INDEX tripLine_end ON tripLine(end);
                    CREATE TABLE grdb_migrations(identifier TEXT NOT NULL PRIMARY KEY);
                    INSERT INTO grdb_migrations VALUES ('v1');
                    INSERT INTO grdb_migrations VALUES ('v2');
                    INSERT INTO grdb_migrations VALUES ('v3');
                    INSERT INTO point VALUES (100, 1, 2, 3, 4, 5, 6, 'still', -1);
                    INSERT INTO smoothedPoint VALUES (100, 7, 8);
                    INSERT INTO tripLine VALUES (1, 2, 0, 1, 0, 1, 5, x'');
                    """)
            }
        }
        let diary = try Diary(path: path)
        XCTAssertEqual(try diary.points(from: d(0), to: d(1000)), [pt(100)])
        XCTAssertEqual(try diary.smoothed(from: d(0), to: d(1000)).map(\.lat), [7])
        XCTAssertEqual(try diary.tripLinesUntil(), d(2))
        XCTAssertEqual(try diary.places(), [])
    }

    private func way(_ id: Int64, lat: Double = 50) -> Way {
        Way(id: id, kind: .foot, name: id == 1 ? "Lane" : nil, oneway: id == 2, nodes: [id * 10, id * 10 + 1],
            coords: [(lat, 4.1234567890123), (lat + 0.001, 4.2)])
    }

    func testTileSavedAtomicallyWithWays() throws {
        let diary = try Diary(path: tempPath())
        let tile = Tile(x: 1, y: 2)
        XCTAssertFalse(try diary.hasTile(tile, version: 1))
        try diary.saveTile(tile, ways: [way(1), way(2)], stops: [], version: 1)
        XCTAssertTrue(try diary.hasTile(tile, version: 1))
        XCTAssertFalse(try diary.hasTile(Tile(x: 1, y: 3), version: 1))
        try diary.saveTile(Tile(x: 2, y: 2), ways: [way(1)], stops: [], version: 1)   // a way shared by two tiles is stored once
        XCTAssertEqual(try diary.ways(minLat: 0, maxLat: 90, minLon: 0, maxLon: 90).count, 2)
    }

    func testWaysInBox() throws {
        let diary = try Diary(path: tempPath())
        try diary.saveTile(Tile(x: 0, y: 0), ways: [way(1, lat: 50), way(2, lat: 51)], stops: [], version: 1)
        let got = try diary.ways(minLat: 49.9, maxLat: 50.5, minLon: 4, maxLon: 5)
        XCTAssertEqual(got, [way(1, lat: 50)])
        XCTAssertEqual(got.first?.coords.first?.lon, 4.1234567890123)
        XCTAssertTrue(try diary.ways(minLat: 52, maxLat: 53, minLon: 4, maxLon: 5).isEmpty)
        XCTAssertEqual(try diary.streetCount(minLat: 49.999, maxLat: 50.001, minLon: 4, maxLon: 5), 1)
        XCTAssertEqual(try diary.streetCount(minLat: 52, maxLat: 53, minLon: 4, maxLon: 5), 0)
    }

    func testWaysByIdInChunks() throws {
        let diary = try Diary(path: tempPath())
        let ids: [Int64] = Array(1...600)
        try diary.saveTile(Tile(x: 0, y: 0), ways: ids.map { (id: Int64) -> Way in way(id) }, stops: [], version: 1)
        XCTAssertEqual(try diary.ways(ids: [3, 1, 999]).map { (w: Way) -> Int64 in w.id }, [1, 3])
        XCTAssertEqual(try diary.ways(ids: Array(ids.reversed())).count, 600)   // past one 500-id chunk
        XCTAssertTrue(try diary.ways(ids: []).isEmpty)
    }

    func testMatchesReplacePerTrip() throws {
        let diary = try Diary(path: tempPath())
        func s(_ seq: Int, _ way: Int64) -> MatchedStretch {
            MatchedStretch(seq: seq, wayId: way, fromM: 1.5, toM: 20, confidence: 0.9, start: d(Double(seq * 3)), end: d(Double(seq * 3 + 2)))
        }
        try diary.saveMatches(tripStart: d(100), [s(0, 7), s(1, 8)], modes: [])
        try diary.saveMatches(tripStart: d(200), [s(0, 9)], modes: [])
        try diary.saveMatches(tripStart: d(100), [s(0, 5)], modes: [])
        XCTAssertEqual(try diary.matches(tripStart: d(100)), [s(0, 5)])
        XCTAssertEqual(try diary.matches(tripStart: d(200)), [s(0, 9)])
    }

    func testCountableStored() throws {
        let diary = try Diary(path: tempPath())
        var w2 = way(2); w2.countable = false
        try diary.saveTile(Tile(x: 0, y: 0), ways: [way(1), w2], stops: [], version: 1)
        var got: [Int64] = []
        try diary.countableWays { got += $0.map(\.id) }
        XCTAssertEqual(got, [1])
    }

    func testHitsReplacedWithMatches() throws {
        let diary = try Diary(path: tempPath())
        let hits = Set((0..<3).map { SegmentHit(wayId: 1, seg: $0, bike: false) })
        try diary.saveMatches(tripStart: d(100), [], modes: [], hits: hits)
        XCTAssertEqual(try diary.segmentHitsDated().count, 3)
        try diary.saveMatches(tripStart: d(100), [], modes: [], hits: [SegmentHit(wayId: 1, seg: 0, bike: false)])
        XCTAssertEqual(try diary.segmentHitsDated().count, 1)
    }

    func testAroundKnowsWhereYouWalked() throws {
        let diary = try Diary(path: tempPath())
        XCTAssertNil(try diary.around(lat: 52, lon: 5, radius: 500))   // no street map there
        // Two crossing streets of 400 m; half of the first one walked.
        func street(_ id: Int64, _ coords: [(lat: Double, lon: Double)], _ nodes: [Int64]) -> Way {
            Way(id: id, kind: .road, name: "Street \(id)", oneway: false, nodes: nodes, coords: coords)
        }
        let a = [-200.0, 0, 200].map { Geo.offset(lat: 52, lon: 5, north: 0, east: $0) }, b = [-200.0, 0, 200].map { Geo.offset(lat: 52, lon: 5, north: $0, east: 0) }
        try diary.saveTile(Tile(lat: 52, lon: 5), ways: [street(1, a, [1, 2, 3]), street(2, b, [4, 2, 5])], stops: [], version: 1)
        try diary.saveMatches(tripStart: d(100), [], modes: [], hits: Set((0..<10).map { SegmentHit(wayId: 1, seg: $0, bike: false) }))
        let around = try XCTUnwrap(diary.around(lat: 52, lon: 5, radius: 500))
        let been = around.blocks.filter(\.been).reduce(0) { $0 + $1.length }
        XCTAssertEqual(been, 200, accuracy: 25)
        XCTAssertEqual(around.blocks.reduce(0) { $0 + $1.length }, 800, accuracy: 10)
        // The same streets as a town: half of one walked, the other crosses it there.
        let ring = [(-900.0, -900.0), (-900, 900), (900, 900), (900, -900), (-900, -900)].map { Geo.offset(lat: 52, lon: 5, north: $0.0, east: $0.1) }
        let town = Area(id: 10, level: 8, name: "Town", rings: [ring], holes: [])
        try diary.saveAreas([town])
        XCTAssertEqual(try diary.town(town, bike: false).streets.map(\.kind), [.corner, .corner])
    }

    func testStreetsWalkedRespectBike() throws {
        let diary = try Diary(path: tempPath())
        XCTAssertNil(try diary.streetsWalked(bike: false))
        try diary.saveCoverage(CoverageResult(onFoot: 1, withBike: 2, total: 5))
        XCTAssertEqual(try diary.streetsWalked(bike: false)?.covered, 1)
        XCTAssertEqual(try diary.streetsWalked(bike: true)?.covered, 2)
        XCTAssertEqual(try diary.streetsWalked(bike: true)?.total, 5)
    }

    func testStaleTileIsNotFresh() throws {
        let diary = try Diary(path: tempPath())
        try diary.saveTile(Tile(x: 1, y: 1), ways: [], stops: [], version: 1)
        XCTAssertFalse(try diary.hasTile(Tile(x: 1, y: 1), version: 2))
        try diary.saveTile(Tile(x: 1, y: 1), ways: [], stops: [], version: 2)
        XCTAssertTrue(try diary.hasTile(Tile(x: 1, y: 1), version: 2))
    }

    func testStopsInBox() throws {
        let diary = try Diary(path: tempPath())
        let stops = [Stop(id: 1, kind: .bus, lat: 50.1, lon: 4.1), Stop(id: 2, kind: .rail, lat: 50.2, lon: 4.2), Stop(id: 3, kind: .ferry, lat: 51, lon: 4.1)]
        try diary.saveTile(Tile(x: 0, y: 0), ways: [], stops: stops, version: 2)
        XCTAssertEqual(try diary.stops(minLat: 50, maxLat: 50.5, minLon: 4, maxLon: 5), Array(stops[0...1]))
    }

    func testActivitiesIncludeStateBeforeRange() throws {
        let diary = try Diary(path: tempPath())
        try diary.saveActivities([(d(10), .walking), (d(50), .automotive), (d(90), .stationary), (d(150), .cycling)])
        let got = try diary.activities(from: d(60), to: d(100))
        XCTAssertEqual(got.map(\.t), [d(50), d(90)])
        XCTAssertEqual(got.map(\.activity), [.automotive, .stationary])
    }

    func testModesSavedWithMatches() throws {
        let diary = try Diary(path: tempPath())
        func m(_ seq: Int, _ mode: TravelMode) -> ModeStretch { ModeStretch(seq: seq, mode: mode, confidence: 0.8, start: d(Double(seq * 5)), end: d(Double(seq * 5 + 4))) }
        try diary.saveMatches(tripStart: d(100), [], modes: [m(0, .walk), m(1, .bus)])
        try diary.saveMatches(tripStart: d(200), [], modes: [m(0, .car)])
        XCTAssertEqual(try diary.modes(tripStart: d(100)), [m(0, .walk), m(1, .bus)])
        try diary.saveMatches(tripStart: d(100), [], modes: [m(0, .train)])
        XCTAssertEqual(try diary.modes(tripStart: d(100)), [m(0, .train)])
        XCTAssertEqual(try diary.modes(tripStart: d(200)), [m(0, .car)])
    }

    func testV6DiaryMigrates() throws {
        let path = tempPath()
        do { let diary = try Diary(path: path); try diary.append([pt(100)]) }
        let diary = try Diary(path: path)
        XCTAssertEqual(try diary.points(from: d(0), to: d(1000)), [pt(100)])
    }

    func testV7DiaryMigrates() throws {
        let path = tempPath()
        let m = MatchedStretch(seq: 0, wayId: 7, fromM: 1, toM: 2, confidence: 0.9, start: d(1), end: d(2))
        do { let diary = try Diary(path: path); try diary.append([pt(100)]); try diary.saveMatches(tripStart: d(100), [m], modes: []) }
        let diary = try Diary(path: path)
        XCTAssertEqual(try diary.points(from: d(0), to: d(1000)), [pt(100)])
        XCTAssertEqual(try diary.matches(tripStart: d(100)), [m])
    }

    // MARK: Backup and merge

    /// A closed diary file at a new path, filled by `fill`.
    private func backupFile(_ fill: (Diary) throws -> Void) throws -> String {
        let path = tempPath()
        do { try fill(try Diary(path: path)) }
        return path
    }

    private var home: Place { place(1, name: "Home", cells: [PlaceCell(x: 1, y: 1): 2]) }

    private func fillRich(_ b: Diary) throws {
        try b.append([pt(100), pt(200), pt(300)])
        try b.saveSmoothed([(d(100), 7, 8)])
        try b.saveTripLines([line(100, 300)], replacingFrom: d(0))
        try b.saveLearned(places: [home], removing: [], visits: [Visit(start: d(100), end: d(300), placeId: 1)], meta: "placesProcessedUntil", "300.0")
        try b.saveSteps([DaySteps(day: "1970-01-01", steps: 4000, distance: nil, floorsUp: nil)])
        try b.saveActivities([(d(100), .walking)])
        try b.setMeta("smoothingVersion", "3")
        try b.log([LoggedEvent(t: d(100), kind: "a", detail: "")])
    }

    private func count(_ path: String, _ table: String) throws -> Int {
        try DatabaseQueue(path: path).read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \"\(table)\"")! }
    }

    func testSummary() throws {
        let path = try backupFile { try $0.append([pt(300), pt(100), pt(200)]) }
        XCTAssertEqual(try Diary.backupSummary(at: path), BackupSummary(points: 3, first: d(100), last: d(300)))
        XCTAssertEqual(try Diary.backupSummary(at: try backupFile { _ in }), BackupSummary(points: 0, first: nil, last: nil))
    }

    func testNotADatabaseThrows() throws {
        let path = tempPath()
        try Data((0..<1024).map { _ in UInt8.random(in: 0...255) }).write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try Diary.backupSummary(at: path))
    }

    func testNewerBackupRefused() throws {
        let path = try backupFile { try $0.append([pt(100)]) }
        try DatabaseQueue(path: path).write { try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('v99')") }
        XCTAssertThrowsError(try Diary.backupSummary(at: path)) { XCTAssertEqual($0 as? DiaryError, .newerBackup) }
    }

    func testMergeRefusesNewerBackup() throws {
        let diary = try Diary(path: tempPath())
        try diary.append([pt(1)])
        let path = try backupFile { try $0.append([pt(100)]) }
        try DatabaseQueue(path: path).write { try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('v99')") }
        XCTAssertThrowsError(try diary.merge(backupAt: path)) { XCTAssertEqual($0 as? DiaryError, .newerBackup) }
        XCTAssertEqual(try diary.points(from: d(0), to: d(1000)), [pt(1)])
    }

    func testMergeIntoEmptyCopiesEverything() throws {
        let path = try backupFile(fillRich)
        let diary = try Diary(path: tempPath())
        XCTAssertEqual(try diary.merge(backupAt: path), MergeResult(addedPoints: 3, fresh: true))
        XCTAssertEqual(try diary.points(from: d(0), to: d(1000)), [pt(100), pt(200), pt(300)])
        XCTAssertEqual(try diary.smoothed(from: d(0), to: d(1000)).map(\.lat), [7])
        XCTAssertEqual(try diary.tripLines(minLat: 0, maxLat: 90, minLon: 0, maxLon: 90, from: d(0), to: d(1000)), [line(100, 300)])
        XCTAssertEqual(try diary.places(), [home])
        XCTAssertEqual(try diary.visits(from: d(0), to: d(1000)), [Visit(start: d(100), end: d(300), placeId: 1)])
        XCTAssertEqual(try diary.lifeStats().steps, 4000)
        XCTAssertEqual(try diary.activities(from: d(0), to: d(1000)).map(\.activity), [.walking])
        XCTAssertEqual(try diary.meta("smoothingVersion"), "3")
        XCTAssertEqual(try diary.meta("placesProcessedUntil"), "300.0")
        XCTAssertEqual(try diary.events(from: d(0), to: d(1000)), [])
    }

    func testPackedBackupRestoresEverything() throws {
        let diary = try Diary(path: tempPath())
        try fillRich(diary)
        try diary.append((1000..<21_000).map { pt(Double($0)) })   // more than one block of the stream
        try diary.saveAreas([Area(id: 10, level: 8, name: "Utrecht", rings: [[(52, 5), (52, 5.1), (52.1, 5.1), (52, 5)]], holes: [])])
        try diary.setMeta("districtsAsked", "10,")
        let plain = tempPath(), packed = tempPath(), cut = tempPath()
        try diary.backup(to: URL(fileURLWithPath: plain))
        try diary.packedBackup(to: URL(fileURLWithPath: packed))
        let small = try Data(contentsOf: URL(fileURLWithPath: packed)), whole = try Data(contentsOf: URL(fileURLWithPath: plain))
        XCTAssertLessThan(small.count, whole.count * 2 / 3)
        XCTAssertEqual(try count(plain, "area"), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: packed + ".plain"))
        XCTAssertEqual(try Diary.backupSummary(at: packed), BackupSummary(points: 20_003, first: d(100), last: d(20_999)))
        let new = try Diary(path: tempPath())
        XCTAssertEqual(try new.merge(backupAt: packed), MergeResult(addedPoints: 20_003, fresh: true))
        XCTAssertEqual(try new.points(from: d(0), to: d(30_000)), try diary.points(from: d(0), to: d(30_000)))
        XCTAssertEqual(try new.places(), [home])
        XCTAssertNil(try new.meta("districtsAsked"))   // the districts themselves don't travel along
        XCTAssertEqual(try new.meta("coverageDirty"), "1")
        try small.prefix(small.count / 2).write(to: URL(fileURLWithPath: cut))
        XCTAssertThrowsError(try Diary.backupSummary(at: cut))   // a download that stopped halfway
    }

    /// Every table of a restored small backup against the diary it was made of.
    func testSmallBackupKeepsEverythingButTheStreetMap() throws {
        let from = tempPath(), diary = try Diary(path: from)
        try fillRich(diary)
        try diary.append((1000..<71_000).map { pt(Double($0) + 0.123456, lat: 52 + Double($0 % 977) / 9_999_991) })   // two parts of the packed table
        let road = { (id: Int64) in Way(id: id, kind: .road, name: "R\(id)", oneway: false, nodes: [id, id + 1], coords: [(52, 5), (52.001, 5.001)]) }
        try diary.saveTile(Tile(lat: 52, lon: 5), ways: [road(10), road(20)], stops: [Stop(id: 1, kind: .rail, lat: 52, lon: 5)], version: 1)
        try diary.saveMatches(tripStart: d(100), [MatchedStretch(seq: 0, wayId: 10, fromM: 0, toM: 90, confidence: 1, start: d(100), end: d(300))],
                              modes: [ModeStretch(seq: 0, mode: .walk, confidence: 1, start: d(100), end: d(300))])
        try diary.setMatched(tripStart: d(100), version: "v", complete: true)
        try diary.setMeta("mapFiles", "nl 2026-12-25")
        try DatabaseQueue(path: from).write { db in
            try db.execute(sql: "INSERT INTO smoothedPoint(t, lat, lon) VALUES (55.5, 1, 2)")   // its point is gone
            try db.execute(sql: "UPDATE point SET course = NULL, hAcc = 12.3456, speed = 1.239 WHERE t = 200")
            try db.execute(sql: "UPDATE placeCell SET recent = NULL")
        }
        func restore(_ file: String) throws -> (path: String, diary: Diary) {
            XCTAssertNoThrow(try Diary.backupSummary(at: file))
            let path = tempPath(), new = try Diary(path: path)
            XCTAssertTrue(try new.merge(backupAt: file).fresh)
            return (path, new)
        }
        func rows(_ path: String, _ table: String) throws -> [Row] {
            try DatabaseQueue(path: path).read { try Row.fetchAll($0, sql: "SELECT * FROM \"\(table)\" ORDER BY 1, 2") }
        }
        let first = tempPath(), second = tempPath()
        try diary.packedBackup(to: URL(fileURLWithPath: first))
        for end in [".plain", ".check", ".check-wal", ".check-shm"] { XCTAssertFalse(FileManager.default.fileExists(atPath: first + end), end) }
        let new = try restore(first)
        for table in ["point", "smoothedPoint", "activity", "placeCell", "place", "visit", "matchedStretch", "modeStretch", "segmentHit", "daySteps", "day"] {
            let a = try rows(from, table), b = try rows(new.path, table)
            XCTAssertEqual(a.count, b.count, table)
            for (x, y) in zip(a, b) {
                for (column, value) in x {
                    let other: DatabaseValue = y[column]
                    if let p = Double.fromDatabaseValue(value), let q = Double.fromDatabaseValue(other), column != "t" {
                        XCTAssertEqual(p, q, accuracy: ["hAcc", "speed"].contains(column) ? 0.00501 : column == "course" ? 0.0501 : 6e-7, "\(table).\(column)")
                    } else { XCTAssertEqual(value, other, "\(table).\(column)") }
                }
            }
        }
        XCTAssertEqual(try new.diary.ways(ids: [10, 20]).map(\.id), [10])   // the street under a trip, not the other
        XCTAssertFalse(try new.diary.hasTile(Tile(lat: 52, lon: 5), version: 1))
        XCTAssertNil(try new.diary.meta("mapFiles"))
        // Keeps its line, asks for its streets again, and only those; a newer matcher waits for them too.
        for d in [new.diary, try restore(first).diary] {
            XCTAssertEqual(try d.unmatched(version: "v").map { [$0.fresh, $0.restored, $0.done] }, [[false, true, true]])
            XCTAssertEqual(try d.unmatched(version: "w").map { [$0.fresh, $0.restored, $0.done] }, [[false, true, false]])
        }
        // A backup of the restored diary holds exactly the same: nothing wears off.
        try new.diary.packedBackup(to: URL(fileURLWithPath: second))
        let third = try restore(second)
        for table in ["point", "smoothedPoint", "activity", "placeCell", "tripLine"] { XCTAssertEqual(try rows(new.path, table), try rows(third.path, table), table) }
        // A trip that missed streets when it was backed up is matched again once they are in.
        try diary.setMatched(tripStart: d(100), version: "v", complete: false)
        let open = tempPath()
        try diary.packedBackup(to: URL(fileURLWithPath: open))
        XCTAssertEqual(try restore(open).diary.unmatched(version: "v").map { [$0.fresh, $0.restored, $0.done] }, [[false, true, false]])
    }

    func testBackupsOfEarlierVersionsRestore() throws {
        let diary = try Diary(path: tempPath())
        try fillRich(diary)
        let plain = tempPath(), packed = tempPath()
        try diary.backup(to: URL(fileURLWithPath: plain))
        let data = try Data(contentsOf: URL(fileURLWithPath: plain))
        // 0.9.57 to 0.9.65: a mark, the size, deflate.
        try (Data("LifePath".utf8) + withUnsafeBytes(of: UInt64(data.count).littleEndian) { Data($0) } + ((data as NSData).compressed(using: .zlib) as Data))
            .write(to: URL(fileURLWithPath: packed))
        for file in [plain, packed] {
            XCTAssertEqual(try Diary.backupSummary(at: file).points, 3)
            let new = try Diary(path: tempPath())
            XCTAssertEqual(try new.merge(backupAt: file), MergeResult(addedPoints: 3, fresh: true))
            XCTAssertEqual(try new.points(from: d(0), to: d(1000)), try diary.points(from: d(0), to: d(1000)))
        }
    }

    func testDamagedBackupsAreRefused() throws {
        let diary = try Diary(path: tempPath())
        try fillRich(diary)
        try diary.append((1000..<9000).map { pt(Double($0)) })
        let good = tempPath()
        try diary.packedBackup(to: URL(fileURLWithPath: good))
        let data = try Data(contentsOf: URL(fileURLWithPath: good))
        for part in [0.1, 0.5, 0.9, 0.999] {
            let bad = tempPath()
            try data.prefix(Int(Double(data.count) * part)).write(to: URL(fileURLWithPath: bad))
            XCTAssertThrowsError(try Diary.backupSummary(at: bad), "cut off at \(part)")
            var changed = data
            changed[Int(Double(data.count) * part)] ^= 0x55
            try changed.write(to: URL(fileURLWithPath: bad))
            // Refused, or read whole all the same: never a diary with less in it.
            if let s = try? Diary.backupSummary(at: bad) { XCTAssertEqual(s.points, 8003, "changed at \(part)") }
        }
        XCTAssertThrowsError(try Diary.backupSummary(at: tempPath() + "/none"))
    }

    func testEmptyDiaryBacksUp() throws {
        let file = tempPath()
        try Diary(path: tempPath()).packedBackup(to: URL(fileURLWithPath: file))
        XCTAssertEqual(try Diary.backupSummary(at: file), BackupSummary(points: 0, first: nil, last: nil))
    }

    func testMergeKeepsCurrentRows() throws {
        let diary = try Diary(path: tempPath())
        try diary.append((0...9).map { pt(Double($0), lat: 1) })
        let path = try backupFile { try $0.append((5...14).map { pt(Double($0), lat: 9) }) }
        XCTAssertEqual(try diary.merge(backupAt: path), MergeResult(addedPoints: 5, fresh: false))
        let got = try diary.points(from: d(0), to: d(100))
        XCTAssertEqual(got.map(\.t), (0...14).map { d(Double($0)) })
        XCTAssertEqual(got.map(\.lat), Array(repeating: 1, count: 10) + Array(repeating: 9, count: 5))
    }

    func testMergeMarksCachesStale() throws {
        let diary = try Diary(path: tempPath())
        try diary.append([pt(1)])
        try diary.saveTripLines([line(1, 2)], replacingFrom: d(0))
        for k in ["smoothingVersion", "matcherVersion", "daysVersion"] { try diary.setMeta(k, "1") }
        let path = try backupFile { try $0.append([pt(100)]); try $0.saveTripLines([line(100, 200)], replacingFrom: d(0)) }
        XCTAssertFalse(try diary.merge(backupAt: path).fresh)
        for k in ["smoothingVersion", "matcherVersion", "daysVersion"] { XCTAssertNil(try diary.meta(k)) }
        XCTAssertEqual(try diary.tripLines(minLat: 0, maxLat: 90, minLon: 0, maxLon: 90, from: d(0), to: d(1000)), [line(1, 2)])
    }

    func testMergePlacesOnlyIntoPlacelessDiary() throws {
        func backup() throws -> String {
            try backupFile { b in
                try b.append([pt(100), pt(200)])
                try b.saveLearned(places: [home], removing: [], visits: [Visit(start: d(100), end: d(200), placeId: 1)],
                                  meta: "placesProcessedUntil", "200.0")
            }
        }
        // (a) The current diary has a place: kept as it is, the backup's place is not taken, the cursor goes back to the backup's first point.
        let a = try Diary(path: tempPath())
        let flat = place(2, name: "Flat", cells: [PlaceCell(x: 5, y: 5): 1])
        try a.append([pt(1000)])
        try a.saveLearned(places: [flat], removing: [], visits: [], meta: "placesProcessedUntil", "1000.0")
        _ = try a.merge(backupAt: try backup())
        XCTAssertEqual(try a.places(), [flat])
        XCTAssertEqual(try a.meta("placesProcessedUntil").flatMap(Double.init), 100)
        // (b) Points but no place: the backup's named place and visits come in, the cursor is the earlier of the two.
        let b = try Diary(path: tempPath())
        try b.append([pt(1000)])
        try b.setMeta("placesProcessedUntil", "1000.0")
        _ = try b.merge(backupAt: try backup())
        XCTAssertEqual(try b.places(), [home])
        XCTAssertEqual(try b.visits(from: d(0), to: d(1000)), [Visit(start: d(100), end: d(200), placeId: 1)])
        XCTAssertEqual(try b.meta("placesProcessedUntil").flatMap(Double.init), 200)
    }

    func testMergeStepsNeverLowered() throws {
        let mainPath = tempPath()
        let diary = try Diary(path: mainPath)
        try diary.saveSteps([DaySteps(day: "2026-11-01", steps: 5000, distance: nil, floorsUp: nil)])
        let path = try backupFile {
            try $0.saveSteps([DaySteps(day: "2026-11-01", steps: 4000, distance: nil, floorsUp: nil),
                              DaySteps(day: "2026-11-02", steps: 3000, distance: nil, floorsUp: nil)])
        }
        _ = try diary.merge(backupAt: path)
        let rows = try DatabaseQueue(path: mainPath).read { try Row.fetchAll($0, sql: "SELECT day, steps FROM daySteps ORDER BY day") }
        XCTAssertEqual(rows.map { $0["day"] as String }, ["2026-11-01", "2026-11-02"])
        XCTAssertEqual(rows.map { $0["steps"] as Int }, [5000, 3000])
    }

    func testMergeTwiceAddsNothing() throws {
        let mainPath = tempPath()
        let diary = try Diary(path: mainPath)
        let path = try backupFile(fillRich)
        XCTAssertEqual(try diary.merge(backupAt: path).addedPoints, 3)
        try diary.setMeta("smoothingVersion", "3")
        let before = try Diary.mergedTables.map { try count(mainPath, $0) }
        XCTAssertEqual(try diary.merge(backupAt: path), MergeResult(addedPoints: 0, fresh: false))
        XCTAssertEqual(try diary.meta("smoothingVersion"), "3")
        XCTAssertEqual(try Diary.mergedTables.map { try count(mainPath, $0) }, before)
    }

    func testFailedMergeChangesNothing() throws {
        let diary = try Diary(path: tempPath())
        try diary.append([pt(1)])
        try diary.setMeta("smoothingVersion", "3")
        let path = try backupFile { try $0.append([pt(100), pt(200)]) }
        try DatabaseQueue(path: path).write { try $0.execute(sql: "DROP TABLE daySteps") }
        XCTAssertThrowsError(try diary.merge(backupAt: path))
        XCTAssertEqual(try diary.points(from: d(0), to: d(1000)), [pt(1)])
        XCTAssertEqual(try diary.meta("smoothingVersion"), "3")
    }

    func testOldBackupMigratesAndMerges() throws {
        let original = tempPath()
        do {   // a v4 database exactly as v0.3.0 left it
            let q = try DatabaseQueue(path: original)
            try q.write { db in
                try db.execute(sql: """
                    CREATE TABLE point(
                        t REAL PRIMARY KEY, lat REAL, lon REAL, rawLat REAL, rawLon REAL,
                        hAcc REAL, speed REAL, kind TEXT, course REAL);
                    CREATE TABLE event(
                        id INTEGER PRIMARY KEY AUTOINCREMENT, t REAL, kind TEXT, detail TEXT);
                    CREATE INDEX event_t ON event(t);
                    CREATE TABLE smoothedPoint(t REAL PRIMARY KEY, lat REAL, lon REAL);
                    CREATE TABLE tripLine(
                        start REAL PRIMARY KEY, end REAL, minLat REAL, maxLat REAL, minLon REAL, maxLon REAL,
                        distance REAL, coords BLOB);
                    CREATE INDEX tripLine_end ON tripLine(end);
                    CREATE TABLE place(
                        id INTEGER PRIMARY KEY, name TEXT, updatedAt REAL, totalSeconds REAL, visits INTEGER, isCandidate INTEGER,
                        pinLat REAL, pinLon REAL, visitDays TEXT, lastVisit REAL);
                    CREATE TABLE placeCell(
                        placeId INTEGER, x INTEGER, y INTEGER, weight REAL, recent REAL, PRIMARY KEY(placeId, x, y));
                    CREATE TABLE visit(start REAL PRIMARY KEY, end REAL, placeId INTEGER);
                    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
                    CREATE TABLE grdb_migrations(identifier TEXT NOT NULL PRIMARY KEY);
                    INSERT INTO grdb_migrations VALUES ('v1'), ('v2'), ('v3'), ('v4');
                    INSERT INTO point VALUES (100, 1, 2, 3, 4, 5, 6, 'still', -1), (200, 1, 2, 3, 4, 5, 6, 'still', -1);
                    """)
            }
        }
        let bytes = try Data(contentsOf: URL(fileURLWithPath: original))
        let copy = tempPath()
        try FileManager.default.copyItem(atPath: original, toPath: copy)
        XCTAssertEqual(try Diary.backupSummary(at: copy).points, 2)
        let diary = try Diary(path: tempPath())
        XCTAssertEqual(try diary.merge(backupAt: copy).addedPoints, 2)
        XCTAssertEqual(try diary.points(from: d(0), to: d(1000)), [pt(100), pt(200)])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: original)), bytes)
    }

    func testMergeCoversEveryTable() throws {
        let path = tempPath()
        _ = try Diary(path: path)
        let tables = try DatabaseQueue(path: path).read { try String.fetchSet($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table'") }
        XCTAssertEqual(tables.subtracting(Diary.mergedTables + Diary.rebuiltTables + ["event", "meta", "grdb_migrations", "sqlite_sequence"]), [])
    }

    func testAreasRoundTrip() throws {
        let diary = try Diary(path: tempPath())
        let ring: [(lat: Double, lon: Double)] = [(52, 5), (52, 5.1), (52.1, 5.1), (52, 5)]
        let hole: [(lat: Double, lon: Double)] = [(52.01, 5.01), (52.01, 5.02), (52.02, 5.02), (52.01, 5.01)]
        let a = Area(id: 10, level: 8, name: "Utrecht", rings: [ring], holes: [hole])
        let tile = Tile(lat: 52.05, lon: 5.05)
        try diary.saveTile(tile, ways: [], stops: [], version: 1)
        XCTAssertEqual(try diary.tilesWithoutAreas(), [tile])
        try diary.saveAreas([a], tile: tile)
        XCTAssertTrue(try diary.tilesWithoutAreas().isEmpty)
        XCTAssertEqual(try diary.areas(minLat: 52.04, maxLat: 52.06, minLon: 5.04, maxLon: 5.06), [a])
        XCTAssertEqual(try diary.areaNames(minLat: 52.04, maxLat: 52.06, minLon: 5.04, maxLon: 5.06).map(\.maxLat), [a.bounds.maxLat])
        XCTAssertTrue(try diary.areas(minLat: 53, maxLat: 54, minLon: 5, maxLon: 6).isEmpty)
        XCTAssertEqual(try diary.storedAreas([10, 11]), [10: AreaLabel(level: a.level, name: a.name)])
        XCTAssertEqual(try diary.area(id: 10), a)
        XCTAssertNil(try diary.area(id: 11))
    }

    func testProgressRoundTrip() throws {
        let diary = try Diary(path: tempPath())
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        try diary.saveProgress([AreaProgress(areaId: 1, covered: 2, total: 5)], covered: ["7": t, "9": t + 86_400], bike: false)
        try diary.saveProgress([AreaProgress(areaId: 1, covered: 3, total: 5)], covered: ["7": t], bike: true)
        XCTAssertEqual(try diary.areaProgress(bike: false), [AreaProgress(areaId: 1, covered: 2, total: 5)])
        XCTAssertEqual(try diary.areaProgress(bike: true), [AreaProgress(areaId: 1, covered: 3, total: 5)])
        XCTAssertEqual(try diary.newStreets(from: t, to: t + 3600, bike: false), 1)
        XCTAssertEqual(try diary.newStreets(from: t, to: t + 2 * 86_400, bike: false), 2)
        try diary.saveProgress([], covered: [:], bike: false)
        XCTAssertTrue(try diary.areaProgress(bike: false).isEmpty)
    }

    /// A new smoother redraws every trip, but only trips with another start or end go on the streets again.
    func testRedrawnTripsKeepTheirStreets() throws {
        let diary = try Diary(path: tempPath())
        func line(_ a: Double, _ b: Double) -> TripLine {
            TripLine(start: d(a), end: d(b), minLat: 52, maxLat: 52, minLon: 5, maxLon: 5, distance: 10, coords: [(52, 5, 1), (52, 5.001, 1)])
        }
        try diary.saveTripLines([line(100, 200), line(300, 400), line(500, 600)], replacingFrom: d(0))
        for t in [100.0, 300, 500] { try diary.setMatched(tripStart: d(t), version: "9", complete: true) }
        try diary.replaceTripLines(with: [line(100, 200), line(300, 410)], from: d(0))
        XCTAssertEqual(try diary.unmatched(version: "9").map(\.start), [d(300)])
        // New street rules: all of them, but a good line stays until every street it needs is here, also when it is drawn again.
        XCTAssertEqual(try diary.unmatched(version: "10").map { [$0.fresh, $0.restored] }, [[true, true], [true, false], [true, true]])
        try diary.keepLine(tripStart: d(100), version: "10")
        try diary.replaceTripLines(with: [line(100, 200)], from: d(0))
        XCTAssertEqual(try diary.unmatched(version: "10").last.map { [$0.fresh, $0.restored, $0.done] }, [false, true, false])
    }

    func testReplaceTripLineTouchesOnlyThatTrip() throws {
        let diary = try Diary(path: tempPath())
        func line(_ start: Double, _ lat: Double) -> TripLine {
            TripLine(start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: start + 60), minLat: lat, maxLat: lat,
                     minLon: 5, maxLon: 5, distance: 100, coords: [(lat, 5, 1), (lat, 5.001, 1)])
        }
        try diary.saveTripLines([line(0, 52), line(1000, 52)], replacingFrom: .distantPast)
        XCTAssertTrue(try diary.replaceTripLine(line(0, 53)))
        XCTAssertFalse(try diary.replaceTripLine(line(5000, 53)))   // not cached: nothing written
        let all = try diary.tripLines(from: .distantPast, to: .distantFuture)
        XCTAssertEqual(all.map(\.minLat), [53, 52])
    }

    func testRoutesRoundTripAndResolveAsWays() throws {
        let diary = try Diary(path: tempPath())
        let r = Route(id: 7, mode: .train, stops: [Route.Stop(id: 11, lat: 52, lon: 5), Route.Stop(id: 13, lat: 52, lon: 5.2)],
                      path: [(52, 5), (52, 5.1), (52, 5.2)])
        try diary.saveRoutes([r])
        XCTAssertEqual(try diary.routes(minLat: 51.9, maxLat: 52.1, minLon: 5.05, maxLon: 5.06), [r])
        XCTAssertEqual(try diary.routes(ids: [7, 8]), [r])
        let ways = try diary.ways(ids: [-7])
        XCTAssertEqual(ways.map(\.id), [-7])
        XCTAssertEqual(ways.first?.kind, .rail)
        XCTAssertEqual(ways.first?.coords.count, 3)
    }

    func testDeleteRecordsRemovesOnlyThatRange() throws {
        let diary = try Diary(path: tempPath())
        func p(_ t: Double) -> FilteredPoint {
            FilteredPoint(t: Date(timeIntervalSince1970: t), lat: 52, lon: 5, rawLat: 52, rawLon: 5, hAcc: 5, speed: 1, kind: .moving)
        }
        try diary.append([p(100), p(200), p(86_500), p(86_600)])
        func line(_ s: Double, _ e: Double) -> TripLine {
            TripLine(start: Date(timeIntervalSince1970: s), end: Date(timeIntervalSince1970: e), minLat: 52, maxLat: 52, minLon: 5, maxLon: 5,
                     distance: 10, coords: [(52, 5, 1), (52, 5.001, 1)])
        }
        try diary.saveTripLines([line(100, 200), line(86_500, 86_600)], replacingFrom: .distantPast)
        try diary.saveMatches(tripStart: Date(timeIntervalSince1970: 100), [],
                              modes: [ModeStretch(seq: 0, mode: .walk, confidence: 1, start: Date(timeIntervalSince1970: 100), end: Date(timeIntervalSince1970: 200))])
        let home = Place(id: 1, name: "Secret", cells: [PlaceGrid.cell(lat: 52, lon: 5): 3600], updatedAt: Date(timeIntervalSince1970: 0),
                         lastVisit: Date(timeIntervalSince1970: 300), totalSeconds: 3600, visits: 1, isCandidate: false)
        try diary.savePlaces([home], removing: [])
        try diary.saveVisits([Visit(start: Date(timeIntervalSince1970: 300), end: Date(timeIntervalSince1970: 4000), placeId: 1)])

        let n = try diary.deleteRecords(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 86_400), days: ["1970-01-01"])
        XCTAssertEqual(n, 2)
        XCTAssertEqual(try diary.points(from: .distantPast, to: .distantFuture).map(\.t.timeIntervalSince1970), [86_500, 86_600])
        XCTAssertEqual(try diary.tripLines(from: .distantPast, to: .distantFuture).map(\.start.timeIntervalSince1970), [86_500])
        XCTAssertTrue(try diary.modes(tripStart: Date(timeIntervalSince1970: 100)).isEmpty)
        XCTAssertTrue(try diary.places().isEmpty)                       // known only from the deleted day
        XCTAssertEqual(try diary.meta("coverageDirty"), "1")
    }

    /// iOS hands over the last week's steps again on every run: a deleted day stays deleted.
    func testStepsOfADeletedDayStayAway() throws {
        let diary = try Diary(path: tempPath())
        let today = Days.key(Date(), .current), before = Days.key(Date().addingTimeInterval(-3 * 86_400), .current)
        let steps = [today, before].map { DaySteps(day: $0, steps: 1000, distance: nil, floorsUp: nil) }
        try diary.saveSteps(steps)
        try diary.deleteRecords(from: .distantPast, to: Date(timeIntervalSince1970: 1), days: [before])
        try diary.saveSteps(steps)
        XCTAssertEqual(try diary.lifeStats().steps, 1000)
    }

    /// Matching of a trip that was cut differently goes, and the days are counted again from there; that of a trip with a line stays.
    func testLeftoverMatchesGo() throws {
        let diary = try Diary(path: tempPath())
        func save(_ t: Double) throws {
            try diary.saveMatches(tripStart: d(t), [MatchedStretch(seq: 0, wayId: 1, fromM: 0, toM: 50, confidence: 0.9, start: d(t), end: d(t + 10))],
                                  modes: [ModeStretch(seq: 0, mode: .walk, confidence: 1, start: d(t), end: d(t + 10))], hits: [SegmentHit(wayId: 1, seg: Int(t), bike: false)])
        }
        for t in [100.0, 150, 500] { try save(t) }
        try diary.saveTripLines([TripLine(start: d(100), end: d(200), minLat: 52, maxLat: 52, minLon: 5, maxLon: 5, distance: 10, coords: [(52, 5, 1), (52, 5.001, 1)])],
                                replacingFrom: .distantPast)
        try diary.deleteLeftoverMatches()
        XCTAssertEqual(try diary.modes(from: .distantPast, to: .distantFuture).keys.map { $0 }, [d(100)])
        XCTAssertEqual(try diary.segmentHitsDated().map(\.tripStart), [d(100)])
        XCTAssertTrue(try diary.matches(tripStart: d(150)).isEmpty)
        XCTAssertEqual(try diary.meta("streetsUntil").flatMap(Double.init), d(150).timeIntervalSince1970)
        try diary.setMeta("streetsUntil", "")
        try diary.deleteLeftoverMatches()
        XCTAssertEqual(try diary.meta("streetsUntil"), "")   // nothing left over: nothing to count again
    }

    /// A transit stretch (seq 0) saved beside the matcher's stretches (also from seq 0) must not collide; they come back in time order.
    func testMatchesWithRepeatedSeqSaveInTimeOrder() throws {
        let diary = try Diary(path: tempPath())
        let walk = MatchedStretch(seq: 0, wayId: 1, fromM: 0, toM: 50, confidence: 0.9, start: d(100), end: d(200))
        let ride = MatchedStretch(seq: 0, wayId: -7, fromM: 0, toM: 900, confidence: 1, start: d(300), end: d(600))
        let after = MatchedStretch(seq: 1, wayId: 2, fromM: 0, toM: 40, confidence: 0.9, start: d(700), end: d(800))
        try diary.saveMatches(tripStart: d(100), [walk, after, ride], modes: [])
        XCTAssertEqual(try diary.matches(tripStart: d(100)).map(\.wayId), [1, -7, 2])
    }

    /// A rebuild replaces lines in place: later lines stay until replaced, stale ones in the gap go, the tail is dropped at the end.
    func testTripLinesReplacedInPlace() throws {
        let diary = try Diary(path: tempPath())
        try diary.saveTripLines([line(100, 200), line(250, 260), line(300, 400), line(500, 600)], replacingFrom: d(0))
        try diary.replaceTripLines(with: [line(100, 210)], from: d(100))
        XCTAssertEqual(try diary.tripLines(from: d(0), to: d(1000)).map(\.end), [d(210), d(260), d(400), d(600)], "later lines stay")
        try diary.replaceTripLines(with: [line(300, 400)], from: d(210))   // the pottering line at 250 goes
        XCTAssertEqual(try diary.tripLines(from: d(0), to: d(1000)).map(\.start), [d(100), d(300), d(500)])
        try diary.deleteTripLines(from: d(300), except: [d(300)])
        XCTAssertEqual(try diary.tripLines(from: d(0), to: d(1000)).map(\.start), [d(100), d(300)])
    }

    /// Each trip keeps its own matching state; a line saved again starts over, other trips are not touched.
    func testMatchingStatePerTrip() throws {
        let diary = try Diary(path: tempPath())
        try diary.saveTripLines([line(100, 200), line(200, 300), line(400, 500)], replacingFrom: d(0))
        try diary.setMatched(tripStart: d(100), version: "1", complete: true)
        try diary.setMatched(tripStart: d(200), version: "1", complete: false)
        var left = try diary.unmatched(version: "1")
        XCTAssertEqual(left.map(\.start), [d(400), d(200)])
        XCTAssertEqual(left.map(\.fresh), [true, false])
        try diary.replaceTripLine(line(100, 200))   // the matcher's own save keeps the state
        XCTAssertEqual(try diary.unmatched(version: "1").count, 2)
        try diary.replaceTripLines(with: [line(100, 200)], from: d(100))
        left = try diary.unmatched(version: "1")
        XCTAssertEqual(left.map(\.start), [d(400)])   // the same trip drawn again is still on its streets
        try diary.replaceTripLines(with: [line(100, 210)], from: d(100))
        XCTAssertTrue(try diary.unmatched(version: "1").contains { $0.start == d(100) && $0.fresh })
        XCTAssertEqual(try diary.unmatched(version: "2").allSatisfy(\.fresh), true)
        XCTAssertEqual(try diary.tripSpans().first?.start, d(100))
    }

    /// Rests stored at the wrong place are corrected once; places are learned again and get their names back.
    func testRepairRests() throws {
        let diary = try Diary(path: tempPath())
        func at(_ t: Double, _ lat: Double, _ kind: PointKind = .still) -> FilteredPoint {
            FilteredPoint(t: d(t), lat: lat, lon: 5, rawLat: lat, rawLon: 5, hAcc: 5, speed: 0, kind: kind)
        }
        let honest = [at(100, 52), at(400, 52), at(9000, 52.4, .moving), at(9300, 52.4), at(9600, 52.4), at(9700, 52.4, .moving)]
        try diary.append(honest + [at(9450, 52), at(9500, 52)])
        let cell = PlaceGrid.cell(lat: 52, lon: 5)
        func home(_ id: Int64, _ name: String?) -> Place {
            Place(id: id, name: name, cells: [cell: 1], recent: [cell: 1], visitDays: [], updatedAt: d(400), lastVisit: d(400), totalSeconds: 300,
                  visits: 1, isCandidate: false, realDays: [])
        }
        try diary.saveLearned(places: [home(3, "Flat")], removing: [], visits: [Visit(start: d(100), end: d(400), placeId: 3)], meta: "placesProcessedUntil", "9600")
        try diary.setMeta("smoothingVersion", "5")

        let fixed = try XCTUnwrap(diary.repairRests())
        XCTAssertEqual(fixed.moved, 2); XCTAssertEqual(fixed.removed, 0)
        let after = try diary.points(from: d(0), to: d(10_000))
        XCTAssertEqual(after.count, 8, "no rest is lost")
        XCTAssertEqual(after.filter { honest.map(\.t).contains($0.t) }, honest, "honest points stay as they were")
        XCTAssertEqual(after.filter { $0.t == d(9450) || $0.t == d(9500) }.map(\.lat), [52.4, 52.4])
        XCTAssertEqual(after.first { $0.t == d(9450) }?.rawLat, 52, "the stored position stays readable")
        XCTAssertTrue(try diary.places().isEmpty)
        XCTAssertTrue(try diary.visits(from: d(0), to: d(10_000)).isEmpty)
        XCTAssertNil(try diary.meta("placesProcessedUntil")); XCTAssertNil(try diary.meta("smoothingVersion"))
        XCTAssertNil(try diary.repairRests(), "once")

        try diary.returnNames()
        XCTAssertNotNil(try diary.meta("placeNames"), "waits until the place is learned")
        try diary.savePlaces([home(1, nil)], removing: [])
        try diary.returnNames()
        XCTAssertEqual(try diary.places().first?.name, "Flat")
        XCTAssertNil(try diary.meta("placeNames"))
    }

    /// A new install checks its empty diary first; the backup restored after that must still be checked.
    func testRestsAreCheckedAfterRestoringIntoAnEmptyDiary() throws {
        let path = tempPath(), backup = try Diary(path: path), diary = try Diary(path: tempPath())
        try backup.append([pt(100), pt(400)])
        _ = try diary.repairRests()
        _ = try Diary.backupSummary(at: path)
        XCTAssertTrue(try diary.merge(backupAt: path).fresh)
        XCTAssertNotNil(try diary.repairRests())
    }

    func testRepairLeavesAnHonestDiaryAlone() throws {
        let diary = try Diary(path: tempPath())
        try diary.append([pt(100), pt(400), pt(700)])
        try diary.setMeta("placesProcessedUntil", "700")
        let fixed = try XCTUnwrap(diary.repairRests())
        XCTAssertEqual(fixed.moved + fixed.removed, 0)
        XCTAssertEqual(try diary.points(from: d(0), to: d(1000)), [pt(100), pt(400), pt(700)])
        XCTAssertEqual(try diary.meta("placesProcessedUntil"), "700")
    }

    /// Two days: a night at home saved as moving, a walk, an evening elsewhere.
    private func twoDays() -> [FilteredPoint] {
        func p(_ t: Double, _ lat: Double, _ kind: PointKind) -> FilteredPoint {
            FilteredPoint(t: d(1_800_000_000 + t), lat: lat, lon: 5, rawLat: lat, rawLon: 5, hAcc: 10, speed: 1, kind: kind)
        }
        let night = stride(from: 0.0, to: 30_000, by: 60).map { p($0, 52, .moving) }
        let walk = stride(from: 30_000.0, to: 31_800, by: 10).map { p($0, 52 + ($0 - 30_000) * 1.4 / 111_195, .moving) }
        let evening = stride(from: 31_800.0, to: 60_000, by: 600).map { p($0, 52 + 2520 / 111_195, .still) }
        return night + walk + evening
    }

    func testStaysComeFromPositionAndGrowWithoutDoubles() throws {
        let diary = try Diary(path: tempPath()), all = twoDays(), now = d(1_800_100_000)
        try diary.append(Array(all.prefix(560)))
        try diary.updateSpans(from: .distantPast, now: now)
        XCTAssertEqual(try diary.stays().count, 1)
        try diary.append(Array(all.dropFirst(560)))
        try diary.updateSpans(from: now, now: now)   // later than everything new: it still goes on where it stopped
        let grown = try diary.spans()
        XCTAssertEqual(grown.filter { $0.kind == .stay }.count, 2)
        XCTAssertEqual(grown.filter { $0.kind == .outside }.count, 1)
        try diary.updateSpans(from: .distantPast, now: now)
        XCTAssertEqual(try diary.spans(), grown)
        try diary.updateSpans(from: now, now: now)   // from the last stay on: its recorded time isn't stored twice
        let recorded = { try diary.spans().filter { $0.kind == .recorded }.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) } }
        XCTAssertEqual(try recorded(), 59_400, accuracy: 700)
        try diary.deleteRecords(from: d(1_800_031_800), to: now, days: [])
        try diary.updateSpans(from: now, now: now)
        XCTAssertEqual(try diary.stays().count, 1)
    }

    func testAPinByHandStaysAndADeletedOneStaysAway() throws {
        let diary = try Diary(path: tempPath()), now = d(1_800_100_000)
        try diary.append(twoDays())
        try diary.updateSpans(from: .distantPast, now: now)
        let pin = try XCTUnwrap(diary.makePin(lat: 52, lon: 5, now: now))
        XCTAssertTrue(pin.isVisible(at: now)); XCTAssertEqual(pin.totalSeconds, 30_000, accuracy: 200)
        XCTAssertEqual(try diary.makePin(lat: 52.0002, lon: 5, now: now)?.id, pin.id)
        XCTAssertEqual(try diary.stays().first?.placeId, pin.id)
        try diary.renamePlace(pin.id, to: "Here")
        var older = pin; older.kept = nil   // a run that read it before
        try diary.savePlaces([older], removing: [])
        XCTAssertEqual(try diary.places().first?.kept, true)
        try diary.deleteRecords(from: now, to: now + 1, days: [])
        XCTAssertEqual(try diary.places().map(\.name), ["Here"])
        try diary.deletePin(pin.id)
        XCTAssertEqual(try diary.places().first?.isVisible(at: now), false); XCTAssertNil(try diary.places().first?.name)
    }

    func testAMergedPlaceKeepsItsNameAndPin() throws {
        let diary = try Diary(path: tempPath())
        func place(_ id: Int64, _ name: String?) -> Place {
            Place(id: id, name: name, cells: [PlaceCell(x: 1, y: 1): 5], updatedAt: d(0), lastVisit: d(0), totalSeconds: 5, visits: 1, isCandidate: true)
        }
        try diary.savePlaces([place(1, nil), place(2, "Mine")], removing: [])
        var kept = place(1, "Mine"); kept.kept = true
        XCTAssertNotNil(try diary.makePin(lat: PlaceGrid.center(of: PlaceCell(x: 1, y: 1)).lat, lon: PlaceGrid.center(of: PlaceCell(x: 1, y: 1)).lon))
        try diary.savePlaces([kept], removing: [2])
        XCTAssertEqual(try diary.places().map(\.name), ["Mine"])
    }

    func testZonesNightsAndStaysTravelInABackup() throws {
        let diary = try Diary(path: tempPath()), now = d(1_800_100_000), file = tempPath()
        try diary.append(twoDays())
        try diary.updateSpans(from: .distantPast, now: now)
        for (zone, t) in [("Europe/Amsterdam", 5.0), ("Europe/Amsterdam", 6), ("Asia/Shanghai", 1_800_050_000)] { try diary.note(zone: zone, at: d(t)) }
        try diary.setNight("2027-01-15", at: (52, 5))
        try diary.packedBackup(to: URL(fileURLWithPath: file))
        _ = try Diary.backupSummary(at: file)
        let other = try Diary(path: tempPath())
        try other.note(zone: "Europe/Paris", at: d(9))
        _ = try other.merge(backupAt: file)
        XCTAssertEqual(try other.spans(), try diary.spans())
        XCTAssertEqual(try other.zones().zone(at: d(100)).identifier, "Europe/Amsterdam")
        XCTAssertEqual(try other.zones().zone(at: now).identifier, "Asia/Shanghai")
        XCTAssertEqual(try other.nightsByHand().keys.sorted(), ["2027-01-15"])
        try other.setNight("2027-01-15", at: nil)
        XCTAssertTrue(try other.nightsByHand().isEmpty)
    }
}
