import Core
import Foundation
import GRDB

/// A stay with the place it belongs to, pin or not, if there is one.
public struct PlacedStay: Sendable {
    public var span: Span
    public var placeId: Int64?
}

/// Stays, time outside and recorded time, worked out from the points; the time zones; nights and pins set by hand.
extension Diary {
    /// Works out everything touching `from` or later again, a month of points at a time. Safe to cut off: the next run goes on where this one stopped.
    public func updateSpans(from: Date, now: Date = Date()) throws {
        let edge = try pool.read { db in try Double.fetchOne(db, sql: "SELECT MAX(end) FROM span") }
        var t0 = min(from, edge.map { Date(timeIntervalSince1970: $0) } ?? .distantPast)
        // From the start of the last stay that was already sure by then: what came before it can't change any more.
        t0 = try pool.read { db in try Double.fetchOne(db, sql: "SELECT MAX(start) FROM span WHERE kind = 'stay' AND start <= ?", arguments: [t0.timeIntervalSince1970 - 600]) }
            .map { Date(timeIntervalSince1970: $0) } ?? .distantPast
        func clear(_ db: Database) throws {
            try db.execute(sql: "DELETE FROM span WHERE start >= ?", arguments: [t0.timeIntervalSince1970])
            try db.execute(sql: "UPDATE span SET end = ? WHERE end > ?", arguments: [t0.timeIntervalSince1970, t0.timeIntervalSince1970])
        }
        var fresh = true
        while true {
            try Task.checkCancellation()
            guard let first = try points(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180, after: t0.addingTimeInterval(-0.001), to: now, limit: 1).first?.t else {
                if fresh { try pool.write { db in try clear(db) } }
                return
            }
            var length: TimeInterval = 30 * 86_400, found: [Span] = [], cut: Date?, last = false
            repeat {   // the next read starts at a stay, so none is cut in two; one filling the whole window asks for a wider one
                let to = first.addingTimeInterval(length)
                last = to >= now
                found = Spans.find(try points(from: first, to: min(to, now)), vehicles: try rides(from: first, to: min(to, now)))
                cut = last ? nil : found.last { $0.kind == .stay && $0.start > first }?.start
                length *= 2
            } while !last && cut == nil
            try pool.write { db in
                if fresh { try clear(db) }
                for s in found where cut.map({ s.start < $0 }) ?? true {
                    try db.execute(sql: "INSERT OR REPLACE INTO span(kind, start, end, lat, lon) VALUES (?,?,?,?,?)",
                                   arguments: [s.kind.rawValue, s.start.timeIntervalSince1970, min(s.end, cut ?? s.end).timeIntervalSince1970, s.lat, s.lon])
                }
            }
            fresh = false
            guard let cut else { return }
            t0 = cut
        }
    }

