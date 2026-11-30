import Core
import Diary
import Foundation

/// Fetches OpenStreetMap ways around smoothed trips and matches each trip to them. Runs at the end of each smoothing run,
/// so only while the app is open or the phone is charging.
enum StreetService {
    /// Free public servers with the same OpenStreetMap data. The main one is often "at capacity" (owner's phone, 30 Nov: every
    /// download refused for days), so each request tries them in turn, starting with the last one that answered. Order from a test
    /// on 30 Nov: the main one refuses in under a second when full, mail.ru answered a tile in 12 s, the other two timed out.
    private static let endpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter",
        "https://overpass.private.coffee/api/interpreter",
    ].compactMap(URL.init(string:))
    private struct Remark: Decodable { var remark: String? }   // Overpass reports a server timeout as a remark beside partial data

    static func run(_ diary: Diary) async {
        let detail: String
        do { detail = try await work(diary) }
        catch is CancellationError {
            // Stopped when the app left the screen: log how far matching got, so the health report shows whether old trips are reached.
            let until = ((try? diary.meta("streetsUntil")) ?? nil).flatMap(TimeInterval.init)
                .map { Date(timeIntervalSince1970: $0).formatted(.iso8601) } ?? "the start"
            await Processing.show(nil)
            await MainActor.run { Recorder.shared.log("streets", "stopped at \(until)"); Recorder.shared.flush() }
            return
        }
        catch { detail = "failed" }
        await Processing.show(nil)
        await MainActor.run { Recorder.shared.log("streets", detail); Recorder.shared.flush() }
    }

    /// Trips in time order, each matched whole once all its tiles are stored, so a cancel leaves a clean prefix.
    /// The first trip still missing a tile while downloads are off or backing off ends the run; it is the cursor's next start.
    private static func work(_ diary: Diary) async throws -> String {
        let defaults = UserDefaults.standard
        let download = defaults.object(forKey: "downloadStreets") as? Bool ?? true
        let cellular = defaults.object(forKey: "streetsOnCellular") as? Bool ?? true
        // CoreMotion keeps activity for 7 days only, so each run copies what is new into the diary for good, downloads or not.
        let now = Date()
        let since = try diary.meta("activityUntil").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) } ?? .distantPast
        // An hour back, because CoreMotion can date an activity before it is reported; saving replaces by time, so repeats are harmless.
        // The cursor moves only after a query that worked (an empty answer counts), so a failed one is retried while iOS still has the span.
        if let copied = await MotionService.activities(from: max(since.addingTimeInterval(-3600), now.addingTimeInterval(-7 * 86_400)), to: now) {
            try diary.saveActivities(copied)
            try diary.setMeta("activityUntil", String(now.timeIntervalSince1970))
        }
        // A new matcher or classifier version re-matches all history once: the cursor restarts at 0 and the version is stored at once,
        // so an interrupted re-match resumes where it stopped.
        let version = "\(MapMatcher.version).\(TravelModes.version).\(Coverage.version)"
        let rematch = try diary.meta("matcherVersion") != version
        if rematch { try diary.setMeta("streetsUntil", "0"); try diary.setMeta("matcherVersion", version); try diary.clearSegmentHits() }
        // The last matched trip is matched again: the next smoothing run may have extended it.
        let from: Date = try rematch ? .distantPast
            : diary.meta("streetsUntil").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) } ?? .distantPast
        var backoff = try diary.meta("streetsBackoff").flatMap(TimeInterval.init) ?? 0
        var retryAt = try diary.meta("streetsRetryAt").flatMap(TimeInterval.init) ?? 0
        var tiles = 0, matched = 0, modeCount = 0, unsure = 0, waiting = false, borders = true, failures = 0
        var asked = Set<String>()   // ride ends already asked for routes in this run
        let session = download ? makeSession(cellular: cellular) : nil
        defer { session?.finishTasksAndInvalidate() }
        var fetching = session != nil

        let lines = try diary.tripLines(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180, from: from, to: .distantFuture)
        // Re-matching all history shows a bar (it can take a while when streets have to be downloaded); `run` clears it.
        trips: for (index, line) in lines.enumerated() {
            try Task.checkCancellation()
            if rematch { await Processing.show("Putting old trips on streets and rails…", Double(index) / Double(max(1, lines.count))) }
            // shortcut: a trip re-cut with a new start leaves its old matches as an unread cache row, upgrade if the diary grows from it
            guard let trip = try Trips.split(diary.points(from: line.start, to: line.end)).first(where: { $0.start == line.start }) else { continue }
            // Tiles along the path within the matcher's candidate radius, not the whole box: a long diagonal ride would need thousands.
            var needed = Set<Tile>()
            for p in trip.points {
                // Rough fixes lie ~150 m off (owner data), not their reported 1-2 km: a 300 m strip, not 88 full tiles per train ride.
                let r = p.kind == .rough ? min(p.hAcc, 300) : min(max(30, 2 * p.hAcc), 1500)
                let dLat = r / 111_320, dLon = r / (111_320 * cos(p.lat * .pi / 180))
                let a = Tile(lat: p.lat - dLat, lon: p.lon - dLon), b = Tile(lat: p.lat + dLat, lon: p.lon + dLon)
                for x in a.x...b.x { for y in a.y...b.y { needed.insert(Tile(x: x, y: y)) } }
            }
            for tile in try needed.filter({ try !diary.hasTile($0, version: OSM.version) }).sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
                // No session (downloads off), backing off or offline: match with the stored tiles below; the cursor stays here so a later run re-fetches.
                guard fetching, let session, Date().timeIntervalSince1970 >= retryAt else { waiting = true; break }
                let fetched: (ways: [Way], stops: [Stop])
                do { fetched = try await fetch(tile, session) } catch {
                    if Task.isCancelled { throw CancellationError() }
                    // No usable network (offline, or only mobile data while it is not allowed): skip quietly, the next run tries again.
                    if let e = error as? URLError, [URLError.Code.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(e.code) {
                        waiting = true; fetching = false; break
                    }
                    // Every server failed this piece: skip it for now (this trip is redone next run, so it is fetched again then) and
                    // go on with the rest, so one piece never holds back later trips. Three such pieces in a run: the servers are
                    // struggling, so downloads pause, remembered across launches: 60 s, doubling to 30 min.
                    waiting = true; failures += 1
                    guard failures >= 3 else { continue }
                    backoff = min(max(60, backoff * 2), 1800)
                    retryAt = Date().timeIntervalSince1970 + backoff
                    try diary.setMeta("streetsBackoff", String(backoff))
                    try diary.setMeta("streetsRetryAt", String(retryAt))
                    fetching = false; break
                }
                try diary.saveTile(tile, ways: fetched.ways, stops: fetched.stops, version: OSM.version)
                tiles += 1
                if backoff > 0 { backoff = 0; try diary.setMeta("streetsBackoff", "0") }
            }
            // Borders for progress per place; a failure only stops border downloads for this run, never matching.
            if fetching, !waiting, borders, let session {
                for tile in try needed.filter({ try diary.hasTile($0, version: OSM.version) && !diary.hasAreas($0) }) {
                    do { try diary.saveAreas(await fetchAreas(tile, session, diary), tile: tile); tiles += 1 } catch {
                        if Task.isCancelled { throw CancellationError() }
                        borders = false   // no more border requests this run; the next run tries again
                        break
                    }
                }
            }
            // Ways and stops overlapping the trip's tiles, which already reach the candidate radius past every point.
            var byId: [Int64: Way] = [:], stopById: [Int64: Stop] = [:]
            for tile in needed {
                let b = tile.bounds
                for w in try diary.ways(minLat: b.minLat, maxLat: b.maxLat, minLon: b.minLon, maxLon: b.maxLon) { byId[w.id] = w }
                for s in try diary.stops(minLat: b.minLat, maxLat: b.maxLat, minLon: b.minLon, maxLon: b.maxLon) { stopById[s.id] = s }
            }
            // A trip of only rough fixes is a train, tram or boat almost always, and its 1.5 km radius would pull in whole towns of streets.
            // shortcut: a rough-only trip is classified without streets, so a rare rough-only car ride reads as train, upgrade if trips show it
            let roughOnly = !trip.points.contains { $0.kind != .rough && $0.kind != .still }
            let kinds: Set<WayKind> = roughOnly ? [.rail, .tram, .ferry] : [.foot, .cycle, .road, .rail, .tram, .ferry]
            let graph = RoadGraph(ways: byId.values.filter { kinds.contains($0.kind) }.sorted { $0.id < $1.id })
            var modes = try TravelModes.settle(TravelModes.classify(trip.points, graph: graph, stops: stopById.values.sorted { $0.id < $1.id },
                                                 activities: diary.activities(from: trip.start, to: trip.end)), points: trip.points)
            var matches = MapMatcher.match(trip.points, graph: graph, modes: modes)
            // Rides that start and end at stops of one route, in order, and follow its track: drawn as that route's track.
            let box = (lat: trip.points.map(\.lat), lon: trip.points.map(\.lon))
            let routes = try diary.routes(minLat: box.lat.min()! - 0.01, maxLat: box.lat.max()! + 0.01, minLon: box.lon.min()! - 0.01, maxLon: box.lon.max()! + 0.01)
            // Rides are anchored where you stood on the platform, up to 30 min either side of the trip (often a rest before it).
            let around = try diary.points(from: trip.start.addingTimeInterval(-1800), to: trip.end.addingTimeInterval(1800))
            for k in modes.indices where ![.walk, .run, .bike].contains(modes[k].mode) {
                let piece = trip.points.filter { $0.t >= modes[k].start && $0.t <= modes[k].end && $0.kind != .still }
                let anchored = Transit.anchored(around, from: modes[k].start, to: modes[k].end)
                var m = Transit.match(anchored, routes: routes) ?? Transit.match(piece, routes: routes)
                // A ride no stored route explains: ask for the routes serving both its ends (one small request, no tiles needed; routes
                // are no longer downloaded per tile: central Utrecht's 138 routes were refused again and again).
                if m == nil, [.train, .tram, .bus, .boat].contains(modes[k].mode), fetching, let session, let p = anchored.first, let q = anchored.last,
                   asked.insert("\(Int(p.lat * 1e3)),\(Int(p.lon * 1e3)),\(Int(q.lat * 1e3)),\(Int(q.lon * 1e3))").inserted,
                   let found = try? OSM.parseRoutes(await post(OSM.rideRoutesQuery(from: (p.lat, p.lon), to: (q.lat, q.lon)), session)).routes, !found.isEmpty {
                    try diary.saveRoutes(found, tile: nil)
                    m = Transit.match(anchored, routes: found) ?? Transit.match(piece, routes: found)
                }
                guard let a = piece.first?.t, let z = piece.last?.t, let m else { continue }
                modes[k].mode = m.route.mode
                modes[k].confidence = max(modes[k].confidence, 0.9)
                matches.removeAll { $0.start <= z && $0.end >= a }
                matches.append(Transit.stretch(m.route, from: m.from, to: m.to, start: a, end: z))
            }
            for w in try diary.ways(ids: matches.map(\.wayId).filter { $0 < 0 }) { byId[w.id] = w }
            try diary.saveMatches(tripStart: trip.start, matches, modes: modes, hits: Coverage.hits(matches, modes: modes, graph: graph))
            // The cached line now follows the matched streets and rails (the map draws only the cache for finished trips).
            let smooth = Dictionary(try diary.smoothed(from: trip.start, to: trip.end).map { ($0.t, (lat: $0.lat, lon: $0.lon)) },
                                    uniquingKeysWith: { a, _ in a })
            try diary.replaceTripLine(TripLines.snapped(trip, smoothed: smooth, matches: matches, ways: byId))
            if !waiting { try diary.setMeta("streetsUntil", String(trip.start.timeIntervalSince1970)) }   // a trip matched on stale or missing tiles is redone
            matched += 1
            modeCount += modes.count
            unsure += modes.filter { $0.confidence < TravelModes.confident }.count
        }
        // Rides cut into pieces by signal gaps or long station stops, linked across trips (looks back 3 h, so a ride still going links later).
        if matched > 0 { try linkRides(diary, from: from) }
        var walked = ""
        // Days were deleted: count streets again without them.
        let dirty = try diary.meta("coverageDirty") == "1"
        if matched > 0 || tiles > 0 || dirty {
            try Task.checkCancellation()
            if dirty { try diary.setMeta("coverageDirty", "0") }
            // shortcut: coverage is recomputed over every downloaded street after each run that matched or fetched, upgrade to per-tile if the run time or memory shows it
            let ways = try diary.countableWays()
            let coverage = Coverage.streets(ways: ways, hits: try diary.segmentHits())
            try diary.saveCoverage(coverage)
            // Progress per city and neighbourhood, for both counting rules so the cycling setting switches at once.
            let areas = try diary.areas(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180), dated = try diary.segmentHitsDated()
            for bike in [false, true] {
                try Task.checkCancellation()
                let p = Coverage.progress(ways: ways, hits: dated, areas: areas, bike: bike)
                try diary.saveProgress(p.areas, covered: p.covered, bike: bike)
            }
            walked = " walked=\(coverage.onFoot)/\(coverage.total)"
        }
        if matched > 0 { await MainActor.run { NotificationCenter.default.post(name: SmoothingService.linesChanged, object: nil) } }   // the map redraws on the matched streets
        return "tiles=\(tiles) matched=\(matched) modes=\(modeCount) unsure=\(unsure)" + walked + (waiting ? " waiting" : "")
    }

    /// Only a map rectangle leaves the phone: no cookies, no cache, nothing but the User-Agent.
    /// Train, tram and metro pieces that no trip could snap alone, from 3 h before `from` on, linked into rides (`Transit.link`);
    /// each trip keeps its share of the ride's track, so its line follows the rails across the gap too.
    private static func linkRides(_ diary: Diary, from: Date) throws {
        var run: [Transit.Piece] = [], owner: [(trip: Trip, seq: Int)] = []
        var previous: Date?   // end of the last piece that may still be joined; nil after a real walk
        var hits: [(hit: SegmentHit, tripStart: Date)]?
        // One run of joined pieces at a time: only a run can link, and it reads only the rail routes around it (the whole
        // history is linked once after an update, so nothing may load every route or every ride at once).
        func flush() throws {
            defer { run = []; owner = [] }
            guard run.count > 1 else { return }
            let lat = run.flatMap { $0.points.map(\.lat) }, lon = run.flatMap { $0.points.map(\.lon) }
            // shortcut: rail only, where tunnels and carriages cut rides; upgrade if bus rides show the same gaps
            let routes = try diary.routes(minLat: lat.min()! - 0.01, maxLat: lat.max()! + 0.01, minLon: lon.min()! - 0.01, maxLon: lon.max()! + 0.01)
                .filter { $0.mode == .train || $0.mode == .tram }
            let linked = Transit.link(run, routes: routes)
            guard !linked.isEmpty else { return }
            if hits == nil { hits = try diary.segmentHitsDated() }
            for (start, shares) in Dictionary(grouping: linked, by: { owner[$0.piece].trip.start }) {
                let trip = owner[shares[0].piece].trip
                var modes = try diary.modes(tripStart: start), matches = try diary.matches(tripStart: start)
                for share in shares {
                    let s = share.stretch
                    matches.removeAll { $0.start <= s.end && $0.end >= s.start }
                    matches.append(s)
                    if let k = modes.firstIndex(where: { $0.seq == owner[share.piece].seq }) {
                        modes[k].mode = share.mode; modes[k].confidence = max(modes[k].confidence, 0.9)
                    }
                }
                try diary.saveMatches(tripStart: start, matches, modes: modes, hits: Set(hits!.filter { $0.tripStart == start }.map(\.hit)))
                let ways = Dictionary(try diary.ways(ids: matches.map(\.wayId)).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let smooth = Dictionary(try diary.smoothed(from: trip.start, to: trip.end).map { ($0.t, (lat: $0.lat, lon: $0.lon)) },
                                        uniquingKeysWith: { a, _ in a })
                try diary.replaceTripLine(TripLines.snapped(trip, smoothed: smooth, matches: matches, ways: ways))
            }
        }
        for line in try diary.tripLines(from: from.addingTimeInterval(-3 * 3600), to: .distantFuture) {
            try Task.checkCancellation()
            guard let trip = try Trips.split(diary.points(from: line.start, to: line.end)).first(where: { $0.start == line.start }) else { continue }
            let modes = try diary.modes(tripStart: trip.start).sorted { $0.start < $1.start }
            func foot(_ k: Int) -> Bool { modes.indices.contains(k) && [.walk, .run, .bike].contains(modes[k].mode) }
            for (k, m) in modes.enumerated() {
                if foot(k) { if m.end.timeIntervalSince(m.start) > 120 { try flush(); previous = nil }; continue }   // a real walk ends any ride
                let before = foot(k - 1), after = foot(k + 1)
                let points = trip.points.filter { $0.kind != .still && $0.t >= m.start && $0.t <= m.end }
                guard let first = points.first else { continue }
                var joins = false
                if let p = previous, first.t.timeIntervalSince(p) <= 3 * 3600 { joins = try diary.visits(from: p, to: first.t).isEmpty }
                if !joins { try flush() }
                // Where you stood before and after the ride: the last precise fix before it and the first after it (the platform, or the
                // walk's end; the switch to riding is noticed late, past the station). Waiting for a train records nothing new once you
                // are still, so it may be up to 90 min back, never past an earlier ride of this trip.
                let last = points.last!
                let since = max(first.t.addingTimeInterval(-5400), k > 0 && !foot(k - 1) ? modes[k - 1].end : .distantPast)
                let until = min(last.t.addingTimeInterval(5400), k + 1 < modes.count && !foot(k + 1) ? modes[k + 1].start : .distantFuture)
                let lead = try diary.points(from: since, to: first.t).last { $0.t < first.t && $0.hAcc <= 50 }
                let tail = try diary.points(from: last.t, to: until).first { $0.t > last.t && $0.hAcc <= 50 }
                run.append(Transit.Piece(points: points, walkBefore: before, walkAfter: after, joins: joins, lead: lead, tail: tail))
                owner.append((trip, m.seq))
                previous = points.last!.t
            }
        }
        try flush()
    }

    private static func makeSession(cellular: Bool) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.allowsCellularAccess = cellular
        c.waitsForConnectivity = false         // no usable network fails at once and is skipped quietly, no waiting radio
        c.timeoutIntervalForRequest = 90       // Overpass may queue before its own 60 s
        c.timeoutIntervalForResource = 180     // a stalled download counts as a failure and backs off
        c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.urlCache = nil
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        c.httpAdditionalHeaders = ["User-Agent": "LifePath/\(version) (personal location diary)"]
        return URLSession(configuration: c)
    }

    private static func fetch(_ tile: Tile, _ session: URLSession) async throws -> (ways: [Way], stops: [Stop]) {
        let b = tile.bounds
        return try OSM.parse(await post(OSM.query(minLat: b.minLat, minLon: b.minLon, maxLat: b.maxLat, maxLon: b.maxLon), session))
    }

    /// A tile's borders: the light index first, then the shape of each relation not stored yet, in one request.
    private static func fetchAreas(_ tile: Tile, _ session: URLSession, _ diary: Diary) async throws -> [Area] {
        let b = tile.bounds
        let index = try OSM.parseAreas(await post(OSM.areaIndexQuery(minLat: b.minLat, minLon: b.minLon, maxLat: b.maxLat, maxLon: b.maxLon), session))
        let stored = try diary.storedAreaIds(index.missing)
        let needed = index.missing.filter { !stored.contains($0) }
        guard !needed.isEmpty else { return index.areas }
        return try index.areas + OSM.parseAreas(await post(OSM.areaGeometryQuery(ids: needed), session)).areas
    }

    /// One query, tried on each server in turn from the last one that answered; the phone's own lack of network ends it at once.
    private static func post(_ query: String, _ session: URLSession) async throws -> Data {
        let first = UserDefaults.standard.integer(forKey: "overpassServer") % endpoints.count
        var failure: Error = URLError(.badServerResponse)
        for k in endpoints.indices {
            let i = (first + k) % endpoints.count
            do {
                let data = try await post(query, to: endpoints[i], session)
                if i != first { UserDefaults.standard.set(i, forKey: "overpassServer") }
                return data
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if let e = error as? URLError, [URLError.Code.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(e.code) { throw e }
                failure = error
            }
        }
        throw failure
    }

    private static func post(_ query: String, to endpoint: URL, _ session: URLSession) async throws -> Data {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"   // the rectangle travels in the body, not the URL
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(("data=" + (query.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")).utf8)
        let (data, response) = try await session.data(for: request)
        // Not 200 (429, 504, ...) or a partial answer: nothing is stored, so a tile is never half-saved.
        guard (response as? HTTPURLResponse)?.statusCode == 200, try JSONDecoder().decode(Remark.self, from: data).remark == nil else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
