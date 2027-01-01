import Core
import Diary
import Foundation

/// Fetches OpenStreetMap ways around smoothed trips and matches each trip to them. Runs at the end of each smoothing run,
/// so only while the app is open or the phone is charging. A downloaded map (`MapStore`) is always read first; the servers are for what no
/// downloaded map holds.
enum StreetService {
    /// Free public servers with the same OpenStreetMap data, run by OpenStreetMap volunteers in Europe. Either can be "at capacity"
    /// for a while (owner's phone, 30 Nov: every download refused for days), so each request tries both, starting with the last one
    /// that answered. Every server here sees map rectangles around trips, so only add one the owner would trust with that.
    private static let endpoints = [
        "https://overpass.private.coffee/api/interpreter",   // welcomes any project
        "https://overpass-api.de/api/interpreter",
    ].compactMap(URL.init(string:))
    private struct Remark: Decodable { var remark: String? }   // Overpass reports a server timeout as a remark beside partial data

    static func run(_ diary: Diary) async {
        let detail: String
        do { detail = try await work(diary) }
        catch is CancellationError {
            // Stopped when the app left the screen: log what is left, so the health report shows whether old trips are reached.
            let left = (try? diary.unmatched(version: version)) ?? []
            await Processing.hide(); await Processing.borders(nil)
            await MainActor.run {
                Recorder.shared.log("streets", "stopped, new=\(left.filter(\.fresh).count) incomplete=\(left.filter { !$0.fresh }.count)"); Recorder.shared.flush()
            }
            return
        }
        catch {
            detail = "failed"
            await Processing.failed(.match); await Processing.borders(nil)
        }
        await MainActor.run { Recorder.shared.log("streets", detail); Recorder.shared.flush() }
    }

    /// Old trips that a new version still has to put on the streets.
    static func outdated(_ diary: Diary) throws -> Int { try diary.unmatched(version: version).filter(\.fresh).count }

    private static let version = "\(MapMatcher.version).\(TravelModes.version).\(Coverage.version)"