    private func rides(from: Date, to: Date) throws -> [(start: Date, end: Date)] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT start, end FROM modeStretch WHERE mode IN ('car','bus','tram','train','vehicle') AND end >= ? AND start <= ?",
                             arguments: [from.timeIntervalSince1970, to.timeIntervalSince1970]).map {
                (Date(timeIntervalSince1970: $0["start"]), Date(timeIntervalSince1970: $0["end"]))
            }
        }
    }

    /// Stretches overlapping the range, in time order.
    public func spans(from: Date = .distantPast, to: Date = .distantFuture) throws -> [Span] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM span WHERE end >= ? AND start <= ? ORDER BY start",
                             arguments: [from.timeIntervalSince1970, to.timeIntervalSince1970]).compactMap { r in
                Span.Kind(rawValue: r["kind"]).map {
                    Span(kind: $0, start: Date(timeIntervalSince1970: r["start"]), end: Date(timeIntervalSince1970: r["end"]), lat: r["lat"], lon: r["lon"])
                }
            }
        }
    }

    /// Stays overlapping the range, each with its place: the one learned from the same hours, else the nearest within reach.
    public func stays(from: Date = .distantPast, to: Date = .distantFuture) throws -> [PlacedStay] {
        let stays = try spans(from: from, to: to).filter { $0.kind == .stay }
        guard let first = stays.first, let last = stays.last else { return [] }
        let visits = try visits(from: first.start, to: last.end)
        let pins = try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT id, pinLat, pinLon FROM place WHERE pinLat IS NOT NULL").map { (id: $0["id"] as Int64, lat: $0["pinLat"] as Double, lon: $0["pinLon"] as Double) }
        }
        var k = 0
        return stays.map { s in
            while k < visits.count, visits[k].end <= s.start { k += 1 }
            var best: (time: TimeInterval, id: Int64)?
            for v in visits[k...] {
                if v.start >= s.end { break }
                let time = min(v.end, s.end).timeIntervalSince(max(v.start, s.start))
                if let id = v.placeId, time > best?.time ?? 0 { best = (time, id) }
            }
            return PlacedStay(span: s, placeId: best?.id ?? Nights.pin(s.lat, s.lon, pins))
        }
    }

    /// The same as visits, for what counts days and hours at places.
    public func stayVisits(from: Date = .distantPast, to: Date = .distantFuture) throws -> [Visit] {
        let s = try stays(from: from, to: to)
        return s.isEmpty ? try visits(from: from, to: to) : s.map { Visit(start: $0.span.start, end: $0.span.end, placeId: $0.placeId) }   // empty: not worked out yet
    }

    /// Notes the phone's time zone when it is another one than before. The first one counts for everything earlier.
    public func note(zone: String, at t: Date) throws {
        try pool.write { db in
            let last = try String.fetchOne(db, sql: "SELECT name FROM zone ORDER BY since DESC LIMIT 1")
            guard last != zone else { return }
            try db.execute(sql: "INSERT OR REPLACE INTO zone(since, name) VALUES (?,?)", arguments: [last == nil ? 0 : t.timeIntervalSince1970, zone])
        }
    }

    public func zones() throws -> Zones {
        try pool.read { db in
            Zones(try Row.fetchAll(db, sql: "SELECT * FROM zone ORDER BY since").map { (since: Date(timeIntervalSince1970: $0["since"]), name: $0["name"]) })
        }
    }

    /// A night filled in by hand; nil takes that back.
    public func setNight(_ day: String, at spot: (lat: Double, lon: Double)?) throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM night WHERE day = ?", arguments: [day])
            if let spot { try db.execute(sql: "INSERT INTO night(day, lat, lon) VALUES (?,?,?)", arguments: [day, spot.lat, spot.lon]) }
        }
    }

    public func nightsByHand() throws -> [String: (lat: Double, lon: Double)] {
        try pool.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT * FROM night").map { ($0["day"] as String, (lat: $0["lat"] as Double, lon: $0["lon"] as Double)) })
        }
    }

    /// Makes a pin here: the place already learned at this spot, else a new one from the stays there.
    /// The caller stops the places run first: it may be handing out the same number.
    public func makePin(lat: Double, lon: Double, now: Date = Date()) throws -> Place? {
        let all = try places()
        let id: Int64
        if let known = Nights.pin(lat, lon, all.compactMap { p in p.pin.map { (id: p.id, lat: $0.lat, lon: $0.lon) } }) { id = known } else {
            id = (all.map(\.id).max() ?? 0) + 1
            let near = try spans().filter { $0.kind == .stay && Geo.distance($0.lat, $0.lon, lat, lon) <= 120 }
            try savePlaces([Place(id: id, lat: lat, lon: lon, stays: near, now: now)], removing: [])
        }
        try pool.write { db in try db.execute(sql: "UPDATE place SET kept = 1 WHERE id = ?", arguments: [id]) }
        return try places().first { $0.id == id }
    }

    /// Takes a pin and its name off the map for good. What was recorded there stays.
    public func deletePin(_ id: Int64) throws {
        try pool.write { db in try db.execute(sql: "UPDATE place SET kept = 0, name = NULL WHERE id = ?", arguments: [id]) }
    }
}
