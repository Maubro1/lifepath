import Core
import Diary
import Foundation

/// Folds finished rests into learned places. Runs at the end of each smoothing run, so only while the app is open or the phone is charging.
final class PlaceService: @unchecked Sendable {
    @MainActor static let shared = PlaceService()
    static let changed = Notification.Name("app.lifepath.placesChanged")   // posted on the main actor after a run changed places or visits
    /// What the last run saw (or the Recorder loaded at launch), for the Recorder.
    @MainActor var places: [Place] = []

    private static let overlap: TimeInterval = 3600, chunk: TimeInterval = 30 * 86_400

    /// Synchronous and cancellable between visits; each chunk is saved whole (places, visits, cursor), so a cancel leaves a clean prefix.
    static func run(_ diary: Diary) throws -> (visits: Int, new: Int, merged: Int, places: [Place]) {
        var places = try diary.places()
        let initial = Set(places.map(\.id))
        var nextId = (initial.max() ?? 0) + 1
        var learned = 0
        let now = Date()
        var cursor = try diary.meta("placesProcessedUntil").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0 - overlap) } ?? .distantPast
        // shortcut: a first build reads history a month at a time (a still run filling a whole window doubles it); a rest spanning a window edge is judged by the next read.
        while true {
            try Task.checkCancellation()
            guard let first = try diary.points(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180, after: cursor.addingTimeInterval(-0.001), to: now, limit: 1).first else { break }
            var span = chunk
            var pts: [FilteredPoint], isLast: Bool, stored: [Visit], settled: (finished: [(start: Date, end: Date, points: [FilteredPoint])], next: Date, stalled: Bool)
            repeat {
                let to = first.t.addingTimeInterval(span)
                isLast = to >= now
                pts = try diary.points(from: first.t, to: min(to, now))
                stored = try diary.visits(from: first.t, to: min(to, now))
                settled = Places.settle(visits: Places.visits(from: pts), first: first.t, lastT: pts[pts.count - 1].t, now: now, isLast: isLast, stored: stored)
                span *= 2
            } while settled.stalled
            var fresh: [Visit] = [], remap: [Int64: Int64] = [:], changed = places
            for v in settled.finished {
                try Task.checkCancellation()
                let before = Set(changed.map(\.id))
                let r = Places.learn(changed, visit: v, now: now, nextId: nextId)
                nextId = max(nextId, (r.places.map(\.id).max() ?? 0) + 1)
                for gone in before.subtracting(r.places.map(\.id)) { remap[gone] = r.visit.placeId }   // a merge always lands in the visit's place
                changed = r.places; fresh.append(r.visit); learned += 1
            }
            func final(_ id: Int64?) -> Int64? { var i = id; while let c = i, let n = remap[c] { i = n }; return i }
            var visits = fresh.map { Visit(start: $0.start, end: $0.end, placeId: final($0.placeId)) }
            if !remap.isEmpty {
                visits += try diary.visits(from: .distantPast, to: .distantFuture).filter { $0.placeId.map { remap[$0] != nil } ?? false }
                    .map { Visit(start: $0.start, end: $0.end, placeId: final($0.placeId)) }
            }
            let before = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // Untouched places are not rewritten.
            try diary.saveLearned(places: changed.filter { before[$0.id] != $0 }, removing: Array(Set(places.map(\.id)).subtracting(changed.map(\.id))),
                                  visits: visits, meta: "placesProcessedUntil", String(settled.next.timeIntervalSince1970))
            places = changed
            if isLast || settled.next <= cursor { break }
            cursor = settled.next
        }
        if try diary.meta("placeNames") != nil { try diary.returnNames(); places = try diary.places() }
        let ids = Set(places.map(\.id))
        return (learned, ids.subtracting(initial).count, initial.subtracting(ids).count, places)
    }

    /// The pin at this spot, made now if there is none, ready to be named.
    @MainActor static func pin(lat: Double, lon: Double, placeId: Int64?) async -> Place? {
        if let p = shared.places.first(where: { $0.id == placeId && $0.isRecalled(at: Date()) }) { return p }
        return await edit { try $0.makePin(lat: lat, lon: lon) } ?? nil
    }

    @MainActor static func deletePin(_ id: Int64) async -> Bool { await edit { try $0.deletePin(id) } != nil }

    /// Changes places by hand while no run holds an older copy; nil when it failed.
    @MainActor private static func edit<T: Sendable>(_ work: @escaping @Sendable (Diary) throws -> T) async -> T? {
        guard let diary = Recorder.shared.readDiary, !ImportService.shared.merging else { return nil }
        await SmoothingService.stop()
        defer { if !DemoData.active { SmoothingService.start() } }
        let r = await Task.detached(priority: .userInitiated) { () -> (T, [Place])? in
            guard let done = try? work(diary), let places = try? diary.places() else { return nil }
            return (done, places)
        }.value
        guard let r else { Recorder.shared.log("pin", "failed"); return nil }
        shared.places = r.1
        NotificationCenter.default.post(name: changed, object: nil)
        return r.0
    }

    static func execute(_ diary: Diary) async {
        let r: (visits: Int, new: Int, merged: Int, places: [Place])
        do { r = try run(diary) }
        catch is CancellationError { return }
        catch { await MainActor.run { Recorder.shared.log("places", "failed"); Recorder.shared.flush() }; return }
        await MainActor.run {
            shared.places = r.places
            Recorder.shared.log("places", "visits=\(r.visits) new=\(r.new) merged=\(r.merged)"); Recorder.shared.flush()
            if r.visits > 0 { NotificationCenter.default.post(name: changed, object: nil) }
        }
    }
}
