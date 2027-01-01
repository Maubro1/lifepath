import Foundation
import GRDB
import Core

public struct BackupSummary: Sendable, Equatable {
    public var points: Int
    public var first: Date?
    public var last: Date?
}

public struct MergeResult: Sendable, Equatable {
    public var addedPoints: Int
    public var fresh: Bool
}

public enum DiaryError: Error, Equatable, LocalizedError {
    case newerBackup

    public var errorDescription: String? {
        "This backup was made by a newer version of LifePath. Update the app, then restore it again."
    }
}

public final class Diary: Sendable {
    let pool: DatabasePool

    public init(path: String) throws {
        pool = try DatabasePool(path: path)   // WAL
        try Self.migrator().migrate(pool)
    }

    private static func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE point(
                    t REAL PRIMARY KEY, lat REAL, lon REAL, rawLat REAL, rawLon REAL,
                    hAcc REAL, speed REAL, kind TEXT);
                CREATE TABLE event(
                    id INTEGER PRIMARY KEY AUTOINCREMENT, t REAL, kind TEXT, detail TEXT);
                CREATE INDEX event_t ON event(t);
                """)
        }
        migrator.registerMigration("v2") { db in
            try db.execute(sql: """
                ALTER TABLE point ADD COLUMN course REAL;
                CREATE TABLE smoothedPoint(t REAL PRIMARY KEY, lat REAL, lon REAL);
                """)
        }
        migrator.registerMigration("v3") { db in
            try db.execute(sql: """
                CREATE TABLE tripLine(
                    start REAL PRIMARY KEY, end REAL, minLat REAL, maxLat REAL, minLon REAL, maxLon REAL,
                    distance REAL, coords BLOB);
                CREATE INDEX tripLine_end ON tripLine(end);
                """)
        }
        migrator.registerMigration("v4") { db in
            // weight / recent are NULL when the cell is absent from that map.
            try db.execute(sql: """
                CREATE TABLE place(
                    id INTEGER PRIMARY KEY, name TEXT, updatedAt REAL, totalSeconds REAL, visits INTEGER, isCandidate INTEGER,
                    pinLat REAL, pinLon REAL, visitDays TEXT, lastVisit REAL);
                CREATE TABLE placeCell(
                    placeId INTEGER, x INTEGER, y INTEGER, weight REAL, recent REAL, PRIMARY KEY(placeId, x, y));
                CREATE TABLE visit(start REAL PRIMARY KEY, end REAL, placeId INTEGER);
                CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
                """)
        }
        migrator.registerMigration("v5") { db in
            // Additive: places saved before v5 load with no real days and are refilled by the next real visit.
            try db.execute(sql: "ALTER TABLE place ADD COLUMN realDays TEXT; ALTER TABLE place ADD COLUMN recentDurations TEXT;")
        }
        migrator.registerMigration("v6") { db in
            // Streets cache: recomputable from OSM and the stored points.
            try db.execute(sql: """
                CREATE TABLE way(
                    id INTEGER PRIMARY KEY, kind TEXT, name TEXT, oneway INTEGER, nodes BLOB, coords BLOB,
                    minLat REAL, maxLat REAL, minLon REAL, maxLon REAL);
                CREATE INDEX way_lat ON way(minLat, maxLat);
                CREATE TABLE tile(x INTEGER, y INTEGER, fetchedAt REAL, PRIMARY KEY(x, y));
                CREATE TABLE matchedStretch(
                    tripStart REAL, seq INTEGER, wayId INTEGER, fromM REAL, toM REAL, confidence REAL, start REAL, end REAL,
                    PRIMARY KEY(tripStart, seq));
                """)
        }
        migrator.registerMigration("v7") { db in
            // Additive. activity is kept like points (CoreMotion history lasts only 7 days); stop and modeStretch are recomputable caches.
            // tile.version NULL marks a tile stored before stops and cycle ways existed.
            try db.execute(sql: """
                CREATE TABLE activity(t REAL PRIMARY KEY, kind TEXT);
                CREATE TABLE stop(id INTEGER PRIMARY KEY, kind TEXT, lat REAL, lon REAL);
                CREATE INDEX stop_lat ON stop(lat);
                CREATE TABLE modeStretch(
                    tripStart REAL, seq INTEGER, mode TEXT, confidence REAL, start REAL, end REAL,
                    PRIMARY KEY(tripStart, seq));
                ALTER TABLE tile ADD COLUMN version INTEGER;
                """)
        }
        migrator.registerMigration("v8") { db in
            // Additive. NULL countable reads as false, so a pre-v8 way never counts. Hits and covered ways are recomputable caches.
            try db.execute(sql: """
                ALTER TABLE way ADD COLUMN countable INTEGER;
                CREATE TABLE segmentHit(tripStart REAL, wayId INTEGER, seg INTEGER, bike INTEGER, PRIMARY KEY(tripStart, wayId, seg, bike));
                CREATE TABLE coveredWay(wayId INTEGER PRIMARY KEY, bike INTEGER);
                """)
        }
        migrator.registerMigration("v9") { db in
            // Additive. day is a recomputable cache; daySteps is permanent (CoreMotion keeps only 7 days).
            try db.execute(sql: """
                CREATE TABLE day(day TEXT PRIMARY KEY, distance REAL, movingTime REAL, walked REAL, points INTEGER);
                CREATE TABLE daySteps(day TEXT PRIMARY KEY, steps INTEGER, distance REAL, floorsUp INTEGER);
                """)
        }
        migrator.registerMigration("v10") { db in
            // Additive, and a cache: borders are downloaded again when missing, so a backup never carries them.
            try db.execute(sql: """
                CREATE TABLE area(id INTEGER PRIMARY KEY, level INTEGER, name TEXT, minLat REAL, maxLat REAL, minLon REAL, maxLon REAL,
                                  rings BLOB, holes BLOB);
                CREATE TABLE areaTile(x INTEGER, y INTEGER, PRIMARY KEY(x, y));
                """)
        }
        migrator.registerMigration("v11") { db in
            // Additive caches, recomputed after every matching run.
            try db.execute(sql: """
                CREATE TABLE areaProgress(areaId INTEGER, bike INTEGER, covered INTEGER, total INTEGER, PRIMARY KEY(areaId, bike));
                CREATE TABLE streetCovered(key TEXT, bike INTEGER, at REAL, PRIMARY KEY(key, bike));
                """)
        }
        migrator.registerMigration("v12") { db in
            // Additive cache of public-transport routes (downloaded again when missing, never merged from a backup).
            try db.execute(sql: """
                CREATE TABLE route(id INTEGER PRIMARY KEY, mode TEXT, minLat REAL, maxLat REAL, minLon REAL, maxLon REAL, stops BLOB, path BLOB);
                CREATE TABLE routeTile(x INTEGER, y INTEGER, PRIMARY KEY(x, y));
                """)
        }
        migrator.registerMigration("v13") { db in
            // Additive cache column; NULL (a line cached before v13) reads as unknown until the trip-line rebuild refills it.
            try db.execute(sql: "ALTER TABLE tripLine ADD COLUMN topSpeed REAL")
        }
        migrator.registerMigration("v14") { db in
            // Additive cache column: how far street matching got with this line (`setMatched`); NULL, also after a line is saved again: not yet.
            try db.execute(sql: "ALTER TABLE tripLine ADD COLUMN matched TEXT")
        }
        migrator.registerMigration("v15") { db in
            // City borders arrived without shapes until now, so nothing was stored for the tiles ticked off: ask for them again.
            try db.execute(sql: "DELETE FROM areaTile")
        }
        migrator.registerMigration("v16") { db in
            // Cities have their districts, and a border at every level a country draws them: ask again. Stored shapes stay until then.
            try db.execute(sql: "DELETE FROM areaTile")
        }
        migrator.registerMigration("v17") { db in
            // Dutch towns without districts are found while the streets are counted: count once more.
            try db.execute(sql: "INSERT OR REPLACE INTO meta(key, value) VALUES ('coverageDirty', '1')")
        }
        migrator.registerMigration("v18") { db in
            // Additive. `span` is worked out from the points (`updateSpans`); `zone`, `night` and `kept` are not.
            try db.execute(sql: """
                CREATE TABLE span(kind TEXT, start REAL, end REAL, lat REAL, lon REAL, PRIMARY KEY(kind, start));
                CREATE TABLE zone(since REAL PRIMARY KEY, name TEXT);
                CREATE TABLE night(day TEXT PRIMARY KEY, lat REAL, lon REAL);
                ALTER TABLE place ADD COLUMN kept INTEGER;
                """)
        }
        return migrator
    }

    public static func defaultPath() throws -> String {
        let fm = FileManager.default
        let dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        // Best effort: the attribute is unsupported on macOS (CI), and the diary must still open.
        try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: dir.path)
        return dir.appendingPathComponent("diary.sqlite").path
    }

    public func append(_ points: [FilteredPoint]) throws {
        try pool.write { db in
            for p in points {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO point(t, lat, lon, rawLat, rawLon, hAcc, speed, kind, course) VALUES (?,?,?,?,?,?,?,?,?)",
                    arguments: [p.t.timeIntervalSince1970, p.lat, p.lon, p.rawLat, p.rawLon, p.hAcc, p.speed, p.kind.rawValue, p.course])
            }
        }
    }

    public func log(_ events: [LoggedEvent]) throws {
        try pool.write { db in
            for e in events {
                try db.execute(sql: "INSERT INTO event(t, kind, detail) VALUES (?,?,?)",
                               arguments: [e.t.timeIntervalSince1970, e.kind, e.detail])
            }
        }
    }

    public func lastPoint() throws -> FilteredPoint? {
        try pool.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM point ORDER BY t DESC LIMIT 1").map(Self.point)
        }
    }

    /// When recording began: the first point's time, nil in an empty diary.
    public func firstPointTime() throws -> Date? {
        try pool.read { db in try Double.fetchOne(db, sql: "SELECT MIN(t) FROM point").map { Date(timeIntervalSince1970: $0) } }
    }

    public func points(from: Date, to: Date) throws -> [FilteredPoint] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM point WHERE t >= ? AND t <= ? ORDER BY t",
                             arguments: [from.timeIntervalSince1970, to.timeIntervalSince1970]).map(Self.point)
        }
    }

    /// Up to `limit` points in the box with `after < t <= to`, in ascending time order: read in chunks with the last `t` as cursor.
    public func points(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double, after: Date, to: Date, limit: Int) throws -> [FilteredPoint] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM point WHERE lat >= ? AND lat <= ? AND lon >= ? AND lon <= ? AND t > ? AND t <= ? ORDER BY t LIMIT ?",
                             arguments: [minLat, maxLat, minLon, maxLon, after.timeIntervalSince1970, to.timeIntervalSince1970, limit]).map(Self.point)
        }
    }

    public func smoothed(from: Date, to: Date) throws -> [(t: Date, lat: Double, lon: Double)] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM smoothedPoint WHERE t >= ? AND t <= ? ORDER BY t",
                             arguments: [from.timeIntervalSince1970, to.timeIntervalSince1970]).map {
                (Date(timeIntervalSince1970: $0["t"]), $0["lat"], $0["lon"])
            }
        }
    }

    /// Derived cache: replaced freely, never the stored points.
    public func saveSmoothed(_ pts: [(t: Date, lat: Double, lon: Double)]) throws {
        try pool.write { db in
            for p in pts {
                try db.execute(sql: "INSERT OR REPLACE INTO smoothedPoint(t, lat, lon) VALUES (?,?,?)",
                               arguments: [p.t.timeIntervalSince1970, p.lat, p.lon])
            }
        }
    }

    /// Derived cache: replaced freely, never the stored points.
    /// Assumes points only ever arrive newer than the cache: any future backup merge/import must clear tripLine, or older points stay uncached.
    public func saveTripLines(_ lines: [TripLine], replacingFrom: Date) throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM tripLine WHERE end >= ?", arguments: [replacingFrom.timeIntervalSince1970])
            for l in lines { try Self.insert(db, l) }
        }
    }

    /// Replaces the cached lines touching `from...` the journey's end with its lines, all or none (stale ones in the gap before it go
    /// too); lines after it stay until their own journey is saved, so a rebuild never empties the map while it runs.
    /// A trip from the same start to the same end keeps its mark of being matched: matching reads its stored points, never its smoothed ones,
    /// and takes minutes for all trips where smoothing takes seconds. `repairRests`, the one that changes points, takes the mark away.
    public func replaceTripLines(with lines: [TripLine], from: Date) throws {
        guard let end = lines.last?.end else { return }
        try pool.write { db in
            var marks: [[Double]: String] = [:]
            for l in lines {
                let span = [l.start.timeIntervalSince1970, l.end.timeIntervalSince1970]
                marks[span] = try String.fetchOne(db, sql: "SELECT matched FROM tripLine WHERE start = ? AND end = ?",
                                                  arguments: [span[0], span[1]])
            }
            try db.execute(sql: "DELETE FROM tripLine WHERE end > ? AND start <= ?", arguments: [from.timeIntervalSince1970, end.timeIntervalSince1970])
            for l in lines { try Self.insert(db, l) }
            for (span, mark) in marks { try db.execute(sql: "UPDATE tripLine SET matched = ? WHERE start = ?", arguments: [mark, span[0]]) }
        }
    }

    /// Marks a cached line as matched to streets and rails by `version`; `complete`: with every street and route it needs.
    public func setMatched(tripStart: Date, version: String, complete: Bool) throws {
        try pool.write { db in
            try db.execute(sql: "UPDATE tripLine SET matched = ? WHERE start = ?", arguments: [version + (complete ? "+" : ""), tripStart.timeIntervalSince1970])
        }
    }

    /// Seen by this version, but not every street it needs is here: its old line stays until they are.
    public func keepLine(tripStart: Date, version: String) throws { try setMatched(tripStart: tripStart, version: version + "~", complete: false) }

    /// A cached line that still misses streets. `fresh`: this version never saw it. `restored`: it came from a backup without the street map,
    /// or an earlier version matched it completely, so its line is better than any made before all its streets are here; `done`: and it needs
    /// nothing but those streets.
    public struct Unmatched: Sendable, Equatable { public let start: Date, end: Date, fresh: Bool, restored: Bool, done: Bool }

    /// Cached lines not completely matched by `version`, newest first.
    public func unmatched(version: String) throws -> [Unmatched] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT start, end, matched FROM tripLine WHERE matched IS NOT ? ORDER BY start DESC", arguments: [version + "+"]).map { r in
                let m: String? = r["matched"]
                let waits = m?.hasSuffix("=") == true || m?.hasSuffix("~") == true
                return Unmatched(start: Date(timeIntervalSince1970: r["start"]), end: Date(timeIntervalSince1970: r["end"]),
                                 fresh: m != version && !waits, restored: waits || m?.hasSuffix("+") == true, done: m == version + "=")
            }
        }
    }

    /// Every cached line's start and end, in time order.
    public func tripSpans() throws -> [(start: Date, end: Date)] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT start, end FROM tripLine ORDER BY start").map {
                (Date(timeIntervalSince1970: $0["start"]), Date(timeIntervalSince1970: $0["end"]))
            }
        }
    }

    /// Drops the cached lines that start at or after `t` and are not in `kept`: pottering an earlier run saved while it was still open.
    public func deleteTripLines(from t: Date, except kept: Set<Date>) throws {
        try pool.write { db in
            for s in try Double.fetchAll(db, sql: "SELECT start FROM tripLine WHERE start >= ?", arguments: [t.timeIntervalSince1970])
            where !kept.contains(Date(timeIntervalSince1970: s)) {
                try db.execute(sql: "DELETE FROM tripLine WHERE start = ?", arguments: [s])
            }
        }
    }

    /// Deletes everything recorded in `from..<to` (local days the caller chose): points, smoothed points, trip lines and
    /// matching of trips overlapping it, visits, motion activity, day summaries and steps of those days. A place known only
    /// from deleted visits goes too. Coverage is marked for recounting. One transaction; returns the points deleted.
    @discardableResult
    public func deleteRecords(from: Date, to: Date, days: [String]) throws -> Int {
        let a = from.timeIntervalSince1970, b = to.timeIntervalSince1970
        return try pool.write { db in
            try db.execute(sql: "DELETE FROM point WHERE t >= ? AND t < ?", arguments: [a, b])
            let removed = db.changesCount
            try db.execute(sql: "DELETE FROM smoothedPoint WHERE t >= ? AND t < ?", arguments: [a, b])
            // Trips touching the range go whole, with their matching: no line may still show a deleted moment.
            let trips = try Double.fetchAll(db, sql: "SELECT start FROM tripLine WHERE start < ? AND end >= ?", arguments: [b, a])
            for t in trips {
                try db.execute(sql: "DELETE FROM tripLine WHERE start = ?", arguments: [t])
                for table in ["matchedStretch", "modeStretch", "segmentHit"] { try db.execute(sql: "DELETE FROM \(table) WHERE tripStart = ?", arguments: [t]) }
            }
            for table in ["matchedStretch", "modeStretch", "segmentHit"] {
                try db.execute(sql: "DELETE FROM \(table) WHERE tripStart >= ? AND tripStart < ?", arguments: [a, b])
            }
            try db.execute(sql: "DELETE FROM visit WHERE start < ? AND end >= ?", arguments: [b, a])
            try db.execute(sql: "DELETE FROM span WHERE start >= ?", arguments: [a])   // the next count works them out again from here
            try db.execute(sql: "UPDATE span SET end = ? WHERE end > ?", arguments: [a, a])
            try db.execute(sql: "DELETE FROM activity WHERE t >= ? AND t < ?", arguments: [a, b])
            // iOS keeps the last week's steps and hands them over again on every run: `saveSteps` leaves these days out.
            let recent = Days.key(Date().addingTimeInterval(-8 * 86_400), .current)
            let gone = try Self.deletedDays(db).union(days).filter { $0 >= recent }
            try db.execute(sql: "INSERT OR REPLACE INTO meta(key, value) VALUES ('deletedDays', ?)", arguments: [gone.sorted().joined(separator: ",")])
            for d in days {
                try db.execute(sql: "DELETE FROM day WHERE day = ?", arguments: [d])
                try db.execute(sql: "DELETE FROM night WHERE day = ?", arguments: [d])
                try db.execute(sql: "DELETE FROM daySteps WHERE day = ?", arguments: [d])
            }
            // A place with no visit left was learned only from deleted days; a pin made by hand stays.
            try db.execute(sql: "DELETE FROM placeCell WHERE placeId NOT IN (SELECT placeId FROM visit WHERE placeId IS NOT NULL UNION SELECT id FROM place WHERE kept = 1)")
            try db.execute(sql: "DELETE FROM place WHERE kept IS NOT 1 AND id NOT IN (SELECT placeId FROM visit WHERE placeId IS NOT NULL)")
            try db.execute(sql: "INSERT OR REPLACE INTO meta(key, value) VALUES ('coverageDirty', '1')")
            return removed
        }
    }

    private static func deletedDays(_ db: Database) throws -> Set<String> {
        Set((try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'deletedDays'") ?? "").split(separator: ",").map(String.init))
    }

    /// Drops the matching of trips that no longer have a line, because they were cut differently since: it still counted along in the
    /// walked distance. The days are counted again from the first of them.
    public func deleteLeftoverMatches() throws {
        try pool.write { db in
            let old = "tripStart NOT IN (SELECT start FROM tripLine)"
            let first = try Double.fetchOne(db, sql: "SELECT MIN(tripStart) FROM modeStretch WHERE \(old)")
            for table in ["matchedStretch", "modeStretch", "segmentHit"] { try db.execute(sql: "DELETE FROM \(table) WHERE \(old)") }
            guard let first else { return }
            let until = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'streetsUntil'").flatMap(Double.init) ?? .infinity
            try db.execute(sql: "INSERT OR REPLACE INTO meta(key, value) VALUES ('streetsUntil', ?)", arguments: [String(min(first, until))])
        }
    }

    /// Replaces one cached trip's line (same start), only when that trip is cached; never touches other trips.
    @discardableResult
    public func replaceTripLine(_ l: TripLine) throws -> Bool {
        try pool.write { db in
            guard try Row.fetchOne(db, sql: "SELECT 1 FROM tripLine WHERE start = ?", arguments: [l.start.timeIntervalSince1970]) != nil else { return false }
            try db.execute(sql: "UPDATE tripLine SET end = ?, minLat = ?, maxLat = ?, minLon = ?, maxLon = ?, distance = ?, coords = ?, topSpeed = ? WHERE start = ?",
                           arguments: [l.end.timeIntervalSince1970, l.minLat, l.maxLat, l.minLon, l.maxLon, l.distance, Self.encode(l.coords),
                                       l.topSpeed, l.start.timeIntervalSince1970])
            return true
        }
    }

    /// A ride cut in pieces by stops counts whole: a piece over 25 km/h, with more than walking or cycling in it, takes the top speed of one up to 5 min before or after it. The last
    /// hop of a train into the city stayed on the map as a slow trip while the rest of the ride was hidden.
    public func tripLines(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double, from: Date, to: Date) throws -> [TripLine] {
        try pool.read { db in
            TripLines.joined(try Row.fetchAll(db, sql: """
                SELECT *, CASE WHEN topSpeed >= 25 / 3.6 AND EXISTS (SELECT 1 FROM modeStretch m WHERE m.tripStart = tripLine.start AND m.mode NOT IN ('walk', 'run', 'bike')) THEN (SELECT MAX(n.topSpeed) FROM tripLine n
                    WHERE n.start BETWEEN tripLine.start - 86400 AND tripLine.end + 300 AND n.end >= tripLine.start - 300) END AS ride
                FROM tripLine WHERE maxLat >= ? AND minLat <= ? AND maxLon >= ? AND minLon <= ?
                AND end >= ? AND start <= ? ORDER BY start
                """, arguments: [minLat, maxLat, minLon, maxLon, from.timeIntervalSince1970, to.timeIntervalSince1970]).map { r in
                var l = Self.tripLine(r); l.topSpeed = r["ride"] ?? l.topSpeed; return l
            })
        }
    }

    public func saveDays(_ days: [DaySummary], from day: String) throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM day WHERE day >= ?", arguments: [day])
            for d in days {
                try db.execute(sql: "INSERT OR REPLACE INTO day(day, distance, movingTime, walked, points) VALUES (?,?,?,?,?)",
                               arguments: [d.day, d.distance, d.movingTime, d.walked, d.points])
            }
        }
    }

    public func days() throws -> [(summary: DaySummary, steps: Int?)] {
        try pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT day.*, daySteps.steps AS steps FROM day LEFT JOIN daySteps ON daySteps.day = day.day ORDER BY day.day DESC
                """).map { r in
                let steps: Int? = r["steps"]
                return (summary: DaySummary(day: r["day"], distance: r["distance"], movingTime: r["movingTime"], walked: r["walked"], points: r["points"]),
                        steps: steps)
            }
        }
    }

    /// Permanent: a later, partial pedometer query never lowers a stored value, and a NULL never replaces a number.
    public func saveSteps(_ s: [DaySteps]) throws {
        try pool.write { db in
            let gone = try Self.deletedDays(db)
            for x in s where !gone.contains(x.day) {
                try db.execute(sql: """
                    INSERT INTO daySteps(day, steps, distance, floorsUp) VALUES (?,?,?,?)
                    ON CONFLICT(day) DO UPDATE SET
                        steps = MAX(steps, excluded.steps),
                        distance = COALESCE(MAX(distance, excluded.distance), distance, excluded.distance),
                        floorsUp = COALESCE(MAX(floorsUp, excluded.floorsUp), floorsUp, excluded.floorsUp)
                    """, arguments: [x.day, x.steps, x.distance, x.floorsUp])
            }
        }
    }

    public func lifeStats() throws -> LifeStats {
        try pool.read { db in
            let a = try Row.fetchOne(db, sql: "SELECT SUM(distance) AS distance, SUM(walked) AS walked, COUNT(*) AS days, SUM(points) AS points FROM day")!
            let b = try Row.fetchOne(db, sql: "SELECT SUM(steps) AS steps, SUM(floorsUp) AS floorsUp, MIN(day) AS since FROM daySteps")!
            let distance: Double? = a["distance"], walked: Double? = a["walked"], points: Int? = a["points"]
            let steps: Int? = b["steps"], floorsUp: Int? = b["floorsUp"], since: String? = b["since"]
            return LifeStats(distance: distance ?? 0, walked: walked ?? 0, days: a["days"], points: points ?? 0,
                             steps: steps, floorsUp: floorsUp, stepsSince: since)
        }
    }

    /// Trips overlapping [from, to), found by the start primary key.
    // shortcut: a trip longer than a day before its card's day is missed in the drawing, upgrade if one exists
    public func tripLines(from: Date, to: Date) throws -> [TripLine] {
        try pool.read { db in
            TripLines.joined(try Row.fetchAll(db, sql: "SELECT * FROM tripLine WHERE start >= ? AND start < ? AND end >= ? ORDER BY start",
                             arguments: [from.timeIntervalSince1970 - 86400, to.timeIntervalSince1970, from.timeIntervalSince1970]).map(Self.tripLine))
        }
    }

    /// When the first and the last cached trip of a period began: the two ends of the colours by age, whatever part of the map is loaded.
    public func tripLinesSpan(from: Date, to: Date) throws -> ClosedRange<Date>? {
        try pool.read { db in
            guard let r = try Row.fetchOne(db, sql: "SELECT MIN(start) AS a, MAX(start) AS b FROM tripLine WHERE end >= ? AND start <= ?",
                                           arguments: [from.timeIntervalSince1970, to.timeIntervalSince1970]),
                  let a = r["a"] as Double?, let b = r["b"] as Double? else { return nil }
            return Date(timeIntervalSince1970: a)...Date(timeIntervalSince1970: b)
        }
    }

    /// The first cached trip's start.
    public func tripLinesSince() throws -> Date? {
        try pool.read { db in
            try Double.fetchOne(db, sql: "SELECT MIN(start) FROM tripLine").map { Date(timeIntervalSince1970: $0) }
        }
    }

    public func tripLinesUntil() throws -> Date? {
        try pool.read { db in
            try Double.fetchOne(db, sql: "SELECT MAX(end) FROM tripLine").map { Date(timeIntervalSince1970: $0) }
        }
    }

    private static func insert(_ db: Database, _ l: TripLine) throws {
        try db.execute(
            sql: "INSERT OR REPLACE INTO tripLine(start, end, minLat, maxLat, minLon, maxLon, distance, coords, topSpeed) VALUES (?,?,?,?,?,?,?,?,?)",
            arguments: [l.start.timeIntervalSince1970, l.end.timeIntervalSince1970, l.minLat, l.maxLat, l.minLon, l.maxLon,
                        l.distance, encode(l.coords), l.topSpeed])
    }

    private static func tripLine(_ r: Row) -> TripLine {
        TripLine(start: Date(timeIntervalSince1970: r["start"]), end: Date(timeIntervalSince1970: r["end"]),
                 minLat: r["minLat"], maxLat: r["maxLat"], minLon: r["minLon"], maxLon: r["maxLon"],
                 distance: r["distance"], coords: decode(r["coords"]), topSpeed: r["topSpeed"] ?? -1)
    }

    /// Little-endian Float64 triples (lat, lon, speed).
    private static func encode(_ coords: [(lat: Double, lon: Double, speed: Double)]) -> Data {
        pack(coords.flatMap { [$0.lat.bitPattern, $0.lon.bitPattern, $0.speed.bitPattern] })
    }

    private static func decode(_ d: Data) -> [(lat: Double, lon: Double, speed: Double)] {
        let vals = unpack(d).map { Double(bitPattern: $0) }
        return (0..<vals.count / 3).map { (vals[$0 * 3], vals[$0 * 3 + 1], vals[$0 * 3 + 2]) }
    }

    /// Whether two shapes are the same but for rounding: the servers send 7 decimals, a map file holds 6.
    private static func same(_ a: [(lat: Double, lon: Double)], _ b: [(lat: Double, lon: Double)]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0.lat - $1.lat) < 1.1e-6 && abs($0.lon - $1.lon) < 1.1e-6 }
    }

    /// Whether a trip's matching holds positions along this way (or route, as -id).
    private static func used(_ db: Database, _ id: Int64) throws -> Bool {
        try Row.fetchOne(db, sql: "SELECT 1 FROM matchedStretch WHERE wayId = ? UNION ALL SELECT 1 FROM segmentHit WHERE wayId = ? LIMIT 1", arguments: [id, id]) != nil
    }

    /// One transaction, tile row last: a crash never leaves a tile marked fetched without its ways. A way in two tiles is stored once.
    /// A stored way keeps its shape when a trip uses it (or when the new one is the same): trips hold positions along that shape.
    public func saveTile(_ tile: Tile, ways: [Way], stops: [Stop], version: Int) throws {
        try pool.write { db in
            var stored: [Int64: Way] = [:]
            for k in stride(from: 0, to: ways.count, by: 500) {
                let ids = ways[k..<min(k + 500, ways.count)].map(\.id)
                let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
                for r in try Row.fetchAll(db, sql: "SELECT * FROM way WHERE id IN (\(marks))", arguments: StatementArguments(ids)) {
                    let w = Self.way(r)
                    stored[w.id] = w
                }
            }
            for w in ways {
                if let old = stored[w.id], try (old.nodes == w.nodes && Self.same(old.coords, w.coords)) || Self.used(db, w.id) {
                    try db.execute(sql: "UPDATE way SET kind = ?, name = ?, countable = ? WHERE id = ?", arguments: [w.kind.rawValue, w.name, w.countable, w.id])
                    continue
                }
                var row: StatementArguments = [w.id, w.kind.rawValue, w.name, w.oneway, Self.pack(w.nodes.map { UInt64(bitPattern: $0) })]
                row += [Self.pack(w.coords.flatMap { [$0.lat.bitPattern, $0.lon.bitPattern] })]
                row += [w.coords.map(\.lat).min(), w.coords.map(\.lat).max(), w.coords.map(\.lon).min(), w.coords.map(\.lon).max()]
                row += [w.countable]
                try db.execute(sql: "INSERT OR REPLACE INTO way(id, kind, name, oneway, nodes, coords, minLat, maxLat, minLon, maxLon, countable) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                               arguments: row)
            }
            for s in stops {
                try db.execute(sql: "INSERT OR REPLACE INTO stop(id, kind, lat, lon) VALUES (?,?,?,?)",
                               arguments: [s.id, s.kind.rawValue, s.lat, s.lon])
            }
            var tileRow: StatementArguments = [tile.x, tile.y, Date().timeIntervalSince1970]
            tileRow += [version]
            try db.execute(sql: "INSERT OR REPLACE INTO tile(x, y, fetchedAt, version) VALUES (?,?,?,?)", arguments: tileRow)
        }
    }

    /// True only when the stored tile is at least that version; a tile from before v7 has none and is stale.
    public func hasTile(_ tile: Tile, version: Int) throws -> Bool {
        try pool.read { db in
            try Row.fetchOne(db, sql: "SELECT 1 FROM tile WHERE x = ? AND y = ? AND version >= ?", arguments: [tile.x, tile.y, version]) != nil
        }
    }

    public func stops(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) throws -> [Stop] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM stop WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ? ORDER BY id",
                             arguments: [minLat, maxLat, minLon, maxLon]).compactMap { r in
                StopKind(rawValue: r["kind"]).map { Stop(id: r["id"], kind: $0, lat: r["lat"], lon: r["lon"]) }
            }
        }
    }

    /// Permanent, like points: CoreMotion keeps only 7 days.
    public func saveActivities(_ a: [(t: Date, activity: Activity)]) throws {
        try pool.write { db in
            for x in a {
                try db.execute(sql: "INSERT OR REPLACE INTO activity(t, kind) VALUES (?,?)", arguments: [x.t.timeIntervalSince1970, x.activity.rawValue])
            }
        }
    }

    /// The rows in range plus the latest one before it, so the first point has a state.
    public func activities(from: Date, to: Date) throws -> [(t: Date, activity: Activity)] {
        try pool.read { db in
            let f = from.timeIntervalSince1970
            let before = try Double.fetchOne(db, sql: "SELECT MAX(t) FROM activity WHERE t < ?", arguments: [f]) ?? f
            return try Row.fetchAll(db, sql: "SELECT t, kind FROM activity WHERE t >= ? AND t <= ? ORDER BY t",
                                    arguments: [before, to.timeIntervalSince1970]).map {
                (t: Date(timeIntervalSince1970: $0["t"]), activity: Activity(rawValue: $0["kind"]) ?? .unknown)
            }
        }
    }

    /// Ways whose bounding box overlaps the box.
    public func ways(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) throws -> [Way] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM way WHERE maxLat >= ? AND minLat <= ? AND maxLon >= ? AND minLon <= ? ORDER BY id",
                             arguments: [minLat, maxLat, minLon, maxLon]).map(Self.way)
        }
    }

    /// How many streets and paths have their box within this one. Few ways are 2 km long: missing one does not matter, reading a tenth of
    /// the table does (3 ms).
    public func streetCount(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) throws -> Int {
        try pool.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM way WHERE minLat BETWEEN ? AND ? AND maxLat >= ? AND maxLon >= ? AND minLon <= ? AND kind IN ('road', 'foot', 'cycle')
                """, arguments: [minLat - 0.02, maxLat, minLat, minLon, maxLon]) ?? 0
        }
    }

    /// Ways by id, in id order; ids are bound 500 at a time, under SQLite's argument limit. A negative id is a public-transport route (-relation id), returned as its track, so a ride snapped to its
    /// line is drawn wherever matched stretches are.
    public func ways(ids: [Int64]) throws -> [Way] {
        let routes = try self.routes(ids: ids.filter { $0 < 0 }.map { -$0 }).map { r in
            Way(id: -r.id, kind: r.mode == .tram ? .tram : r.mode == .boat ? .ferry : r.mode == .bus ? .road : .rail, name: nil, oneway: true,
                nodes: r.path.indices.map { Int64($0) }, coords: r.path, countable: false)
        }
        let positive = ids.filter { $0 > 0 }
        return try routes + pool.read { db in
            var out: [Way] = []
            for k in stride(from: 0, to: positive.count, by: 500) {
                let chunk = Array(positive[k..<min(k + 500, positive.count)])
                let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                out += try Row.fetchAll(db, sql: "SELECT * FROM way WHERE id IN (\(marks))", arguments: StatementArguments(chunk)).map(Self.way)
            }
            return out.sorted { $0.id < $1.id }
        }
    }

    private static func way(_ r: Row) -> Way {
        let ll = unpack(r["coords"]).map { Double(bitPattern: $0) }
        return Way(id: r["id"], kind: WayKind(rawValue: r["kind"]) ?? .road, name: r["name"], oneway: r["oneway"],
                   nodes: unpack(r["nodes"]).map { Int64(bitPattern: $0) },
                   coords: (0..<ll.count / 2).map { (ll[$0 * 2], ll[$0 * 2 + 1]) },
                   countable: (r["countable"] as Bool?) ?? false)
    }

    /// Derived cache: replaces that trip's matches, modes and segment hits in one transaction.
    public func saveMatches(tripStart: Date, _ stretches: [MatchedStretch], modes: [ModeStretch], hits: Set<SegmentHit> = []) throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM segmentHit WHERE tripStart = ?", arguments: [tripStart.timeIntervalSince1970])
            for h in hits {
                let row: StatementArguments = [tripStart.timeIntervalSince1970, h.wayId, h.seg, h.bike]
                try db.execute(sql: "INSERT INTO segmentHit(tripStart, wayId, seg, bike) VALUES (?,?,?,?)", arguments: row)
            }
            try db.execute(sql: "DELETE FROM matchedStretch WHERE tripStart = ?", arguments: [tripStart.timeIntervalSince1970])
            try db.execute(sql: "DELETE FROM modeStretch WHERE tripStart = ?", arguments: [tripStart.timeIntervalSince1970])
            for m in modes {
                var row: StatementArguments = [tripStart.timeIntervalSince1970, m.seq, m.mode.rawValue, m.confidence]
                row += [m.start.timeIntervalSince1970, m.end.timeIntervalSince1970]
                try db.execute(sql: "INSERT INTO modeStretch(tripStart, seq, mode, confidence, start, end) VALUES (?,?,?,?,?,?)", arguments: row)
            }
            // Numbered here, in time order: a transit stretch joins the matcher's own with seq 0, and a repeated key made every
            // later matching run fail (seen from 19 Nov 2026 on). Readers order by seq, so time order is kept; short connecting ways
            // share their start with the stretch after them, so equal starts keep the matcher's order.
            for (seq, m) in stretches.sorted(by: { ($0.start, $0.seq) < ($1.start, $1.seq) }).enumerated() {
                var row: StatementArguments = [tripStart.timeIntervalSince1970, seq, m.wayId, m.fromM, m.toM]
                row += [m.confidence, m.start.timeIntervalSince1970, m.end.timeIntervalSince1970]
                try db.execute(sql: "INSERT INTO matchedStretch(tripStart, seq, wayId, fromM, toM, confidence, start, end) VALUES (?,?,?,?,?,?,?,?)",
                               arguments: row)
            }
        }
    }

    /// A full re-match starts from none: hits of re-cut trips would otherwise stay under their old start.
    public func clearSegmentHits() throws {
        try pool.write { db in try db.execute(sql: "DELETE FROM segmentHit") }
    }

    /// Hits with the start of the trip that made them, oldest first.
    public func segmentHitsDated() throws -> [(hit: SegmentHit, tripStart: Date)] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT tripStart, wayId, seg, bike FROM segmentHit ORDER BY tripStart").map {
                (SegmentHit(wayId: $0["wayId"], seg: $0["seg"], bike: $0["bike"]), Date(timeIntervalSince1970: $0["tripStart"]))
            }
        }
    }

    /// Replaces the progress per area and the street covered dates for one counting rule (with or without cycling).
    public func saveProgress(_ areas: [AreaProgress], covered: [String: Date], bike: Bool) throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM areaProgress WHERE bike = ?", arguments: [bike])
            try db.execute(sql: "DELETE FROM streetCovered WHERE bike = ?", arguments: [bike])
            for a in areas {
                try db.execute(sql: "INSERT INTO areaProgress(areaId, bike, covered, total) VALUES (?,?,?,?)", arguments: [a.areaId, bike, a.covered, a.total])
            }
            for (k, t) in covered {
                try db.execute(sql: "INSERT INTO streetCovered(key, bike, at) VALUES (?,?,?)", arguments: [k, bike, t.timeIntervalSince1970])
            }
        }
    }

    public func areaProgress(bike: Bool) throws -> [AreaProgress] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM areaProgress WHERE bike = ? ORDER BY areaId", arguments: [bike]).map {
                AreaProgress(areaId: $0["areaId"], covered: $0["covered"], total: $0["total"])
            }
        }
    }

    /// Streets that became walked during trips starting in `from..<to`.
    public func newStreets(from: Date, to: Date, bike: Bool) throws -> Int {
        try pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM streetCovered WHERE bike = ? AND at >= ? AND at < ?",
                             arguments: [bike, from.timeIntervalSince1970, to.timeIntervalSince1970]) ?? 0
        }
    }

    /// Name and level of every stored area, for labelling progress.
    public func areaNames() throws -> [Int64: (name: String, level: Int)] {
        try pool.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT id, name, level FROM area").map { r -> (Int64, (name: String, level: Int)) in
                (r["id"], (r["name"], r["level"]))
            })
        }
    }

    /// The areas touching a box, without reading their shapes.
    public func areaNames(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) throws -> [AreaName] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT id, level, name, minLat, maxLat, minLon, maxLon FROM area WHERE maxLat >= ? AND minLat <= ? AND maxLon >= ? AND minLon <= ? ORDER BY id",
                             arguments: [minLat, maxLat, minLon, maxLon]).map {
                AreaName(id: $0["id"], level: $0["level"], name: $0["name"], minLat: $0["minLat"], maxLat: $0["maxLat"], minLon: $0["minLon"], maxLon: $0["maxLon"])
            }
        }
    }

    /// Hands over every way that counts for Streets walked, about `size` at a time, all ways of one name together, so each street is whole:
    /// a million at once would take over 500 MB (measured).
    public func countableWays(batch size: Int = 20_000, _ body: ([Way]) throws -> Void) throws {
        let batches = try pool.read { db in
            var out: [[Int64]] = [[]], last: String?
            let rows = try Row.fetchCursor(db, sql: "SELECT id, name FROM way WHERE countable = 1 ORDER BY name, id")
            while let r = try rows.next() {
                let name: String? = r["name"]
                if out[out.count - 1].count >= size, name == nil || name != last { out.append([]) }
                out[out.count - 1].append(r["id"])
                last = name
            }
            return out
        }
        for ids in batches where !ids.isEmpty { try body(ways(ids: ids)) }
    }

    /// Whether any trip touches the box.
    public func hasTrips(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) throws -> Bool {
        try pool.read { db in
            try Row.fetchOne(db, sql: "SELECT 1 FROM tripLine WHERE maxLat >= ? AND minLat <= ? AND maxLon >= ? AND minLon <= ? LIMIT 1",
                             arguments: [minLat, maxLat, minLon, maxLon]) != nil
        }
    }

    /// A map file arrived: rides once answered "no route" may ask again, all rides are linked again, and the pause for busy servers ends.
    public func mapArrived() throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM meta WHERE key LIKE 'ride %' OR key IN ('streetsRetryAt', 'streetsBackoff')")
            try db.execute(sql: "INSERT OR REPLACE INTO meta(key, value) VALUES ('linkFrom', '0')")
        }
    }

    /// The tally "onFoot withBike total".
    public func saveCoverage(_ r: CoverageResult) throws { try setMeta("streetsWalked", "\(r.onFoot) \(r.withBike) \(r.total)") }

    public func streetsWalked(bike: Bool) throws -> (covered: Int, total: Int)? {
        guard let m = try meta("streetsWalked") else { return nil }
        let n = m.split(separator: " ").compactMap { Int($0) }
        return n.count == 3 ? (bike ? n[1] : n[0], n[2]) : nil
    }

    public func modes(tripStart: Date) throws -> [ModeStretch] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM modeStretch WHERE tripStart = ? ORDER BY seq",
                             arguments: [tripStart.timeIntervalSince1970]).compactMap { r in
                TravelMode(rawValue: r["mode"]).map { ModeStretch(seq: r["seq"], mode: $0, confidence: r["confidence"],
                                                       start: Date(timeIntervalSince1970: r["start"]), end: Date(timeIntervalSince1970: r["end"])) }
            }
        }
    }

    /// Modes of every trip starting in the range, by trip start.
    public func modes(from: Date, to: Date) throws -> [Date: [ModeStretch]] {
        try pool.read { db in
            var out: [Date: [ModeStretch]] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT * FROM modeStretch WHERE tripStart >= ? AND tripStart <= ? ORDER BY tripStart, seq",
                                      arguments: [from.timeIntervalSince1970, to.timeIntervalSince1970]) {
                guard let m = TravelMode(rawValue: r["mode"]) else { continue }
                out[Date(timeIntervalSince1970: r["tripStart"]), default: []].append(
                    ModeStretch(seq: r["seq"], mode: m, confidence: r["confidence"],
                                start: Date(timeIntervalSince1970: r["start"]), end: Date(timeIntervalSince1970: r["end"])))
            }
            return out
        }
    }

    public func matches(tripStart: Date) throws -> [MatchedStretch] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM matchedStretch WHERE tripStart = ? ORDER BY seq",
                             arguments: [tripStart.timeIntervalSince1970]).map {
                MatchedStretch(seq: $0["seq"], wayId: $0["wayId"], fromM: $0["fromM"], toM: $0["toM"], confidence: $0["confidence"],
                               start: Date(timeIntervalSince1970: $0["start"]), end: Date(timeIntervalSince1970: $0["end"]))
            }
        }
    }

    /// Borders found for a tile; the tile is then marked so its borders are not asked for again.
    public func saveAreas(_ areas: [Area], tile: Tile? = nil) throws {
        try pool.write { db in
            for a in areas {
                let b = a.bounds
                var row: StatementArguments = [a.id, a.level, a.name, b.minLat, b.maxLat, b.minLon, b.maxLon]
                row += [Self.packRings(a.rings), Self.packRings(a.holes)]
                try db.execute(sql: "INSERT OR REPLACE INTO area(id, level, name, minLat, maxLat, minLon, maxLon, rings, holes) VALUES (?,?,?,?,?,?,?,?,?)",
                               arguments: row)
            }
            if let tile { try db.execute(sql: "INSERT OR REPLACE INTO areaTile(x, y) VALUES (?, ?)", arguments: [tile.x, tile.y]) }
        }
    }

    /// Tiles with streets whose borders were never fetched.
    public func tilesWithoutAreas() throws -> [Tile] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT x, y FROM tile EXCEPT SELECT x, y FROM areaTile").map { Tile(x: $0["x"], y: $0["y"]) }
        }
    }

    /// The level and name of those of these areas that already have a stored shape.
    public func storedAreas(_ ids: [Int64]) throws -> [Int64: AreaLabel] {
        guard !ids.isEmpty else { return [:] }
        return try pool.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT id, level, name FROM area WHERE id IN (\(ids.map { _ in "?" }.joined(separator: ",")))",
                                                              arguments: StatementArguments(ids)).map { ($0["id"], AreaLabel(level: $0["level"], name: $0["name"])) })
        }
    }

    public func areas(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) throws -> [Area] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM area WHERE maxLat >= ? AND minLat <= ? AND maxLon >= ? AND minLon <= ? ORDER BY id",
                             arguments: [minLat, maxLat, minLon, maxLon]).map { r in
                Area(id: r["id"], level: r["level"], name: r["name"], rings: Self.unpackRings(r["rings"]), holes: Self.unpackRings(r["holes"]))
            }
        }
    }

    /// One area with its shape.
    public func centre(of id: Int64) throws -> (lat: Double, lon: Double)? {   // of a city, for its name: `CityCentre`
        guard let city = try area(id: id) else { return nil }
        let b = city.bounds
        let weights: [Tile: Double] = try pool.read { db in
            var out: [Tile: Double] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT x, y FROM tile") { out[Tile(x: r["x"], y: r["y"])] = 0 }
            let rows = try Row.fetchCursor(db, sql: "SELECT minLat, minLon FROM way WHERE maxLat >= ? AND minLat <= ? AND maxLon >= ? AND minLon <= ? AND name IS NOT NULL",
                                           arguments: [b.minLat, b.maxLat, b.minLon, b.maxLon])
            while let r = try rows.next() { let t = Tile(lat: r["minLat"], lon: r["minLon"]); if let n = out[t] { out[t] = n + 1 } }
            return out
        }
        return CityCentre.find(city, weights: weights) { t in
            let b = t.bounds
            return (try? ways(minLat: b.minLat, maxLat: b.maxLat, minLon: b.minLon, maxLon: b.maxLon)) ?? []
        }
    }

    public func area(id: Int64) throws -> Area? {
        try pool.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM area WHERE id = ?", arguments: [id]).map { r in
                Area(id: r["id"], level: r["level"], name: r["name"], rings: Self.unpackRings(r["rings"]), holes: Self.unpackRings(r["holes"]))
            }
        }
    }

    /// The routes of a ride, asked for by its two ends.
    /// A stored route a ride uses keeps its track, as `saveTile` does for ways.
    public func saveRoutes(_ routes: [Route]) throws {
        try pool.write { db in
            for r in routes {
                if let old = try Row.fetchOne(db, sql: "SELECT * FROM route WHERE id = ?", arguments: [r.id]).flatMap(Self.route),
                   try Self.same(old.path, r.path) || Self.used(db, -r.id) { continue }
                let lats = r.path.map(\.lat), lons = r.path.map(\.lon)
                var row: StatementArguments = [r.id, r.mode.rawValue, lats.min(), lats.max(), lons.min(), lons.max()]
                row += [Self.pack(r.stops.flatMap { [UInt64(bitPattern: $0.id), $0.lat.bitPattern, $0.lon.bitPattern] }), Self.packRings([r.path])]
                try db.execute(sql: "INSERT OR REPLACE INTO route(id, mode, minLat, maxLat, minLon, maxLon, stops, path) VALUES (?,?,?,?,?,?,?,?)", arguments: row)
            }
        }
    }

    public func routes(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) throws -> [Route] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM route WHERE maxLat >= ? AND minLat <= ? AND maxLon >= ? AND minLon <= ? ORDER BY id",
                             arguments: [minLat, maxLat, minLon, maxLon]).compactMap(Self.route)
        }
    }

    public func routes(ids: [Int64]) throws -> [Route] {
        guard !ids.isEmpty else { return [] }
        return try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM route WHERE id IN (\(ids.map { _ in "?" }.joined(separator: ",")))",
                             arguments: StatementArguments(ids)).compactMap(Self.route)
        }
    }

    private static func route(_ r: Row) -> Route? {
        guard let mode = TravelMode(rawValue: r["mode"]) else { return nil }
        let w = unpack(r["stops"])
        let stops = stride(from: 0, to: w.count - 2, by: 3).map { Route.Stop(id: Int64(bitPattern: w[$0]), lat: Double(bitPattern: w[$0 + 1]), lon: Double(bitPattern: w[$0 + 2])) }
        return Route(id: r["id"], mode: mode, stops: stops, path: unpackRings(r["path"]).first ?? [])
    }

    /// Rings as words: per ring its point count, then lat and lon bit patterns.
    private static func packRings(_ rings: [[(lat: Double, lon: Double)]]) -> Data {
        pack(rings.flatMap { r in [UInt64(r.count)] + r.flatMap { [$0.lat.bitPattern, $0.lon.bitPattern] } })
    }

    private static func unpackRings(_ d: Data) -> [[(lat: Double, lon: Double)]] {
        let w = unpack(d)
        var out: [[(lat: Double, lon: Double)]] = [], i = 0
        while i < w.count {
            let n = Int(w[i]); i += 1
            guard i + 2 * n <= w.count else { break }
            out.append((0..<n).map { k in (Double(bitPattern: w[i + 2 * k]), Double(bitPattern: w[i + 2 * k + 1])) })
            i += 2 * n
        }
        return out
    }

    /// Little-endian 64-bit words (Float64 bit patterns or Int64 node ids).
    private static func pack(_ words: [UInt64]) -> Data {
        var d = Data(capacity: words.count * 8)
        for w in words { withUnsafeBytes(of: w.littleEndian) { d.append(contentsOf: $0) } }
        return d
    }

    private static func unpack(_ d: Data) -> [UInt64] {
        (0..<d.count / 8).map { i in UInt64(littleEndian: d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self) }) }
    }

    public func places() throws -> [Place] {
        try pool.read { db in
            var cells: [Int64: [Row]] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT * FROM placeCell") { cells[r["placeId"], default: []].append(r) }
            return try Row.fetchAll(db, sql: "SELECT * FROM place ORDER BY id").map { r in
                let id: Int64 = r["id"]
                var weight: [PlaceCell: Double] = [:], recent: [PlaceCell: Double] = [:]
                for c in cells[id] ?? [] {
                    let cell = PlaceCell(x: c["x"], y: c["y"])
                    if let w: Double = c["weight"] { weight[cell] = w }
                    if let w: Double = c["recent"] { recent[cell] = w }
                }
                func list<T: LosslessStringConvertible>(_ column: String) -> [T] {
                    (r[column] as String? ?? "").split(separator: ",").compactMap { T(String($0)) }
                }
                var place = Place(id: id, name: r["name"], cells: weight, recent: recent, visitDays: Set(list("visitDays") as [Int]),
                                  updatedAt: Date(timeIntervalSince1970: r["updatedAt"]), lastVisit: Date(timeIntervalSince1970: r["lastVisit"]),
                                  totalSeconds: r["totalSeconds"], visits: r["visits"], isCandidate: r["isCandidate"],
                                  realDays: Set(list("realDays") as [Int]))
                place.recentDurations = list("recentDurations")
                place.kept = r["kept"]
                return place
            }
        }
    }

    /// One transaction. `removing` = ids merged away (their cells already live in the survivor).
    public func savePlaces(_ places: [Place], removing ids: [Int64]) throws {
        try pool.write { db in try Self.writePlaces(db, places, removing: ids) }
    }

    public func saveVisits(_ visits: [Visit]) throws {
        try pool.write { db in try Self.writeVisits(db, visits) }
    }

    /// Places, merged-away ids, visits and the learning cursor in one transaction, so a crash can never count a visit twice.
    public func saveLearned(places: [Place], removing ids: [Int64], visits: [Visit], meta key: String, _ value: String) throws {
        try pool.write { db in
            try Self.writePlaces(db, places, removing: ids)
            try Self.writeVisits(db, visits)
            try db.execute(sql: "INSERT OR REPLACE INTO meta(key, value) VALUES (?,?)", arguments: [key, value])
        }
    }

    /// Built step by step: one 12-value literal is too much for the type checker.
    private static func placeRow(_ p: Place, _ pin: (lat: Double, lon: Double)?) -> StatementArguments {
        func list(_ xs: [some LosslessStringConvertible]) -> String { xs.map(String.init).joined(separator: ",") }
        var row: StatementArguments = [p.id, p.name, p.updatedAt.timeIntervalSince1970, p.totalSeconds, p.visits, p.isCandidate]
        row += [pin?.lat, pin?.lon, list(p.visitDays.sorted()), p.lastVisit.timeIntervalSince1970]
        row += [list(p.realDays.sorted()), list(p.recentDurations)]
        return row
    }

    private static func writePlaces(_ db: Database, _ places: [Place], removing ids: [Int64]) throws {
        var names = Set<String>(), kept = false   // of the places merged away: they go on in the survivor
        for id in ids {
            if let r = try Row.fetchOne(db, sql: "SELECT name, kept FROM place WHERE id = ?", arguments: [id]) {
                if let n: String = r["name"] { names.insert(n) }
                if (r["kept"] as Bool?) == true { kept = true }
            }
            try db.execute(sql: "DELETE FROM placeCell WHERE placeId = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM place WHERE id = ?", arguments: [id])
        }
        for p in places {
            let pin = p.pin   // cache only: loading recomputes it
            // The stored name always wins (set, changed or cleared): the owner may rename while a run holds an older copy.
            try db.execute(sql: """
                INSERT INTO place(id, name, updatedAt, totalSeconds, visits, isCandidate, pinLat, pinLon, visitDays, lastVisit,
                                  realDays, recentDurations)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET updatedAt = excluded.updatedAt,
                    totalSeconds = excluded.totalSeconds, visits = excluded.visits, isCandidate = excluded.isCandidate,
                    pinLat = excluded.pinLat, pinLon = excluded.pinLon, visitDays = excluded.visitDays, lastVisit = excluded.lastVisit,
                    realDays = excluded.realDays, recentDurations = excluded.recentDurations
                """, arguments: Self.placeRow(p, pin))
            if let n = p.name, names.contains(n) { try db.execute(sql: "UPDATE place SET name = ? WHERE id = ? AND name IS NULL", arguments: [n, p.id]) }
            if kept, p.kept == true { try db.execute(sql: "UPDATE place SET kept = 1 WHERE id = ?", arguments: [p.id]) }
            try db.execute(sql: "DELETE FROM placeCell WHERE placeId = ?", arguments: [p.id])
            for c in Set(p.cells.keys).union(p.recent.keys) {
                try db.execute(sql: "INSERT INTO placeCell(placeId, x, y, weight, recent) VALUES (?,?,?,?,?)",
                               arguments: [p.id, c.x, c.y, p.cells[c], p.recent[c]])
            }
        }
    }

    private static func writeVisits(_ db: Database, _ visits: [Visit]) throws {
        for v in visits {
            try db.execute(sql: "INSERT OR REPLACE INTO visit(start, end, placeId) VALUES (?,?,?)",
                           arguments: [v.start.timeIntervalSince1970, v.end.timeIntervalSince1970, v.placeId])
        }
    }

    /// Visits overlapping the range.
    public func visits(from: Date, to: Date) throws -> [Visit] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM visit WHERE end >= ? AND start <= ? ORDER BY start",
                             arguments: [from.timeIntervalSince1970, to.timeIntervalSince1970]).map {
                Visit(start: Date(timeIntervalSince1970: $0["start"]), end: Date(timeIntervalSince1970: $0["end"]), placeId: $0["placeId"])
            }
        }
    }

    /// Corrects the stored rests GPS contradicts (`RestCheck`), once, and again after a restore. If there were any, every place and visit
    /// is learned again from the corrected points; names wait in `placeNames` for `PlaceService`. The raw position of a moved rest stays.
    public func repairRests() throws -> (moved: Int, removed: Int)? {
        guard try meta("restsChecked") != "1" else { return nil }
        let check = try pool.read { db in
            var c = RestCheck()
            let rows = try Row.fetchCursor(db, sql: "SELECT * FROM point ORDER BY t")
            while let r = try rows.next() { c.add(Self.point(r), key: r["t"]) }
            return c
        }
        try pool.write { db in
            for m in check.moved { try db.execute(sql: "UPDATE point SET lat = ?, lon = ? WHERE t = ?", arguments: [m.lat, m.lon, m.key]) }
            for t in check.removed { try db.execute(sql: "DELETE FROM point WHERE t = ? AND kind = 'still'", arguments: [t]) }
            // Trips near a corrected rest go on the streets again; a ride looks for its platform up to half an hour around it (`Transit.anchored`).
            for t in check.moved.map(\.key) + check.removed {
                try db.execute(sql: "UPDATE tripLine SET matched = NULL WHERE start <= ? AND end >= ?", arguments: [t + 1800, t - 1800])
            }
            if !check.moved.isEmpty || !check.removed.isEmpty {
                // Names still waiting since an earlier correction keep waiting.
                let waiting = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'placeNames'")
                    .flatMap { try? JSONDecoder().decode([PlaceName].self, from: Data($0.utf8)) } ?? []
                let names = try waiting + Row.fetchAll(db, sql: "SELECT name, pinLat, pinLon, kept FROM place WHERE (name IS NOT NULL OR kept IS NOT NULL) AND pinLat IS NOT NULL")
                    .map { PlaceName(name: $0["name"], lat: $0["pinLat"], lon: $0["pinLon"], kept: $0["kept"]) }
                if !names.isEmpty { try Self.writeNames(db, names) }
                for table in ["placeCell", "place", "visit"] { try db.execute(sql: "DELETE FROM \(table)") }
                try db.execute(sql: "DELETE FROM meta WHERE key IN ('placesProcessedUntil', 'smoothingVersion', 'daysVersion')")
            }
            try db.execute(sql: "INSERT OR REPLACE INTO meta(key, value) VALUES ('restsChecked', '1')")
        }
        return (check.moved.count, check.removed.count)
    }

    /// A name or pin set by hand, waiting for its place to be learned again.
    private struct PlaceName: Codable { var name: String?, lat: Double, lon: Double, kept: Bool? }

    private static func writeNames(_ db: Database, _ names: [PlaceName]) throws {
        try db.execute(sql: "INSERT OR REPLACE INTO meta(key, value) VALUES ('placeNames', ?)",
                       arguments: [String(decoding: JSONEncoder().encode(names), as: UTF8.self)])
    }

    /// Gives waiting names to the nameless place within 100 m of where they were; a name without such a place keeps waiting.
    public func returnNames() throws {
        guard let text = try meta("placeNames"), let names = try? JSONDecoder().decode([PlaceName].self, from: Data(text.utf8)) else { return }
        try pool.write { db in
            var waiting: [PlaceName] = []
            for n in names {
                let near = try Row.fetchAll(db, sql: "SELECT id, pinLat, pinLon FROM place WHERE name IS NULL AND kept IS NULL AND pinLat IS NOT NULL")
                    .map { (id: $0["id"] as Int64, d: Geo.distance($0["pinLat"], $0["pinLon"], n.lat, n.lon)) }.min { $0.d < $1.d }
                if let near, near.d <= 100 { try db.execute(sql: "UPDATE place SET name = ?, kept = ? WHERE id = ?", arguments: [n.name, n.kept, near.id]) } else { waiting.append(n) }
            }
            if waiting.isEmpty { try db.execute(sql: "DELETE FROM meta WHERE key = 'placeNames'") } else { try Self.writeNames(db, waiting) }
        }
    }

    public func renamePlace(_ id: Int64, to name: String?) throws {
        try pool.write { db in try db.execute(sql: "UPDATE place SET name = ? WHERE id = ?", arguments: [name, id]) }
    }

    public func meta(_ key: String) throws -> String? {
        try pool.read { db in try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = ?", arguments: [key]) }
    }

    /// Moves a time cursor (seconds since 1970) back to `t` when it is past it, so late-arriving points get processed.
    public func rewindMeta(_ key: String, to t: Date) throws {
        try pool.write { db in
            try db.execute(sql: "UPDATE meta SET value = ? WHERE key = ? AND CAST(value AS REAL) > ?",
                           arguments: [String(t.timeIntervalSince1970), key, t.timeIntervalSince1970])
        }
    }

    /// A consistent copy of the whole diary at `url` (which must not exist yet), read through a reader connection so
    /// recording's writes are never blocked while it runs.
    public func backup(to url: URL) throws { try copy(to: url, slim: false) }

    /// Returns how many points the copy holds.
    @discardableResult private func copy(to url: URL, slim: Bool) throws -> Int {
        let copy = try DatabaseQueue(path: url.path)
        try pool.backup(to: copy)
        let points = try copy.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA journal_mode = DELETE")   // everything in this one file
            for t in Self.rebuiltTables { try db.execute(sql: "DELETE FROM \"\(t)\"") }
            let points = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM point") ?? 0
            if slim { try db.inTransaction { try Slim.pack(db); return .commit } }
            try db.execute(sql: "VACUUM")
            return points
        }
        try copy.close()
        return points
    }

    /// The same copy made small (`Slim`) and packed, for the file the owner keeps; `backupSummary` unpacks it.
    public func packedBackup(to url: URL) throws {
        let plain = url.appendingPathExtension("plain")
        try? FileManager.default.removeItem(at: plain)
        defer { try? FileManager.default.removeItem(at: plain) }
        let points = try copy(to: plain, slim: true)
        try Packed.pack(plain, to: url)
        // A backup that can't be restored is worse than none: it is opened again and its points counted before it counts as made.
        let check = url.appendingPathExtension("check")
        try? FileManager.default.removeItem(at: check)
        defer { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: check.path + end) } }
        try FileManager.default.copyItem(at: url, to: check)
        guard try Self.backupSummary(at: check.path).points == points else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Unpacks the file and opens it with `Diary(path:)`, so it MIGRATES THE FILE IN PLACE: callers pass a private copy, never the picked file.
    /// Throws when the file is not a diary, or `DiaryError.newerBackup` when a newer app version wrote it.
    public static func backupSummary(at path: String) throws -> BackupSummary {
        try Packed.unpack(URL(fileURLWithPath: path))
        try refuseNewer(path)
        try DatabaseQueue(path: path).write { try Slim.unpack($0) }
        let backup = try Diary(path: path)
        return try backup.pool.read { db in
            let r = try Row.fetchOne(db, sql: "SELECT COUNT(*) AS n, MIN(t) AS first, MAX(t) AS last FROM point")!
            let first: Double? = r["first"], last: Double? = r["last"]
            return BackupSummary(points: r["n"], first: first.map(Date.init(timeIntervalSince1970:)),
                                 last: last.map(Date.init(timeIntervalSince1970:)))
        }
    }

    /// A newer app version's file may hold rows this version would misread: refused before anything opens or copies it.
    private static func refuseNewer(_ path: String) throws {
        if try DatabaseQueue(path: path).read({ try migrator().hasBeenSuperseded($0) }) { throw DiaryError.newerBackup }
    }

    /// Every table `merge` handles; `event` is never imported and `meta` is handled apart.
    public static let mergedTables = ["point", "activity", "way", "tile", "stop", "route", "daySteps", "place", "placeCell", "visit",
                                      "smoothedPoint", "tripLine", "matchedStretch", "modeStretch", "segmentHit", "day", "span", "zone", "night"]

    /// Downloaded or counted again after a restore, never merged, so a backup leaves them out: they were a quarter of its size.
    public static let rebuiltTables = ["area", "areaTile", "areaProgress", "streetCovered", "routeTile", "coveredWay"]

    /// Merges a backup that `backupSummary` already migrated, in one transaction: nothing here is deleted or overwritten
    /// (the current row wins on the same key), except the cache versions, which are cleared so the caches rebuild.
    public func merge(backupAt path: String) throws -> MergeResult {
        try Self.refuseNewer(path)   // checked here too: callers are not trusted to have run backupSummary
        return try pool.writeWithoutTransaction { db in
            try db.execute(sql: "ATTACH DATABASE ? AS b", arguments: [path])   // not allowed inside a transaction
            defer { try? db.execute(sql: "DETACH DATABASE b") }
            var result = MergeResult(addedPoints: 0, fresh: false)
            try db.inTransaction {
                result.fresh = try Row.fetchOne(db, sql: "SELECT 1 FROM main.point LIMIT 1") == nil
                let placeless = try Row.fetchOne(db, sql: "SELECT 1 FROM main.place LIMIT 1") == nil
                // By the current diary's column names: a newer backup's extra columns are ignored.
                func copy(_ table: String) throws {
                    let cols = try Row.fetchAll(db, sql: "PRAGMA main.table_info(\"\(table)\")")
                        .map { "\"\($0["name"] as String)\"" }.joined(separator: ", ")
                    try db.execute(sql: "INSERT OR IGNORE INTO main.\"\(table)\"(\(cols)) SELECT \(cols) FROM b.\"\(table)\"")
                }
                try copy("point")
                result.addedPoints = db.changesCount
                for t in ["activity", "way", "tile", "stop", "route", "night"] { try copy(t) }
                if result.fresh { try db.execute(sql: "DELETE FROM main.zone") }   // this phone's first note says nothing about earlier
                try copy("zone")
                // Same rule as saveSteps: a stored count is never lowered.
                try db.execute(sql: """
                    INSERT INTO main.daySteps(day, steps, distance, floorsUp) SELECT day, steps, distance, floorsUp FROM b.daySteps WHERE true
                    ON CONFLICT(day) DO UPDATE SET
                        steps = MAX(steps, excluded.steps),
                        distance = COALESCE(MAX(distance, excluded.distance), distance, excluded.distance),
                        floorsUp = COALESCE(MAX(floorsUp, excluded.floorsUp), floorsUp, excluded.floorsUp)
                    """)
                // shortcut: a backup place's name is not carried into a diary that already has places, upgrade if the owner merges old phones
                if placeless { for t in ["place", "placeCell", "visit"] { try copy(t) } }
                if result.fresh {
                    // The backup's caches and cursors describe exactly its points; its rests were checked only if it says so.
                    try db.execute(sql: "DELETE FROM main.meta WHERE key = 'restsChecked'")
                    for t in ["smoothedPoint", "tripLine", "matchedStretch", "modeStretch", "segmentHit", "day", "span"] { try copy(t) }
                    try db.execute(sql: "INSERT OR REPLACE INTO main.meta(key, value) SELECT key, value FROM b.meta WHERE key NOT LIKE 'ride %' AND key NOT LIKE 'districts%'")   // routes and districts don't travel along: ask again
                    try db.execute(sql: "INSERT OR REPLACE INTO main.meta(key, value) VALUES ('coverageDirty', '1')")
                    // The street map stayed out of the backup: every trip keeps its line and asks for its streets again (`Unmatched`),
                    // also in a map file that is here already.
                    if try Row.fetchOne(db, sql: "SELECT 1 FROM b.tile LIMIT 1") == nil {
                        try db.execute(sql: """
                            UPDATE main.tripLine SET matched = rtrim(matched, '+=~') || CASE WHEN substr(matched, -1) IN ('+', '=') THEN '=' ELSE '~' END;
                            DELETE FROM main.meta WHERE key = 'mapFiles';
                            """)
                    }
                } else if result.addedPoints > 0 {
                    try db.execute(sql: "DELETE FROM main.meta WHERE key IN ('smoothingVersion', 'matcherVersion', 'daysVersion', 'restsChecked')")
                    // Visits already stored are skipped by Places.settle, so the rewind cannot count a visit twice.
                    let cursor = try placeless
                        ? Double.fetchOne(db, sql: "SELECT CAST(value AS REAL) FROM b.meta WHERE key = 'placesProcessedUntil'") : nil
                    if let target = try cursor ?? Double.fetchOne(db, sql: "SELECT MIN(t) FROM b.point") {
                        try db.execute(sql: "UPDATE main.meta SET value = ? WHERE key = 'placesProcessedUntil' AND CAST(value AS REAL) > ?",
                                       arguments: [String(target), target])
                    }
                }
                // Which map files every waiting trip has looked in: the restored ones have not looked in this phone's.
                try db.execute(sql: "DELETE FROM main.meta WHERE key = 'mapFiles'")
                return .commit
            }
            return result
        }
    }

    public func setMeta(_ key: String, _ value: String) throws {
        try pool.write { db in try db.execute(sql: "INSERT OR REPLACE INTO meta(key, value) VALUES (?,?)", arguments: [key, value]) }
    }

    public func events(from: Date, to: Date) throws -> [LoggedEvent] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM event WHERE t >= ? AND t <= ? ORDER BY t, id",
                             arguments: [from.timeIntervalSince1970, to.timeIntervalSince1970]).map { r in
                LoggedEvent(t: Date(timeIntervalSince1970: r["t"]), kind: r["kind"], detail: r["detail"])
            }
        }
    }

    public func pruneEvents(olderThan: Date) throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM event WHERE t < ?", arguments: [olderThan.timeIntervalSince1970])
        }
    }

    private static func point(_ r: Row) -> FilteredPoint {
        FilteredPoint(t: Date(timeIntervalSince1970: r["t"]), lat: r["lat"], lon: r["lon"],
                      rawLat: r["rawLat"], rawLon: r["rawLon"], hAcc: r["hAcc"], speed: r["speed"],
                      kind: PointKind(rawValue: r["kind"]) ?? .moving,   // unknown kind: doubt resolves to Moving
                      course: (r["course"] as Double?) ?? -1)
    }
}
