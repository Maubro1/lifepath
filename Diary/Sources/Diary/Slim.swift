import Core
import Foundation
import GRDB

/// What makes a backup small: the street map stays out except the streets and rails under your own lines (the rest is downloaded again),
/// and the long tables travel as packed columns (`Columns`). Measured on a diary of six weeks: 48.8 MB became 3.6 MB.
enum Slim {
    private struct Column {
        let name: String, perUnit: Double?, against: String?
        init(_ name: String, _ perUnit: Double?, against: String? = nil) { self.name = name; self.perUnit = perUnit; self.against = against }
    }
    private struct Table {
        let name: String, read: String, numbers: [Column], text: String?
        /// The tables the rows go back to: their columns, and which of the packed columns fills each. A row whose last value is empty is left out.
        let write: [(table: String, columns: [String], from: [String], optional: Bool)]
    }

    // Times exactly, because they tie the tables together; positions to a centimetre, where GPS is metres off.
    // Never change these numbers for files that exist: a new way of packing gets a new mark in `Packed`.
    private static let pointColumns = ["t", "lat", "lon", "rawLat", "rawLon", "hAcc", "speed", "course", "kind"]
    private static let cellColumns = ["placeId", "x", "y", "weight", "recent"]
    private static var tables: [Table] { [
        Table(name: "point",
              read: "SELECT p.*, s.lat AS sLat, s.lon AS sLon FROM point p LEFT JOIN smoothedPoint s ON s.t = p.t ORDER BY p.t",
              numbers: [Column("t", nil), Column("lat", 1e7), Column("lon", 1e7), Column("rawLat", 1e7, against: "lat"), Column("rawLon", 1e7, against: "lon"),
                        Column("hAcc", 100), Column("speed", 100), Column("course", 10), Column("sLat", 1e7, against: "lat"), Column("sLon", 1e7, against: "lon")],
              text: "kind",
              write: [("point", pointColumns, pointColumns, false), ("smoothedPoint", ["t", "lat", "lon"], ["t", "sLat", "sLon"], true)]),
        Table(name: "activity", read: "SELECT t, kind FROM activity ORDER BY t", numbers: [Column("t", nil)], text: "kind",
              write: [("activity", ["t", "kind"], ["t", "kind"], false)]),
        Table(name: "placeCell", read: "SELECT * FROM placeCell ORDER BY placeId, x, y",
              numbers: [Column("placeId", 1), Column("x", 1), Column("y", 1), Column("weight", 1e6), Column("recent", 1e6)], text: nil,
              write: [("placeCell", cellColumns, cellColumns, false)]),
    ] }
    private static let rows = 65_536   // at a time, so a diary of many years never has to fit in memory

    /// Makes a copy of a diary small. Only ever on a copy.
    static func pack(_ db: Database) throws {
        // `tile` last: without it the restored trips fetch their streets again (`Diary.merge`).
        try db.execute(sql: """
            DELETE FROM way WHERE id NOT IN (SELECT wayId FROM matchedStretch UNION SELECT wayId FROM segmentHit);
            DELETE FROM route WHERE -id NOT IN (SELECT wayId FROM matchedStretch);
            DELETE FROM stop;
            DELETE FROM tile;
            CREATE TABLE packed(source TEXT, part INTEGER, count INTEGER, name TEXT, data BLOB, PRIMARY KEY(source, part, name));
            """)
        for table in tables {
            let cursor = try Row.fetchCursor(db, sql: table.read)
            var part = 0, more = true
            while more {
                var numbers = [[Double?]](repeating: [], count: table.numbers.count), text: [String?] = []
                var count = 0
                while count < rows {
                    guard let row = try cursor.next() else { more = false; break }
                    for (i, c) in table.numbers.enumerated() { numbers[i].append(row[c.name]) }
                    if let name = table.text { text.append(row[name]) }
                    count += 1
                }
                guard count > 0 else { break }
                func save(_ name: String, _ data: Data) throws {
                    try db.execute(sql: "INSERT INTO packed(source, part, count, name, data) VALUES (?,?,?,?,?)", arguments: [table.name, part, count, name, data])
                }
                var steps: [String: [Int64]] = [:]
                for (i, c) in table.numbers.enumerated() {
                    let packed = Columns.pack(numbers[i], perUnit: c.perUnit, against: c.against.flatMap { steps[$0] })
                    steps[c.name] = packed.steps
                    try save(c.name, packed.data)
                }
                if let name = table.text { try save(name, JSONEncoder().encode(text)) }
                part += 1
            }
        }
        // A smoothed position without its point stays an ordinary row.
        try db.execute(sql: "DELETE FROM smoothedPoint WHERE t IN (SELECT t FROM point); DELETE FROM point; DELETE FROM activity; DELETE FROM placeCell")
    }

    /// The packed tables as ordinary rows again; a file without them (every backup up to 0.9.65) stays as it is. Throws when anything is missing.
    static func unpack(_ db: Database) throws {
        guard try db.tableExists("packed") else { return }
        for table in tables {
            let parts = try Row.fetchAll(db, sql: "SELECT part, count FROM packed WHERE source = ? GROUP BY part ORDER BY part", arguments: [table.name])
            let names = table.numbers.map(\.name) + (table.text.map { [$0] } ?? [])
            let write = try table.write.map { w in
                (statement: try db.makeStatement(sql: "INSERT INTO \(w.table)(\(w.columns.joined(separator: ", "))) VALUES (\(w.columns.map { _ in "?" }.joined(separator: ", ")))"),
                 from: w.from.map { names.firstIndex(of: $0)! }, optional: w.optional)
            }
            for (i, row) in parts.enumerated() {
                let part: Int = row["part"], count: Int = row["count"]
                guard part == i else { throw CocoaError(.fileReadCorruptFile) }
                func data(_ name: String) throws -> Data {
                    guard let d = try Data.fetchOne(db, sql: "SELECT data FROM packed WHERE source = ? AND part = ? AND name = ? AND count = ?",
                                                    arguments: [table.name, part, name, count]) else { throw CocoaError(.fileReadCorruptFile) }
                    return d
                }
                var steps: [String: [Int64]] = [:], numbers: [[Double?]] = []
                for c in table.numbers {
                    guard let u = Columns.unpack(try data(c.name), count: count, perUnit: c.perUnit, against: c.against.flatMap { steps[$0] })
                    else { throw CocoaError(.fileReadCorruptFile) }
                    steps[c.name] = u.steps
                    numbers.append(u.values)
                }
                let text = try table.text.map { try JSONDecoder().decode([String?].self, from: data($0)) }
                guard text.map({ $0.count == count }) ?? true else { throw CocoaError(.fileReadCorruptFile) }
                for k in 0..<count {
                    for w in write {
                        let row = w.from.map { i -> DatabaseValue in i < numbers.count ? numbers[i][k].databaseValue : text?[k].databaseValue ?? .null }
                        if w.optional, row.last?.isNull == true { continue }
                        try w.statement.execute(arguments: StatementArguments(row))
                    }
                }
            }
        }
        try db.execute(sql: "DROP TABLE packed")
    }
}
