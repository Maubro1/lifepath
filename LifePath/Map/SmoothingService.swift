import BackgroundTasks
import Core
import Diary
import Foundation

/// Smooths finished trips into the derived `smoothedPoint` cache. Only while the app is open or the phone is charging.
enum SmoothingService {
    static let taskID = "app.lifepath.LifePath.smooth"
    private static let margin: TimeInterval = 600   // newest 10 min stay raw
    private static let versionKey = "smoothingVersion"
    @MainActor private static var ranThisForeground = false
    @MainActor static var running: Task<Void, Never>?
    static let linesChanged = Notification.Name("app.lifepath.tripLinesChanged")   // posted on the main actor after a run wrote trip lines

    /// Cancellable between trips (each journey is saved whole, in time order, so a cancel leaves a clean prefix).
    static func run(_ diary: Diary) async throws -> (trips: Int, points: Int, lines: Int) {
        // A new smoother version re-smooths all history once; until that is done the version carries the last saved journey ("2.9@time"),
        // so short visits to the app add up instead of each starting over.
        // The trip-line version is part of it: a new line format rebuilds the cache once.
        let version = "\(TripSmoother.version).\(TripLines.version)"
        let done = try diary.meta(versionKey) ?? "", resmooth = done != version
        let resume = done.hasPrefix(version + "@") ? TimeInterval(done.dropFirst(version.count + 1)).map { Date(timeIntervalSince1970: $0) } : nil
        // Trip lines restart at the newest cached trip (it may have been cut by the last run's end), with the whole journey when a train
        // ride cut it into trips; an empty cache covers all history.
        let stored = try resmooth ? [] : diary.tripSpans(), linesFrom = TripLines.restart(stored) ?? resume ?? .distantPast
        var trips = 0, points = 0, lines = 0, kept = Set<Date>()
        var lastEnd: Date?   // end of the last line saved in this run
        let end = Date().addingTimeInterval(-margin)
        var origin: Date?   // the first point, when all history is rebuilt: the card then shows how far it is
        func process(_ split: [Trip]) async throws {
            for journey in TripLines.journeys(split) where journey[journey.count - 1].end >= linesFrom {   // earlier ones are already cached
                // Nothing new since the last run (184 of the owner's 332 app openings): its lines and street matching stay.
                if journey.allSatisfy({ t in stored.contains { $0.start == t.start && $0.end == t.end } }) {
                    kept.formUnion(journey.map(\.start)); lastEnd = journey[journey.count - 1].end
                    continue
                }
                if let origin {
                    let at = journey[0].start
                    await Processing.set(.lines, .running(at.timeIntervalSince(origin) / max(1, end.timeIntervalSince(origin))),
                                         "\(trips.formatted()) trips redrawn, now at \(at.formatted(.dateTime.day().month(.wide).year()))", old: true)
                }
                var drawn: [TripLine] = []
                for trip in journey {
                    try Task.checkCancellation()
                    let fixes = trip.points.map { Sample(t: $0.t, lat: $0.rawLat, lon: $0.rawLon, hAcc: $0.hAcc, speed: $0.speed, course: $0.course) }
                    let rough = Set(trip.points.indices.filter { trip.points[$0].kind == .rough })
                    // Walks within CoreMotion's 7-day history get the step counter's pace; older trips smooth without it.
                    let walk = TripSmoother.medianSpeed(fixes, rough: rough) < 2.5, recent = trip.start > Date().addingTimeInterval(-7 * 86_400)
                    let pace = walk && recent
                        ? await MotionService.pace(from: trip.start, to: trip.end) : []
                    // The whole trip each time: saving only the newest part left steps of up to 81 m where two runs met.
                    var smooth = try TripSmoother.smooth(fixes, rough: rough, pace: pace, activities: diary.activities(from: trip.start, to: trip.end))
                    if walk, !recent {
                        let had = Dictionary(try diary.smoothed(from: trip.start, to: trip.end).map { ($0.t, (lat: $0.lat, lon: $0.lon)) }, uniquingKeysWith: { a, _ in a })
                        let old = fixes.compactMap { had[$0.t] }
                        if TripSmoother.keeps(old, over: smooth.map { ($0.lat, $0.lon) }, fixes) { smooth = zip(fixes, old).map { ($0.t, $1.lat, $1.lon) } }
                    }
                    try diary.saveSmoothed(smooth)
                    points += smooth.count
                    // Smoothed where smoothed, snapped where matched (as the map draws it).
                    let byT = Dictionary(smooth.map { ($0.t, (lat: $0.lat, lon: $0.lon)) }, uniquingKeysWith: { a, _ in a })
                    let matches = try diary.matches(tripStart: trip.start)
                    let ways = Dictionary(try diary.ways(ids: Array(Set(matches.map(\.wayId)))).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    try drawn.append(TripLines.snapped(trip, smoothed: byT, matches: matches, ways: ways, modes: diary.modes(tripStart: trip.start)))
                    kept.insert(trip.start)
                }
                // In place and whole: the old lines stay drawn until the journey replaces them, and stale lines between trips go with it.
                try diary.replaceTripLines(with: drawn, from: lastEnd ?? linesFrom)
                lastEnd = journey[journey.count - 1].end
                if resmooth { try diary.setMeta(versionKey, "\(version)@\(journey[0].start.timeIntervalSince1970)") }   // its start: that journey is read whole again
                trips += drawn.count; lines += drawn.count
            }
        }
        // A first build covers all history: read it a month at a time (empty stretches skipped), the open trip carried across edges.
        let month: TimeInterval = 30 * 86_400
        // Half an hour before the first trip: the rest before it decides whether it is a trip or pottering.
        var after = linesFrom.addingTimeInterval(-1800.001), carry: [FilteredPoint] = []   // reads are `t > after`
        origin = try resmooth ? diary.points(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180, after: after, to: end, limit: 1).first?.t : nil
        while let first = try diary.points(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180, after: after, to: end, limit: 1).first {
            try Task.checkCancellation()
            let chunk = try diary.points(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180, after: after, to: min(end, first.t.addingTimeInterval(month)), limit: Int.max)
            try await process(Trips.split(chunk: chunk, carry: &carry))
            after = chunk[chunk.count - 1].t
        }
        try await process(Trips.split(carry))
        if !resmooth || lastEnd != nil {   // a finished run drops what it did not save
            try diary.deleteTripLines(from: linesFrom, except: kept)
            try diary.deleteLeftoverMatches()
        }
        if resmooth { try diary.setMeta(versionKey, version) }
        return (trips, points, lines)
    }

    private static func execute() async {
        // Locked before first unlock; during a restore's merge nothing starts (the restore runs the chain after it).
        guard let diary = await MainActor.run(body: { ImportService.shared.merging || Recorder.shared.clockChanged ? nil : Recorder.shared.readDiary }) else { return }
        await Processing.begin()
        await Processing.set(.rests, .running(nil))
        let fixed = try? diary.repairRests()
        let corrected = fixed.map { $0.moved + $0.removed } ?? 0
        if fixed == nil { await Processing.failed(.rests) } else {
            await Processing.set(.rests, .done, corrected > 0 ? "\(corrected.formatted()) rest points corrected" : "Nothing to correct", old: corrected > 0)
        }
        if let fixed {
            await MainActor.run { Recorder.shared.log("rests", "moved=\(fixed.moved) removed=\(fixed.removed)") }
            // The old places would go on storing rests at the wrong spot if the run below is cut off.
            if fixed.moved + fixed.removed > 0 { await MainActor.run { PlaceService.shared.places = [] } }
        }
        // Places first after a correction, also when an earlier run was cut off: the recorder needs them, and smoothing all trips takes longer.
        if (try? diary.meta("placesProcessedUntil")) == nil || (try? diary.meta("placeNames")) != nil { await PlaceService.execute(diary) }
        await Processing.set(.lines, .running(nil))
        let detail: String, wroteLines: Bool
        do { try await StreetService.copyActivity(diary); let r = try await run(diary); detail = "trips=\(r.trips) points=\(r.points) lines=\(r.lines)"; wroteLines = r.lines > 0
            await Processing.set(.lines, .done, r.trips == 1 ? "1 trip redrawn" : "\(r.trips.formatted()) trips redrawn") }
        catch is CancellationError { await Processing.hide(); return }
        catch { detail = "failed"; wroteLines = false; await Processing.failed(.lines) }
        await MainActor.run {
            Recorder.shared.log("smooth", detail); Recorder.shared.flush()
            if wroteLines { NotificationCenter.default.post(name: linesChanged, object: nil) }   // the map reloads once if visible
        }
        await Processing.set(.places, .running(nil))
        await PlaceService.execute(diary)   // same cancellation: a cancelled smooth run returned above, and the places run checks it too
        await Processing.set(.places, .done)
        await Processing.set(.days, .running(nil))
        await DayService.run(diary)   // before streets too: iOS keeps steps for 7 days, and downloads can outlast every visit to the app
        await Processing.set(.days, .done)
        await StreetService.run(diary)   // after places: downloads may wait on the network, the places run never waits on them
        await Processing.set(.totals, .running(nil))
        await DayService.run(diary)   // after streets: re-matched trips change the days' walked distance
        if Task.isCancelled { await Processing.hide(); return }
        await Processing.set(.totals, .done)
        await Processing.end()
    }

    /// At most once per foreground and never two at once; the work never touches the main actor.
    @MainActor static func appBecameActive() {
        guard !ranThisForeground, running == nil else { return }
        start()
    }

    /// Starts the chain now (or returns the running one), whether or not it already ran this foreground.
    @MainActor @discardableResult static func start() -> Task<Void, Never> {
        ranThisForeground = true
        if let running { return running }
        let task = Task.detached(priority: .utility) {
            await execute()
            await MainActor.run { running = nil }
        }
        running = task
        return task
    }

    /// Cancels the chain and waits until it and any days run (pull to refresh) have ended.
    @MainActor static func stop() async {
        let task = running
        task?.cancel()
        await task?.value
        await DayService.running?.value
    }

    /// Re-arms the charging-only background run.
    @MainActor static func appWentToBackground() {
        ranThisForeground = false
        running?.cancel()
        let request = BGProcessingTaskRequest(identifier: taskID)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = true   // the street matching after smoothing downloads streets and rail lines
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Must run before launch finishes.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            nonisolated(unsafe) let task = task
            Task { @MainActor in
                let work = start()   // tracked in `running`, so stop() can cancel it
                task.expirationHandler = { work.cancel() }
                await BackupStore.shared.saveIfDue()
                await work.value
                task.setTaskCompleted(success: !work.isCancelled)
            }
        }
    }
}