    static func copyActivity(_ diary: Diary) async throws {
        // CoreMotion keeps activity for 7 days only, so each run copies what is new into the diary for good, before any trip is smoothed: the line needs it.
        let now = Date()
        let since = try diary.meta("activityUntil").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) } ?? .distantPast
        // An hour back, because CoreMotion can date an activity before it is reported; saving replaces by time, so repeats are harmless.
        // The cursor moves only after a query that worked (an empty answer counts), so a failed one is retried while iOS still has the span.
        if let copied = await MotionService.activities(from: max(since.addingTimeInterval(-3600), now.addingTimeInterval(-7 * 86_400)), to: now) {
            try diary.saveActivities(copied)
            try diary.setMeta("activityUntil", String(now.timeIntervalSince1970))
        }
    }

    /// Every trip keeps its own state (`Diary.setMatched`), so no trip ever waits for another one. First all trips this version never
    /// saw, newest first, with the streets already stored: a new trip is on its streets seconds after opening the app. Then downloads
    /// for the trips still missing something, each saved piece by piece, so a run cut short loses nothing and the next one goes on.
    private static func work(_ diary: Diary) async throws -> String {
        let defaults = UserDefaults.standard
        let download = defaults.object(forKey: "downloadStreets") as? Bool ?? true
        let cellular = defaults.object(forKey: "streetsOnCellular") as? Bool ?? true
        let now = Date()
        // A new matcher or classifier version re-matches all history once.
        if try diary.meta("matcherVersion") != version { try diary.clearSegmentHits(); try diary.setMeta("matcherVersion", version) }
        var count = Count()
        // A better `Transit.link` links the rides of all history again, once, with what is stored.
        if try diary.meta("linkVersion") != "2" {
            try diary.setMeta("linkFrom", "0"); try diary.setMeta("linkVersion", "2")
            count.matched += 1   // the map redraws, also when no trip is new
        }

        // A map file that is new here: every trip still missing something looks in it, once.
        let maps = MapStore.files(), names = maps.map { "\($0.region) \($0.date)" }.sorted().joined(separator: ",")
        let arrived = try diary.meta("mapFiles") ?? "" != names
        if arrived, !maps.isEmpty { try diary.mapArrived() }

        // Newest first; a look into a new map that was cut off goes on after the last trip it looked at.
        let looked = try diary.meta("mapFilesAt").flatMap { $0.hasPrefix(names + "@") ? TimeInterval($0.dropFirst(names.count + 1)) : nil } ?? .infinity
        let fresh = try diary.unmatched(version: version).filter { $0.fresh || (arrived && !maps.isEmpty && $0.start.timeIntervalSince1970 < looked) }
        let tally = try Tally(left: fresh.count, job: version, stored: diary.meta("matchTotal"))
        if tally.total > 0 { try diary.setMeta("matchTotal", tally.text(version)) }
        for (i, line) in fresh.enumerated() {
            try Task.checkCancellation()
            await Processing.set(.match, .running(tally.share(i)),
                                 "Trip \((tally.done + i + 1).formatted()) of \(tally.total.formatted()), from \(line.start.formatted(.dateTime.day().month(.wide)))", old: tally.total > 5)
            // Rides first look for their rail line; the streets only of what is not on one, or a train ride would store every town it passes.
            var one = count
            if try await !match(line, diary, nil, maps, tiles: false, &one), !maps.isEmpty {
                one = count
                try await match(line, diary, nil, maps, tiles: true, &one)
            }
            count = one
            if arrived { try diary.setMeta("mapFilesAt", "\(names)@\(line.start.timeIntervalSince1970)") }
        }
        if tally.total > 0 { try diary.setMeta("matchTotal", "") }
        if !maps.isEmpty {
            for tile in try diary.tilesWithoutAreas() {
                try Task.checkCancellation()
                guard let areas = first(maps, { try $0.areas(tile) }) else { continue }
                try saveAreas(areas, tile, diary)
            }
        }
        await Processing.set(.match, .running(nil), "Joining train rides and counting streets")
        try finish(diary, &count)
        if !maps.isEmpty, arrived || !fresh.isEmpty, try await askRides(diary, nil, maps) { count.matched += 1 }
        if arrived { try diary.setMeta("mapFiles", names) }
        await redraw(count)
        await Processing.set(.match, .done, fresh.count == 1 ? "1 trip done" : "\(fresh.count.formatted()) trips done")
        await Processing.set(.download, .running(nil))
        // Before the volunteers' servers, which can be busy for hours: these come from another one.
        if download { try await fetchDistricts(cellular, diary, &count) }

        var backoff = try diary.meta("streetsBackoff").flatMap(TimeInterval.init) ?? 0
        var retryAt = try diary.meta("streetsRetryAt").flatMap(TimeInterval.init) ?? 0, offline = false
        var left = try diary.unmatched(version: version)
        if download, try !left.isEmpty || diary.meta("askFrom")?.isEmpty == false || !diary.tilesWithoutAreas().isEmpty, now.timeIntervalSince1970 >= retryAt {
            // The two newest trips first, the rest in random order: pieces no server ever delivers can't keep the same trips from their turn.
            left = Array(left.prefix(2)) + left.dropFirst(2).shuffled()
            let net = Downloads(session: makeSession(cellular: cellular), coming: await MapStore.shared.coming(having: maps.map(\.region)))
            defer { net.session.finishTasksAndInvalidate() }
            // Rides first ask for their rail line: one request, where their streets can take dozens.
            let rides = try left.filter { try diary.modes(tripStart: $0.start).contains { ridden.contains($0.mode) } }
            let work = rides.map { ($0, false) } + left.map { ($0, true) }
            let need = try Tally(left: left.count, job: version, stored: diary.meta("mapsTotal"))
            try diary.setMeta("mapsTotal", need.text(version))
            for (i, (line, tiles)) in work.enumerated() where !net.offline && net.failures < 3 {
                try Task.checkCancellation()
                await Processing.set(.download, .running(need.share(i * left.count / work.count)),
                                     "\(left.count.formatted()) trips need a map, \(net.pieces.formatted()) map pieces downloaded", old: work.count > 5)
                try await match(line, diary, net, maps, tiles: tiles, &count)
            }
            try diary.setMeta("mapsTotal", "")   // every trip had its turn
            try finish(diary, &count)
            if try await askRides(diary, net, maps) { count.matched += 1 }
            // Borders for progress per place, after every trip: unanswered border requests kept a ride with all its streets stored, and every
            // trip after it, waiting for days. A failure stops them for this run only.
            if !net.offline, net.failures < 3 {
                await Processing.set(.download, .running(nil), "Getting city borders and joining train rides")
                let bare = try diary.tilesWithoutAreas().filter { !net.waits($0) }
                for (i, tile) in bare.enumerated() {
                    await Processing.borders("Getting the borders of your places, \((i + 1).formatted()) of \(bare.count.formatted())", Double(i) / Double(bare.count))
                    do {
                        try saveAreas(await fetchAreas(tile, net.session, diary), tile, diary); net.pieces += 1
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                        break
                    }
                }
                try finish(diary, &count)
                if !bare.isEmpty { await placesChanged() }
                try await fetchDistricts(cellular, diary, &count)
            }
            // Three pieces that every server failed: the servers are struggling, so downloads pause, remembered across launches: 60 s,
            // doubling to 30 min.
            if net.failures >= 3 {
                backoff = min(max(60, backoff * 2), 1800)
                retryAt = Date().timeIntervalSince1970 + backoff
                try diary.setMeta("streetsRetryAt", String(retryAt))
                try diary.setMeta("streetsBackoff", String(backoff))
            } else if net.pieces > 0, backoff > 0 { try diary.setMeta("streetsBackoff", "0") }
            count.tiles = net.pieces; offline = net.offline
            await redraw(count)
        }
        let bare = try !diary.tilesWithoutAreas().isEmpty || diary.meta("districtsWanted")?.isEmpty == false
        await Processing.borders(!bare ? nil : download ? "Some borders and districts still have to come. LifePath tries again the next time you open it."
                                 : "Some borders and districts are missing, because downloading is turned off in Settings.")
        let incomplete = try diary.unmatched(version: version).count
        if incomplete == 0 { await Processing.set(.download, .done, "All maps are in") } else {
            let need = incomplete == 1 ? "1 trip still needs its map." : "\(incomplete.formatted()) trips still need their map."
            let arriving = await MapStore.shared.downloading, waiting = await !MapStore.shared.coming(having: maps.map(\.region)).isEmpty
            let next = arriving ? "The map is downloading. They go on the streets as soon as it is in."
                : download && waiting ? "The map downloads once there is Wi-Fi. They go on the streets as soon as it is in."
                : !download ? "Downloading is turned off in Settings."
                : offline ? "There was no internet to use. It continues the next time you open LifePath."
                : retryAt > Date().timeIntervalSince1970 ? "The map servers are busy. Open LifePath again after \(Date(timeIntervalSince1970: retryAt).formatted(date: .omitted, time: .shortened))."
                : "It continues the next time you open LifePath."
            await Processing.set(.download, .paused, "\(need) \(next)")
        }
        return "tiles=\(count.tiles) matched=\(count.matched) modes=\(count.modes) unsure=\(count.unsure) incomplete=\(incomplete)" + count.walked
    }

    private struct Count {
        var tiles = 0, matched = 0, modes = 0, unsure = 0, walked = ""
    }

    /// The downloads of one run.
    private final class Downloads {
        let session: URLSession
        var pieces = 0, failures = 0, offline = false
        private let coming: [[Double]]   // `MapStore.coming`
        init(session: URLSession, coming: [[Double]]) { self.session = session; self.coming = coming }

        /// Whether this spot is on a map that comes in one file soon.
        func waits(_ lat: Double, _ lon: Double) -> Bool { coming.contains { $0.count == 4 && $0[0] <= lat && lat <= $0[2] && $0[1] <= lon && lon <= $0[3] } }
        func waits(_ t: Tile) -> Bool { let b = t.bounds; return waits((b.minLat + b.maxLat) / 2, (b.minLon + b.maxLon) / 2) }

        /// A failure ends the trip's downloads for this run; it stays incomplete and is tried again.
        func failed(_ error: Error) throws {
            if Task.isCancelled { throw CancellationError() }
            // No usable network (offline, or only mobile data while it is not allowed): stop quietly, the next run tries again.
            if let e = error as? URLError, [URLError.Code.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(e.code) { offline = true }
            else { failures += 1 }
        }
    }

    private static let ridden: Set<TravelMode> = [.train, .tram, .bus, .boat]

    /// Matches one trip with the stored streets, after getting the routes and (`tiles`) the streets it still misses: from a downloaded
    /// map, else with `net` from the servers. Returns whether it now has everything it needs.
    @discardableResult private static func match(_ line: Diary.Unmatched, _ diary: Diary, _ net: Downloads?, _ maps: [MapFile],
                                                 tiles: Bool, _ count: inout Count) async throws -> Bool {
        guard let trip = try Trips.split(diary.points(from: line.start, to: line.end)).first(where: { $0.start == line.start }) else {
            try diary.setMatched(tripStart: line.start, version: version, complete: true)   // no trip any more: nothing to match
            return true
        }
        func keep() throws -> Bool { if line.fresh { try diary.keepLine(tripStart: line.start, version: version) }; return false }
        // Tiles along the path within the matcher's candidate radius, not the whole box: a long diagonal ride would need thousands.
        // The part of a ride already on its route's track needs no streets: two long train rides alone asked for 148 tiles.
        let railed = net == nil && !tiles ? [] : try diary.matches(tripStart: line.start).filter { $0.wayId < 0 }
        var needed = Set<Tile>(), wanted = Set<Tile>()
        for p in trip.points {
            // Rough fixes lie ~150 m off (owner data), not their reported 1-2 km: a 300 m strip, not 88 full tiles per train ride.
            let r = p.kind == .rough ? min(p.hAcc, 300) : min(max(30, 2 * p.hAcc), 1500)
            let dLat = r / 111_320, dLon = r / (111_320 * cos(p.lat * .pi / 180))
            let a = Tile(lat: p.lat - dLat, lon: p.lon - dLon), b = Tile(lat: p.lat + dLat, lon: p.lon + dLon)
            let off = !railed.contains { $0.start <= p.t && p.t <= $0.end }
            for x in a.x...b.x { for y in a.y...b.y { needed.insert(Tile(x: x, y: y)); if off { wanted.insert(Tile(x: x, y: y)) } } }
        }
        var complete = true, going = tiles && net != nil
        // In random order: one piece no server delivers can't keep the others from their turn.
        for tile in try wanted.filter({ try !diary.hasTile($0, version: OSM.version) }).shuffled() {
            try Task.checkCancellation()
            if tiles, let found = first(maps, { try $0.tile(tile) }) {
                try diary.saveTile(tile, ways: found.ways, stops: found.stops, version: OSM.version)
                continue
            }
            guard going, let net, !net.waits(tile) else { complete = false; continue }
            do {
                let fetched = try await fetch(tile, net.session)
                try diary.saveTile(tile, ways: fetched.ways, stops: fetched.stops, version: OSM.version)
                net.pieces += 1
            } catch { complete = false; going = false; try net.failed(error) }
        }
        if line.restored {
            guard complete else { return try keep() }   // half a map would spoil the good line it has
            if line.done {
                try diary.setMeta("coverageDirty", "1")
                try diary.setMatched(tripStart: line.start, version: version, complete: true)
                return true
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
        let unmapped = try needed.filter { try !diary.hasTile($0, version: OSM.version) }
        let activities = try diary.activities(from: trip.start, to: trip.end)
        var modes = TravelModes.settle(TravelModes.classify(trip.points, graph: graph, stops: stopById.values.sorted { $0.id < $1.id },
                                             activities: activities,
                                             mapped: { !unmapped.contains(Tile(lat: $0.lat, lon: $0.lon)) }), points: trip.points, activities: activities)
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
            // are no longer downloaded per tile: central Utrecht's 138 routes were refused again and again). Until a server has
            // answered, the ride stays incomplete: a refused request used to leave it off the rails for good.
            if m == nil, ridden.contains(modes[k].mode), let p = anchored.first, let q = anchored.last {
                if try diary.meta(asked(p, q)) == nil, let found = try await askRoutes(p, q, diary, net, maps) {
                    m = Transit.match(anchored, routes: found) ?? Transit.match(piece, routes: found)
                }
                if try diary.meta(asked(p, q)) == nil { complete = false }
            }
            guard !piece.isEmpty, let m else { continue }
            modes[k].mode = m.route.mode
            modes[k].confidence = max(modes[k].confidence, 0.9)
            let a = modes[k].start, z = modes[k].end
            let s = Transit.placed(Transit.stretch(m.route, from: m.from, to: m.to, start: a, end: z), on: m.route, &modes, k, trip.points,
                                   before: around.last { $0.t < a && $0.kind != .rough }, after: around.first { $0.t > z && $0.kind != .rough })
            matches.removeAll { $0.start <= s.end && $0.end >= s.start }
            matches.append(s)
        }
        if line.restored, !complete { return try keep() }
        modes.removeAll { $0.end < $0.start }
        for w in try diary.ways(ids: matches.map(\.wayId).filter { $0 < 0 }) { byId[w.id] = w }
        try Task.checkCancellation()   // the days recount and the linking below must follow every saved match
        // Before the trip counts as done: a run stopped before `finish` leaves its rides to the next one.
        let link = try diary.meta("linkFrom").flatMap(TimeInterval.init) ?? .infinity
        if trip.start.timeIntervalSince1970 < link { try diary.setMeta("linkFrom", String(trip.start.timeIntervalSince1970)) }
        // The days' distances are counted again from the earliest trip matched since the last count (`DayService`).
        let recount = try diary.meta("streetsUntil").flatMap(TimeInterval.init) ?? .infinity
        if trip.start.timeIntervalSince1970 < recount { try diary.setMeta("streetsUntil", String(trip.start.timeIntervalSince1970)) }
        try diary.saveMatches(tripStart: trip.start, matches, modes: modes, hits: Coverage.hits(matches, modes: modes, graph: graph))
        // The cached line now follows the matched streets and rails (the map draws only the cache for finished trips).
        let smooth = Dictionary(try diary.smoothed(from: trip.start, to: trip.end).map { ($0.t, (lat: $0.lat, lon: $0.lon)) },
                                uniquingKeysWith: { a, _ in a })
        try diary.replaceTripLine(TripLines.snapped(trip, smoothed: smooth, matches: matches, ways: byId, modes: modes))
        try diary.setMatched(tripStart: trip.start, version: version, complete: complete)
        count.matched += 1
        count.modes += modes.count
        count.unsure += modes.filter { $0.confidence < TravelModes.confident }.count
        return complete
    }

    /// After a round of matching: rides cut by signal gaps are linked across trips, and the street tally is brought up to date.
    private static func finish(_ diary: Diary, _ count: inout Count) throws {
        let from = try diary.meta("linkFrom").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) }   // set by `match`, cleared once linked
        let dirty = try !["", "0"].contains(diary.meta("coverageDirty") ?? "")   // days were deleted: count streets again without them
        // 0.9.52 counted places over the whole municipality, which is not the town you know: counted once more as before.
        let recount = try diary.meta("countedFrom") ?? "" != ""
        guard from != nil || dirty || recount else { return }
        // Rides cut into pieces by signal gaps or long station stops, linked across trips (looks back 3 h, so a ride still going links later).
        if let from {
            // Rides still off the rails are asked for by `askRides`, once downloads run.
            let open = try linkRides(diary, from: from).filter { try $0.ends.contains { try diary.meta(asked($0.0, $0.1)) == nil } }.map(\.start.timeIntervalSince1970)
            let earlier = try diary.meta("askFrom").flatMap(TimeInterval.init)
            if let first = (open + [earlier].compactMap { $0 }).min() { try diary.setMeta("askFrom", String(first)) }
            try diary.setMeta("linkFrom", "")
        }
        try Task.checkCancellation()
        // After a restore, until most of the street map is back, the count from the backup stays: only the streets you took are there, so all would seem walked.
        guard try diary.unmatched(version: version).filter(\.restored).count * 10 <= diary.tripSpans().count else { return }
        try diary.setMeta("coverageDirty", "counting")   // a count cut off starts again in the next run
        // shortcut: every downloaded street is counted again after each run that matched or fetched, upgrade to per-tile if the run time shows it
        let hits = Dictionary(grouping: try diary.segmentHitsDated(), by: \.hit.wayId)
        let areas = try diary.areas(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180)
        var coverage = CoverageResult(onFoot: 0, withBike: 0, total: 0)
        // Progress per city and neighbourhood, for both counting rules so the cycling setting switches at once.
        var places: [Bool: [Int64: AreaProgress]] = [:], covered: [Bool: [String: Date]] = [:]
        try diary.countableWays { ways in
            let passed = ways.flatMap { hits[$0.id] ?? [] }
            let r = Coverage.streets(ways: ways, hits: passed.map(\.hit))
            coverage.onFoot += r.onFoot; coverage.withBike += r.withBike; coverage.total += r.total
            for bike in [false, true] {
                try Task.checkCancellation()
                let p = Coverage.progress(ways: ways, hits: passed, areas: areas, bike: bike)
                for a in p.areas {
                    var sum = places[bike]?[a.areaId] ?? AreaProgress(areaId: a.areaId, covered: 0, total: 0)
                    sum.covered += a.covered; sum.total += a.total
                    places[bike, default: [:]][a.areaId] = sum
                }
                covered[bike, default: [:]].merge(p.covered) { a, _ in a }
            }
        }
        try diary.saveCoverage(coverage)
        for bike in [false, true] { try diary.saveProgress(Array((places[bike] ?? [:]).values), covered: covered[bike] ?? [:], bike: bike) }
        let total = (places[true] ?? [:]).mapValues(\.total), seen = Set((try diary.meta("districtsAsked") ?? "").split(separator: ","))
        let waiting = try diary.tilesWithoutAreas().map(\.bounds)   // a town with borders still to come may get its districts from the map
        let bare = Areas.cities(in: areas).filter { city in
            !waiting.contains { city.contains(lat: ($0.minLat + $0.maxLat) / 2, lon: ($0.minLon + $0.maxLon) / 2) }
        }.filter {
            total[$0.id] != nil && !seen.contains("\($0.id)") && DutchDistricts.url($0, finer: false) != nil && Areas.lacksDistricts($0, in: areas, total: total)
        }
        try diary.setMeta("districtsWanted", bare.map { String($0.id) }.joined(separator: ","))
        if recount { try diary.setMeta("countedFrom", "") }
        if try diary.meta("coverageDirty") == "counting" { try diary.setMeta("coverageDirty", "0") }   // else days were deleted meanwhile
        count.walked = " walked=\(coverage.onFoot)/\(coverage.total)"
    }

    /// The map redraws on the matched streets.
    private static func redraw(_ count: Count) async {
        guard count.matched > 0 else { return }
        await MainActor.run { NotificationCenter.default.post(name: SmoothingService.linesChanged, object: nil) }
    }

    /// Train, tram and metro pieces that no trip could snap alone, from 3 h before `from` on, linked into rides (`Transit.link`);
    /// each trip keeps its share of the ride's track, so its line follows the rails across the gap too. Returns the rides that stay
    /// off the rails, with their first and last platform: a piece's own ends often lie between two stations. Two pairs of ends when you
    /// last stood somewhere else than the last precise fix.
    @discardableResult private static func linkRides(_ diary: Diary, from: Date) throws -> [(start: Date, ends: [(FilteredPoint, FilteredPoint)])] {
        var open: [(start: Date, ends: [(FilteredPoint, FilteredPoint)])] = []
        var run: [Transit.Piece] = [], owner: [(trip: Trip, seq: Int)] = []
        var previous: Date?   // end of the last piece that may still be joined; nil after a real walk
        var hits: [(hit: SegmentHit, tripStart: Date)]?
        // One run of joined pieces at a time: only a run can link, and it reads only the rail routes around it (the whole
        // history is linked once after an update, so nothing may load every route or every ride at once).
        func flush() throws {
            defer { run = []; owner = [] }
            guard !run.isEmpty else { return }
            let lat = run.flatMap { $0.points.map(\.lat) }, lon = run.flatMap { $0.points.map(\.lon) }
            // shortcut: rail only, where tunnels and carriages cut rides; upgrade if bus rides show the same gaps
            let routes = try diary.routes(minLat: lat.min()! - 0.01, maxLat: lat.max()! + 0.01, minLon: lon.min()! - 0.01, maxLon: lon.max()! + 0.01)
                .filter { $0.mode == .train || $0.mode == .tram }
            let linked = Transit.link(run, routes: routes), done = Set(linked.map(\.piece))
            let missing = try run.indices.contains { k in
                guard !done.contains(k) else { return false }
                let a = run[k].points[0].t, z = run[k].points.last!.t
                return try !diary.matches(tripStart: owner[k].trip.start).contains { $0.wayId < 0 && $0.start <= z && $0.end >= a }
            }
            if missing {
                let p = run[0].lead ?? run[0].points[0], q = run.last!.tail ?? run.last!.points.last!
                let a = run[0].stoodBefore ?? p, z = run.last!.stoodAfter ?? q
                let same = Geo.distance(p.lat, p.lon, a.lat, a.lon) <= 150 && Geo.distance(q.lat, q.lon, z.lat, z.lon) <= 150
                open.append((run[0].points[0].t, same ? [(p, q)] : [(p, q), (a, z)]))
            }
            guard !linked.isEmpty else { return }
            if hits == nil { hits = try diary.segmentHitsDated() }
            for (start, shares) in Dictionary(grouping: linked, by: { owner[$0.piece].trip.start }) {
                let trip = owner[shares[0].piece].trip
                var modes = try diary.modes(tripStart: start), matches = try diary.matches(tripStart: start)
                for share in shares {
                    var s = share.stretch
                    if let k = modes.firstIndex(where: { $0.seq == owner[share.piece].seq }) {
                        modes[k].mode = share.mode; modes[k].confidence = max(modes[k].confidence, 0.9)
                        if let r = routes.first(where: { $0.id == -s.wayId }) {   // only the ends of the whole ride: its pieces follow on each other
                            let first = !linked.contains { $0.piece == share.piece - 1 && $0.stretch.wayId == s.wayId && $0.stretch.toM == s.fromM }
                            let last = !linked.contains { $0.piece == share.piece + 1 && $0.stretch.wayId == s.wayId && $0.stretch.fromM == s.toM }
                            s = Transit.placed(s, on: r, &modes, k, trip.points, before: first ? run[share.piece].lead : nil, after: last ? run[share.piece].tail : nil)
                        }
                    }
                    matches.removeAll { $0.start <= s.end && $0.end >= s.start }
                    matches.append(s)
                }
                modes.removeAll { $0.end < $0.start }
                try diary.saveMatches(tripStart: start, matches, modes: modes, hits: Set(hits!.filter { $0.tripStart == start }.map(\.hit)))
                let ways = Dictionary(try diary.ways(ids: matches.map(\.wayId)).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let smooth = Dictionary(try diary.smoothed(from: trip.start, to: trip.end).map { ($0.t, (lat: $0.lat, lon: $0.lon)) },
                                        uniquingKeysWith: { a, _ in a })
                try diary.replaceTripLine(TripLines.snapped(trip, smoothed: smooth, matches: matches, ways: ways, modes: modes))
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
                let lead = try diary.points(from: since, to: first.t).filter { $0.t < first.t && $0.hAcc <= 50 }
                let tail = try diary.points(from: last.t, to: until).filter { $0.t > last.t && $0.hAcc <= 50 }
                run.append(Transit.Piece(points: points, walkBefore: before, walkAfter: after, joins: joins, lead: lead.last, tail: tail.first,
                                         stoodBefore: Transit.stood(lead), stoodAfter: Transit.stood(tail.reversed())))
                owner.append((trip, m.seq))
                previous = points.last!.t
            }
        }
        try flush()
        return open
    }

    /// Asks for the routes between the platforms of rides still off the rails (`linkRides`), then links them again.
    private static func askRides(_ diary: Diary, _ net: Downloads?, _ maps: [MapFile]) async throws -> Bool {
        guard let from = try diary.meta("askFrom").flatMap(TimeInterval.init).map({ Date(timeIntervalSince1970: $0) }) else { return false }
        var waiting: Date?, found = false
        for ride in try linkRides(diary, from: from) {
            for (p, q) in ride.ends where try diary.meta(asked(p, q)) == nil {
                found = try await askRoutes(p, q, diary, net, maps) != nil || found
                if try diary.meta(asked(p, q)) == nil { waiting = min(waiting ?? ride.start, ride.start) }
            }
        }
        if found { try linkRides(diary, from: from) }
        try diary.setMeta("askFrom", waiting.map { String($0.timeIntervalSince1970) } ?? "")
        return found
    }

    /// Answered once, a ride's two ends are never asked again.
    private static func asked(_ p: FilteredPoint, _ q: FilteredPoint) -> String {
        "ride \(Int(p.lat * 1e3)),\(Int(p.lon * 1e3)),\(Int(q.lat * 1e3)),\(Int(q.lon * 1e3))"
    }

    /// The routes serving both ends of a ride, stored; nil when there are none, or when nobody could answer (then `asked` stays unset).
    private static func askRoutes(_ p: FilteredPoint, _ q: FilteredPoint, _ diary: Diary, _ net: Downloads?, _ maps: [MapFile]) async throws -> [Route]? {
        let found: [Route]
        if let file = first(maps, { try $0.routes(from: (p.lat, p.lon), to: (q.lat, q.lon)) }) { found = file }
        else if let net, !net.offline, net.failures < 3, !(net.waits(p.lat, p.lon) && net.waits(q.lat, q.lon)) {
            do {
                found = try OSM.parseRoutes(await post(OSM.rideRoutesQuery(from: (p.lat, p.lon), to: (q.lat, q.lon)), net.session)).routes
                if !found.isEmpty { net.pieces += 1 }
            } catch { try net.failed(error); return nil }
        } else { return nil }
        if !found.isEmpty { try diary.saveRoutes(found) }
        try diary.setMeta(asked(p, q), "1")
        return found.isEmpty ? nil : try diary.routes(ids: found.map(\.id))   // as stored: a route in use keeps its older track
    }

    /// The first downloaded map that has the answer; a map that can't be read is passed over, so the servers are asked instead.
    private static func first<T>(_ maps: [MapFile], _ read: (MapFile) throws -> T?) -> T? {
        for m in maps { if let found = try? read(m) { return found } }
        return nil
    }

    private static func saveAreas(_ areas: [Area], _ tile: Tile, _ diary: Diary) throws {
        let stored = try diary.storedAreas(areas.map(\.id))
        try diary.saveAreas(areas.filter { stored[$0.id] != AreaLabel(level: $0.level, name: $0.name) }, tile: tile)
        try diary.setMeta("coverageDirty", "1")   // the percentages per place are counted again with it
    }

    /// Only a map rectangle, or the two rounded ends of a ride, leaves the phone: no cookies, no cache, nothing but the User-Agent.
    private static func makeSession(cellular: Bool) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.allowsCellularAccess = cellular
        c.waitsForConnectivity = false         // no usable network fails at once and is skipped quietly, no waiting radio
        c.timeoutIntervalForRequest = 45       // answers took 10-30 s in tests; a stuck server must not eat a short visit to the app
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
        let answer = try await post(OSM.areaQuery(minLat: b.minLat, minLon: b.minLon, maxLat: b.maxLat, maxLon: b.maxLon), session)
        var index = try OSM.parseAreas(answer)
        if !index.doubts.isEmpty { index = try OSM.parseAreas(answer, holding: await post(OSM.pointsQuery(index.doubts), session)) }
        let stored = try diary.storedAreas(Array(index.missing.keys))
        let needed = index.missing.filter { stored[$0.key] != $0.value }
        guard !needed.isEmpty else { return index.areas }
        return try index.areas + OSM.parseAreas(await post(OSM.areaGeometryQuery(ids: needed.keys.sorted()), session), known: needed).areas
    }

    /// The official districts of each Dutch town that has none on the map, asked once (`DutchDistricts`), then counted.
    private static func fetchDistricts(_ cellular: Bool, _ diary: Diary, _ count: inout Count) async throws {
        let wanted = try (diary.meta("districtsWanted") ?? "").split(separator: ",")
        guard !wanted.isEmpty else { return }
        let session = makeSession(cellular: cellular)
        defer { session.finishTasksAndInvalidate() }
        let cities = try diary.areas(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180).filter { wanted.contains("\($0.id)") }
        var asked = false, came = false
        for (i, city) in cities.enumerated() {
            await Processing.borders("Getting the districts of \(city.name)", Double(i) / Double(cities.count))
            do {
                var found: [Area] = []
                for finer in [false, true] where found.count < 2 {
                    guard let url = DutchDistricts.url(city, finer: finer) else { break }
                    let (data, response) = try await session.data(from: url)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    found = try DutchDistricts.parse(data, city: city)
                }
                try diary.saveAreas(found)
                try diary.setMeta("districtsAsked", (diary.meta("districtsAsked") ?? "") + "\(city.id),")
                asked = true
                if !found.isEmpty { came = true }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                break   // the next run asks again
            }
        }
        guard asked else { return }
        // Also when none came: `finish` then no longer counts the town as waiting.
        try diary.setMeta("coverageDirty", "1")
        await Processing.borders("Counting the streets of your places", 1)
        try finish(diary, &count)
        if came { await placesChanged() }
    }

    private static func placesChanged() async { await MainActor.run { NotificationCenter.default.post(name: DayService.changed, object: nil) } }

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
