import Core
import Diary
import MapKit
import SwiftUI

enum LineColour: String, CaseIterable { case plain = "One colour", date = "By age", speed = "By speed" }

/// What the map shows filling up: walked streets lit, or fog cleared where you have been.
enum MapMode: String, CaseIterable {
    case streets = "Streets", fog = "Fog", heat = "Heat"
    var symbol: String { switch self { case .streets: "road.lanes"; case .fog: "cloud.fog"; case .heat: "flame" } }
}

/// How much Apple's map names. Streets and towns always have a name on the standard map: Apple has no switch for those.
enum MapLabels: String, CaseIterable {
    case few = "Few", some = "Some", all = "All"
    var filter: MKPointOfInterestFilter {
        switch self {
        case .few: .excludingAll
        case .some: MKPointOfInterestFilter(including: [.airport, .beach, .castle, .hospital, .landmark, .library, .marina, .museum, .nationalMonument, .nationalPark,
                                                        .park, .publicTransport, .stadium, .theater, .university, .zoo])
        case .all: .includingAll
        }
    }
}

struct MapLine: Sendable {
    var key: String           // trip start, segment, rough flag, tolerance and a content hash: equal keys draw the same line
    var rough: Bool           // a stretch of rough fixes, drawn thin and dashed
    var rect: MKMapRect       // around it, worked out while loading so that showing it costs the main thread nothing
    var coords: [(lat: Double, lon: Double)]
    var speeds: [Double]      // per coord, unknowns filled with the trip median
    var modes: [TravelMode?]  // per coord; nil: unsure or unknown
    var locations: [Double]   // per coord, 0...1 along the line, for the speed gradient
    var dateFraction: Double  // trip start within the time range
    var levels: [Int] = []    // per coord, the thickness up to the next one (`Bundles`); empty: one pass
    var zoom: Int?            // a thicker stretch (`Bundles`): the zoom it belongs to, see `LinesContent.zoom`; nil: at every zoom
    var importance: [Double] = []   // Visvalingam area per coord (m²): drawn when above the screen's pixel², so shapes never jump
}

struct MapData: Sendable {
    var generation = 0
    var area: MapArea               // what is loaded: well beyond the screen, so lines are there before you reach them
    var street = false              // loaded with place outlines
    var changed = true              // false: only the area moved, the diary and the options stayed the same
    var thickKey = 0                // the lines the thicker stretches were worked out from; 0: not from these lines
    var rect: MKMapRect { MKMapRect(x: area.box.minX, y: area.box.minY, width: area.box.maxX - area.box.minX, height: area.box.maxY - area.box.minY) }
    var lines: [MapLine] = []
    var heatLines: [(key: String, coords: [(lat: Double, lon: Double)])] = []   // every cached trip in the region, in Heat mode
    var heatPlaces: [(lat: Double, lon: Double, count: Double)] = []   // visits plus hours in the period
    var heatMax = 0.0                                                           // the hottest spot: a place anywhere, or the busiest cell at this zoom
    var places: [Place] = []                    // every pin visible at the end of the range
    var outlines: [Int64: Set<PlaceCell>] = [:] // their regions, at street zoom only
    var fog: [(key: String, stroke: FogStroke)] = []   // what clears the fog, in Fog mode
    var fogFills: [FogFill] = []                       // closed pockets (narrow strips, city blocks no street crosses), cleared whole
    var today: (distance: Double, steps: Int?, newStreets: Int)?
    var walked: (covered: Int, total: Int)?     // the tally; nil before the first coverage run
    var bike = false                            // whether the tally counted cycling
}

/// The neighbourhood (or city) under the map centre and its progress.
struct Here: Sendable, Equatable {
    var name: String
    var cityId: Int64
    var covered: Int, total: Int
    var share: Double { total > 0 ? Double(covered) / Double(total) : 0 }
}

enum TimeFilter: String, CaseIterable {
    case today = "Today", week = "Week", month = "Month", year = "Year", all = "All", custom = "Custom", off = "Off"
}

/// The period and its custom dates are remembered across launches (saved by `MapScreen`); first launch shows all time.
struct MapOptions: Equatable {
    var filter = TimeFilter(rawValue: UserDefaults.standard.string(forKey: "period") ?? "") ?? .all
    var customFrom = MapOptions.stored("customFrom")
    var customTo = MapOptions.stored("customTo")
    static func stored(_ key: String) -> Date { let t = UserDefaults.standard.double(forKey: key); return t > 0 ? Date(timeIntervalSince1970: t) : Date() }
    var recorded = false
    var mode = MapMode.streets
    var thicker = true   // Streets: thicker the more often you passed
    var slowTrips = true, fastTrips = true   // by top speed (`TripLines.topSpeed`) under / from 40 km/h, in every map mode

    func range(now: Date) -> (from: Date, to: Date) {
        let cal = Calendar.current, today = cal.startOfDay(for: now)
        switch filter {
        case .today: return (today, now)
        case .week: return (cal.date(byAdding: .day, value: -6, to: today)!, now)
        case .month: return (cal.date(byAdding: .month, value: -1, to: today)!, now)
        case .year: return (cal.date(byAdding: .year, value: -1, to: today)!, now)
        case .all: return (.distantPast, now)
        case .off: return (now, now)
        case .custom:
            let a = cal.startOfDay(for: min(customFrom, customTo)), b = cal.startOfDay(for: max(customFrom, customTo))
            return (a, cal.date(byAdding: .day, value: 1, to: b)!)
        }
    }
}

/// Loads lines and heat for the visible region, off the main actor, only while the map is on screen.
@MainActor @Observable final class MapLoader {
    var options = MapOptions()
    private(set) var data: MapData?
    private(set) var here: Here?   // the area under the map centre, for the place chip
    @ObservationIgnored private var region: MKCoordinateRegion?
    @ObservationIgnored private var width = 0.0
    @ObservationIgnored private var still = true      // the map stands still
    @ObservationIgnored private var active = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastLoad = Date.distantPast
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var loading = false   // a load is running
    @ObservationIgnored private var again = false     // new data came in meanwhile
    @ObservationIgnored private var pending: MapArea?                 // what the running load brings; nil while it still waits
    @ObservationIgnored private var changed = true                    // the diary or the options changed since the last load shown
    @ObservationIgnored private var shownOptions: MapOptions?
    @ObservationIgnored private var settling: Task<Void, Never>?

    private struct Query: Sendable {
        var minLat, maxLat, minLon, maxLon: Double
        var from, to: Date
        var recorded, street: Bool
        var mode: MapMode
        var bike: Bool
        var metresPerPoint: Double   // the finest of this zoom step
        var area: MapArea
        var places: [Place]   // in memory, refreshed by each places run; the loader never reads them per pan
        var slow = true, fast = true, thicker = true

        /// A trip shows when its side of 40 km/h is on; an unknown top speed (-1) always shows.
        func keep(_ topSpeed: Double) -> Bool { topSpeed < 0 || (topSpeed < 40 / 3.6 ? slow : fast) }
    }

    private nonisolated static let budget = 400_000   // vertices per load and points per read chunk: memory guards that coarsen, never drop a trip

    func setActive(_ on: Bool) {
        active = on
        if on { reload() } else { task?.cancel(); task = nil; loading = false; liveTask?.cancel(); liveTask = nil; settling?.cancel() }
    }

    /// New data for the same view: a running load finishes first. Starting over each time kept a new view empty while trips were processed.
    func dataChanged() { if loading { again = true } else { reload() } }

    /// New points were saved: redraw at most every 15 s, only while on screen.
    func pointsSaved() {
        guard active, liveTask == nil else { return }
        let wait = max(0, 15 - Date().timeIntervalSince(lastLoad))
        liveTask = Task {
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            liveTask = nil
            dataChanged()
        }
    }

    /// Called for every step of a moving map too: the next part loads before you reach the edge of what is there.
    func regionChanged(_ r: MKCoordinateRegion, width w: Double, still: Bool) {
        region = r; width = w; self.still = still
        guard active, w > 0 else { return }
        follow()
        if still { settle() }
    }

    /// Loads around the screen when it nears the edge of what is loaded, and once the map stands still at another zoom.
    private func follow() {
        guard let r = region else { return }
        let view = Self.box(r)
        if let d = data, !changed, still ? d.area.covers(view, width: width, closest: closest) && d.street == Self.street(r) : d.area.holds(view) { return }
        if loading {   // a load that still brings what is on screen goes on, however far the map moves meanwhile
            guard let p = pending, !p.holds(view, margin: 0) || (still && p.step != MapArea.step(view, width: width, closest: closest)) else { return }
        }
        start(wait: true)
    }

    func reload() { changed = true; start(wait: false) }

    /// Streets keep one shape up close; Fog and Heat go on in detail.
    private var closest: Int { options.mode == .streets ? Bundles.closest : .min }

    private static func street(_ r: MKCoordinateRegion) -> Bool { r.span.latitudeDelta * 111_000 < 2000 }

    // shortcut: no antimeridian wrap; fine unless the owner maps across 180°
    private static func box(_ r: MKCoordinateRegion) -> MapArea.Box {
        func x(_ lon: Double) -> Double { (lon + 180) / 360 * MapArea.world }
        func y(_ lat: Double) -> Double { MKMapPoint(CLLocationCoordinate2D(latitude: max(-85, min(85, lat)), longitude: 0)).y }
        let c = r.center, s = r.span
        return MapArea.Box(minX: x(c.longitude - s.longitudeDelta / 2), minY: y(c.latitude + s.latitudeDelta / 2),
                           maxX: x(c.longitude + s.longitudeDelta / 2), maxY: y(c.latitude - s.latitudeDelta / 2))
    }

    private func query(_ r: MKCoordinateRegion) -> Query {
        // The area already there while it will do: which lines run together depends a little on what is loaded.
        let view = Self.box(r), kept = data?.area, range = options.range(now: Date())
        let area = kept?.covers(view, width: width, closest: closest) == true ? kept! : MapArea(around: view, width: width, closest: closest)
        let a = MKMapPoint(x: area.box.minX, y: area.box.maxY).coordinate, b = MKMapPoint(x: area.box.maxX, y: area.box.minY).coordinate
        let metresPerPoint: Double = pow(2, Double(area.step - 1)) / pointsPerMetre((a.latitude + b.latitude) / 2)
        return Query(minLat: a.latitude, maxLat: b.latitude, minLon: a.longitude, maxLon: b.longitude,
                     from: range.from, to: range.to, recorded: options.recorded, street: Self.street(r),
                     mode: options.mode, bike: UserDefaults.standard.bool(forKey: "countCycling"), metresPerPoint: metresPerPoint, area: area,
                     places: PlaceService.shared.places, slow: options.slowTrips, fast: options.fastTrips, thicker: options.thicker)
    }

    private func start(wait: Bool) {
        task?.cancel()
        guard active, region != nil, width > 0 else { return }
        lastLoad = Date()
        loading = true; again = false; pending = nil
        task = Task {
            if wait { do { try await Task.sleep(for: .milliseconds(150)) } catch { return } }   // a fast pan or zoom counts once
            guard let diary = Recorder.shared.readDiary, let r = region else { loading = false; return }   // locked before first unlock
            let q = query(r), wanted = options, fresh = changed
            pending = q.area; changed = false
            let work = Task.detached(priority: .userInitiated) { try MapLoader.load(diary, q) }
            let result = await withTaskCancellationHandler { try? await work.value } onCancel: { work.cancel() }
            // The load that replaced this one is running: it must know that this one never showed the new data.
            guard !Task.isCancelled else { changed = changed || fresh; return }
            guard var out = result else { changed = changed || fresh; loading = false; return }
            out.changed = fresh
            let old = shownOptions == wanted ? data : nil   // what else is on the map stays until its successor is ready
            if q.mode == .fog { out.fogFills = old?.fogFills ?? [] }
            if q.mode == .streets, !q.recorded, q.thicker { await thicken(&out, q, old: old) }
            guard !Task.isCancelled else { changed = changed || fresh; return }
            loading = false; pending = nil; shownOptions = wanted
            show(out)
            settle()
            if again { reload() } else { follow() }
        }
    }

    private func show(_ d: MapData) {
        generation += 1
        data = d
        data?.generation = generation
    }

    /// Adds the thicker streets. When they take long the trips themselves show first, with the thicker streets already there.
    private func thicken(_ out: inout MapData, _ q: Query, old: MapData?) async {
        let lines = out.lines, thick = old?.lines.filter { $0.zoom != nil } ?? []
        var h = Hasher()
        for l in lines { h.combine(l.key) }
        for v in [q.area.box.minX, q.area.box.minY, q.area.box.maxX, q.area.box.maxY, Double(q.area.step)] { h.combine(v) }
        out.thickKey = h.finalize()
        if let old, old.thickKey == out.thickKey { out.lines += thick; return }   // the same trips: nothing to work out again
        let work = Task.detached(priority: .userInitiated) { MapLoader.bundled(lines, q) }
        var plain = out
        plain.thickKey = 0; plain.lines += thick
        let first = plain
        let early = Task {
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { show(first) }
        }
        out.lines = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel(); early.cancel() }
        early.cancel()
    }

    /// Once the map stands still: the name for the chip, and in Fog the closed pockets around the screen. Those need a fine grid,
    /// too much work for the whole loaded area; pockets found before stay.
    private func settle() {
        settling?.cancel()
        guard active, let r = region else { return }
        let strokes = options.mode == .fog && shownOptions == options ? data?.fog ?? [] : []
        settling = Task {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let diary = Recorder.shared.readDiary else { return }
            let bike = UserDefaults.standard.bool(forKey: "countCycling"), lat = r.center.latitude, lon = r.center.longitude
            let found = await Task.detached(priority: .userInitiated) { try? MapLoader.locate(diary, lat: lat, lon: lon, bike: bike) }.value
            guard !Task.isCancelled else { return }
            if found != here { here = found }
            guard !strokes.isEmpty else { return }
            let b = Self.fogBox(r)
            let fills = await Task.detached(priority: .userInitiated) { try? MapLoader.pockets(diary, strokes.map(\.stroke), b) }.value
            guard !Task.isCancelled, let fills, var d = data else { return }
            let inside: (FogFill) -> Bool = { f in f.rects.allSatisfy { $0.minLat >= b.minLat && $0.maxLat <= b.maxLat && $0.minLon >= b.minLon && $0.maxLon <= b.maxLon } }
            let before = d.fogFills.filter(inside)
            let same = before.count == fills.count && zip(before, fills).allSatisfy { x, y in x.rects.elementsEqual(y.rects, by: { $0 == $1 }) }
            if same { return }
            d.fogFills = d.fogFills.filter { !inside($0) } + fills
            d.changed = false
            show(d)
        }
    }

    private nonisolated static func locate(_ diary: Diary, lat: Double, lon: Double, bike: Bool) throws -> Here? {
        let found = Areas.locate(lat: lat, lon: lon, in: try diary.areas(minLat: lat, maxLat: lat, minLon: lon, maxLon: lon))
        let progress = Dictionary(try diary.areaProgress(bike: bike).map { ($0.areaId, $0) }, uniquingKeysWith: { a, _ in a })
        guard let city = found.city, let a = found.neighbourhood, let p = progress[a.id] ?? progress[city.id] else { return nil }
        return Here(name: progress[a.id] != nil ? a.name : city.name, cityId: city.id, covered: p.covered, total: p.total)
    }

    private nonisolated static func pockets(_ diary: Diary, _ strokes: [FogStroke], _ b: (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double)) throws -> [FogFill] {
        // Past 50 km a city block is about a screen point: its streets are not worth reading.
        let ways = (b.maxLat - b.minLat) * 111_320 > 50_000 ? []
            : try diary.ways(minLat: b.minLat, maxLat: b.maxLat, minLon: b.minLon, maxLon: b.maxLon).filter { $0.kind != .ferry && $0.kind != .rail }   // nobody walks the tracks: they don't keep a gap foggy
        var stored: [Tile: Bool] = [:]
        return Fog.enclosedGaps(strokes, minLat: b.minLat, maxLat: b.maxLat, minLon: b.minLon, maxLon: b.maxLon, ways: ways.map(\.coords)) { lat, lon in
            guard !ways.isEmpty else { return false }
            let t = Tile(lat: lat, lon: lon)
            if let known = stored[t] { return known }
            let known = (try? diary.hasTile(t, version: OSM.version)) ?? false
            stored[t] = known
            return known
        }
    }

    private nonisolated static func load(_ diary: Diary, _ q: Query) throws -> MapData {
        var out = MapData(area: q.area, street: q.street)
        let modesByTrip = q.mode == .fog ? try diary.modes(from: q.from, to: q.to) : [:]   // one read for every trip in range
        var trips: [(coords: [(lat: Double, lon: Double)], speeds: [Double], modes: [TravelMode?], start: Date, segment: Int, rough: Bool)] = []
        var after = q.from.addingTimeInterval(-0.001)   // reads are `t > after`: keep a point exactly at `from`
        // Trips up to the cache's end come from the trip-line cache (snapped, 3 m detail) at every zoom, so a line is the same data
        // whatever the zoom; points resume where those trips end, never mid-trip.
        if !q.recorded, let until = try diary.tripLinesUntil() {
            let cached = try diary.tripLines(minLat: q.minLat, maxLat: q.maxLat, minLon: q.minLon, maxLon: q.maxLon, from: q.from, to: min(until, q.to))
            // shortcut: cached lines carry no rough flag and draw solid; upgrade when stage 3 stores rail-matched lines
            // Cached lines are simplified, so a point has no index in the trip: the whole line takes the trip's longest confident mode.
            trips = try cached.filter { q.keep($0.topSpeed) }.map { c in
                let mode = MapColors.dominantMode(modesByTrip[c.start] ?? [])
                return (coords: c.coords.map { (lat: $0.lat, lon: $0.lon) }, speeds: MapColors.filledSpeeds(c.coords.map(\.speed)),
                        modes: [TravelMode?](repeating: mode, count: c.coords.count), start: c.start, segment: 0, rough: false)
            }
            // From the last cached point itself: it links the live line to the cached one (up to 2.4 km stayed undrawn in a train).
            after = max(after, min(until, q.to), cached.map(\.end).max() ?? after).addingTimeInterval(-0.001)
        }
        let tripsAfter = after
        var ways: [Int64: Way] = [:]   // the streets confident stretches use, each read once
        func add(_ split: [Trip]) throws {
            for trip in split {
                try Task.checkCancellation()
                // shortcut: a trip not yet cached is judged on the points read in this region; the cache judges the whole trip
                guard q.keep(TripLines.topSpeed(trip.points)) else { continue }
                var coords = trip.points.map { (lat: $0.lat, lon: $0.lon) }
                if !q.recorded {
                    let smooth = try diary.smoothed(from: trip.start, to: trip.end)
                    let byT = Dictionary(smooth.map { ($0.t, (lat: $0.lat, lon: $0.lon)) }, uniquingKeysWith: { a, _ in a })
                    for (i, p) in trip.points.enumerated() where p.kind != .rough { if let s = byT[p.t] { coords[i] = s } }   // rough points stay raw
                }
                var speeds = MapColors.filledSpeeds(trip.points.map(\.speed))
                var rough = trip.points.map { $0.kind == .rough }
                var modes = MapColors.pointModes(modesByTrip[trip.start] ?? [], times: trip.points.map(\.t))   // the trip's, recorded or matched
                if !q.recorded {
                    let stretches = try diary.matches(tripStart: trip.start).filter { $0.confidence >= MapMatcher.confident }
                    let missing = Set(stretches.map(\.wayId)).filter { ways[$0] == nil }
                    if !missing.isEmpty { for w in try diary.ways(ids: Array(missing)) { ways[w.id] = w } }
                    // Confident stretches draw along their street, rail or ferry line, solid even when the fixes were rough; vertices borrow the nearest fix's speed.
                    var nc: [(lat: Double, lon: Double)] = [], ns: [Double] = [], nm: [TravelMode?] = [], nr: [Bool] = [], next = 0
                    // Stretches are timed, not indexed: this trip's points were read in a box and chunks, so only a stretch whose end points are both here applies.
                    let at = Dictionary(trip.points.enumerated().map { ($1.t, $0) }, uniquingKeysWith: { a, _ in a })
                    for (k, m) in stretches.enumerated() {   // the rules of `TripLines.snapped`
                        guard let first = at[m.start], let last = at[m.end], first >= next, first <= last, let way = ways[m.wayId] else { continue }
                        let street = way.slice(fromM: m.fromM, toM: m.toM, near: Array(coords[first...last]))
                        let joined = nc.last.map { l in street.first.map { Geo.distance(l.lat, l.lon, $0.lat, $0.lon) <= 1 } ?? false } ?? false
                        if !joined { nc += coords[next..<first]; ns += speeds[next..<first]; nm += modes[next..<first]; nr += rough[next..<first] }
                        var j = first   // vertices run in travel order, so the nearest fix only moves forward
                        for v in street {
                            while j < last, Geo.distance(v.lat, v.lon, coords[j + 1].lat, coords[j + 1].lon) < Geo.distance(v.lat, v.lon, coords[j].lat, coords[j].lon) { j += 1 }
                            nc.append(v); ns.append(speeds[j]); nm.append(modes[j]); nr.append(false)
                        }
                        next = k + 1 < stretches.count && stretches[k + 1].start == m.end ? last : last + 1
                    }
                    if next > 0 { nc += coords[next...]; ns += speeds[next...]; nm += modes[next...]; nr += rough[next...]; coords = nc; speeds = ns; modes = nm; rough = nr }
                }
                // Runs of rough and precise points become separate lines; a rough run takes its precise neighbours, so every edge touching a rough point is dashed.
                var first = 0, segment = 0
                while first < rough.count {
                    var e = first
                    while e < rough.count, rough[e] == rough[first] { e += 1 }
                    let run = rough[first] ? max(0, first - 1)..<min(rough.count, e + 1) : first..<e
                    if run.count > 1 || rough.count == 1 {
                        let c = Array(coords[run]), sp = Array(speeds[run]), md = Array(modes[run])
                        let keep = Simplify.douglasPeucker(c, tolerance: TripLines.tolerance)   // fixed detail, never by zoom
                        trips.append((coords: keep.map { c[$0] }, speeds: keep.map { sp[$0] }, modes: keep.map { md[$0] }, start: trip.start, segment: segment, rough: rough[first]))
                    }
                    first = e; segment += 1
                }
            }
        }
        // Every point in range, oldest first, one chunk at a time; the open trip carries across chunk edges.
        var carry: [FilteredPoint] = [], previous: FilteredPoint?
        while true {
            try Task.checkCancellation()
            let chunk = try diary.points(minLat: q.minLat, maxLat: q.maxLat, minLon: q.minLon, maxLon: q.maxLon, after: after, to: q.to, limit: budget)
            try add(Trips.split(chunk: chunk.filter { $0.t > tripsAfter }, carry: &carry))
            guard chunk.count == budget, let last = chunk.last else { break }
            after = last.t
        }
        try add(Trips.split(carry))
        // Pins as they stood at the end of the range: a past period shows the pins of that time.
        out.places = q.places.filter { p in
            p.isVisible(at: q.to) && p.pin != nil
        }
        if q.street {
            for p in out.places {
                guard let pin = p.pin, (q.minLat...q.maxLat).contains(pin.lat), (q.minLon...q.maxLon).contains(pin.lon) else { continue }
                out.outlines[p.id] = p.region()
            }
        }
        out.bike = q.bike
        out.walked = try diary.streetsWalked(bike: q.bike)
        let start = Calendar.current.startOfDay(for: Date())
        let key = Days.key(Date(), .current)
        let day = try diary.days().first { $0.summary.day == key }
        out.today = (day?.summary.distance ?? 0, day?.steps, try diary.newStreets(from: start, to: .distantFuture, bike: q.bike))
        if q.mode == .heat {
            // Heat: every cached trip in the region in the chosen period (owner, 23 Nov 2026); the busiest cell (4 screen points) sets the scale
            // for everything loaded, so the colours hold still while you pan.
            let cached = try diary.tripLines(minLat: q.minLat, maxLat: q.maxLat, minLon: q.minLon, maxLon: q.maxLon, from: q.from, to: q.to)
            let cell = 4 * 2.0.squareRoot() * q.metresPerPoint, k = cos((q.minLat + q.maxLat) / 2 * .pi / 180)
            var passes: [Int64: Double] = [:]
            for l in cached {
                guard q.keep(l.topSpeed) else { continue }   // the top-speed choice holds in Heat too
                var seen = Set<Int64>()
                for (a, b) in zip(l.coords, l.coords.dropFirst()) {
                    let n = max(1, Int(Geo.distance(a.lat, a.lon, b.lat, b.lon) / cell * 2))
                    for i in 0...n {
                        let f = Double(i) / Double(n), lat = a.lat + (b.lat - a.lat) * f, lon = a.lon + (b.lon - a.lon) * f
                        seen.insert(Int64((lat * 111_320 / cell).rounded(.down)) << 32 | Int64((lon * 111_320 * k / cell).rounded(.down)) & 0xFFFF_FFFF)
                    }
                }
                for c in seen { passes[c, default: 0] += 1 }
                let c = l.coords.map { (lat: $0.lat, lon: $0.lon) }
                out.heatLines.append(("h\(l.start.timeIntervalSince1970)-\(q.area.step)", Simplify.douglasPeucker(c, tolerance: q.metresPerPoint / 2).map { c[$0] }))
            }
            let stays = HeatRamp.stays(try diary.visits(from: q.from, to: q.to), from: q.from, to: q.to)
            out.heatMax = max(passes.values.max() ?? 0, stays.values.max() ?? 0)   // the hottest place counts wherever it is, so colours mean the same everywhere
            out.heatPlaces = q.places.compactMap { p in
                guard let pin = p.pin, let count = stays[p.id] else { return nil }
                return (lat: pin.lat, lon: pin.lon, count: count)
            }
        } else if q.mode == .fog {
            // Fog: every cached trip line in the region in the chosen period, plus this period's live lines so a trip clears at once.
            // At least 3 km across, so a closed pocket reaching past the screen edge is still seen whole when zoomed in.
            let dLat: Double = max(0, 1500 / 111_320.0 - (q.maxLat - q.minLat) / 2)
            let dLon: Double = max(0, 1500 / (111_320 * cos((q.minLat + q.maxLat) / 2 * .pi / 180)) - (q.maxLon - q.minLon) / 2)
            let cached = try diary.tripLines(minLat: q.minLat - dLat, maxLat: q.maxLat + dLat, minLon: q.minLon - dLon, maxLon: q.maxLon + dLon, from: q.from, to: q.to)   // the chosen period, like Streets
            let modes = cached.isEmpty ? [:] : try diary.modes(from: cached.map(\.start).min()!, to: q.to)
            for l in cached where q.keep(l.topSpeed) {   // the top-speed choice holds in Fog too
                for (i, st) in Fog.strokes(line: l, modes: modes[l.start] ?? []).enumerated() {
                    // Thinned to half a screen point at this zoom: invisible under the soft fog edge, far lighter to draw.
                    let keep = Simplify.douglasPeucker(st.coords, tolerance: q.metresPerPoint / 2)
                    out.fog.append(("c\(l.start.timeIntervalSince1970)-\(i)-\(q.area.step)", FogStroke(coords: keep.map { st.coords[$0] }, halfWidth: st.halfWidth)))
                }
            }
            for st in Fog.joins(cached.filter { q.keep($0.topSpeed) }) { out.fog.append(("j\(st.coords[0].lat),\(st.coords[0].lon)", st)) }
            for st in Fog.circles(places: q.places) { out.fog.append(("p\(st.coords[0].lat),\(st.coords[0].lon)", st)) }
        }
        // All time ages from the diary's first trip, not the first one in view: a key holds the age, so a per-view origin would
        // re-key every line on each pan and make the map redraw all of them.
        let lo = q.from == .distantPast ? (try diary.tripLinesSince() ?? trips.map(\.start).min() ?? q.to) : q.from
        let span = max(1, q.to.timeIntervalSince(lo))
        try Task.checkCancellation()
        // shortcut: past the vertex budget lines are thinned by Douglas–Peucker, which can change shapes; upgrade to a global Visvalingam cut if huge ranges show it
        for (trip, keep) in zip(trips, Simplify.fit(trips.map(\.coords), tolerance: 0, budget: budget)) {
            let coords = trip.coords
            var along = [0.0]
            for (a, b) in zip(keep, keep.dropFirst()) {
                along.append(along[along.count - 1] + Geo.distance(coords[a].lat, coords[a].lon, coords[b].lat, coords[b].lon))
            }
            let total = along[along.count - 1]
            let fraction = trip.start.timeIntervalSince(lo) / span
            var h = Hasher()   // content and colour: a grown or re-smoothed line gets a new key
            for i in keep { h.combine(coords[i].lat); h.combine(coords[i].lon); h.combine(trip.speeds[i]); h.combine(trip.modes[i]) }
            h.combine(Int(fraction * 64))   // shortcut: date colour in 64 steps, so a live reload keeps old lines; finer only if steps show
            let shown = keep.map { coords[$0] }
            out.lines.append(MapLine(key: "\(trip.start.timeIntervalSince1970)-\(trip.segment)\(trip.rough ? "r" : "")-\(h.finalize())",
                                     rough: trip.rough, rect: mapRect(shown, pad: 400),
                                     coords: shown, speeds: keep.map { trip.speeds[$0] }, modes: keep.map { trip.modes[$0] },
                                     locations: along.enumerated().map { total > 0 ? $1 / total : Double($0) / Double(max(1, keep.count - 1)) },
                                     dateFraction: fraction, importance: Simplify.visvalingam(shown)))
        }
        if q.mode == .fog {
            for l in out.lines where l.coords.count > 1 {
                var a = 0
                func width(_ m: TravelMode?) -> Double {
                    switch m { case .walk?, .run?, .bike?: Fog.onFoot; default: Fog.road }
                }
                for b in 1..<l.coords.count where b == l.coords.count - 1 || width(l.modes[b]) != width(l.modes[a]) {
                    let w = width(l.modes[a]), run = Array(l.coords[a...b])
                    out.fog += w > 0 ? [("l\(l.key)-\(a)", FogStroke(coords: run, halfWidth: w))] : []
                    a = b
                }
            }
        }
        return out
    }

    /// Streets: passes along the same street become one line, thicker the more often you went (owner, 25 Dec).
    private nonisolated static func bundled(_ lines: [MapLine], _ q: Query) -> [MapLine] {
        let solid = lines.filter { !$0.rough && $0.coords.count > 1 }.sorted { $0.dateFraction > $1.dateFraction }   
        // Only lines that touch on screen are one line: 2.5 screen points (5 merged both sides of a canal; owner, 25 Dec), at least 9 m
        // so both sides of a small road stay one. Worked out for the zooms around this one too, and each drawn tile takes its
        // own: roads that part while you zoom are thin at once, not only after the next load (owner, 25 Dec).
        // shortcut: five zooms per load, about 0.12 s with a month of trips and 1.6 s with ten times that (on a PC)
        let top = q.area.step, perMetre: Double = pow(2, Double(top - 1)) / q.metresPerPoint
        return lines + (max(Bundles.closest, top - 3)...max(Bundles.closest, top + 1)).flatMap { (z: Int) -> [MapLine] in
            Task.isCancelled ? [] : thicker(solid, q, zoom: z, metresPerPoint: pow(2, Double(z)) / perMetre)
        }
    }

    private nonisolated static func thicker(_ solid: [MapLine], _ q: Query, zoom: Int, metresPerPoint: Double) -> [MapLine] {
        let radius: Double = max(9, 2.5 * metresPerPoint)
        let pieces = Bundles.pieces(solid.map(\.coords), radius: radius, half: 1.5 * metresPerPoint, box: (q.minLat, q.maxLat, q.minLon, q.maxLon))
        // Every trip is drawn whole, the thicker streets on top: a stretch the merging leaves out never leaves a gap (owner, 25 Dec).
        return pieces.reversed().filter { $0.levels.contains { $0 > 0 } }.map { (p: Bundles.Piece) -> MapLine in
            let l = solid[p.line], age = solid[p.newest].dateFraction
            var h = Hasher()
            for i in p.coords.indices { h.combine(p.coords[i].lat); h.combine(p.coords[i].lon); h.combine(p.levels[i]); h.combine(l.speeds[p.source[i]]) }
            h.combine(Int(age * 64)); h.combine(zoom)
            let area = Simplify.visvalingam(p.coords)
            return MapLine(key: "b\(h.finalize())", rough: false, rect: mapRect(p.coords, pad: 400), coords: p.coords, speeds: p.source.map { l.speeds[$0] }, modes: p.source.map { l.modes[$0] },
                           locations: p.source.map { l.locations[$0] }, dateFraction: age, levels: p.levels, zoom: zoom,
                           importance: area.indices.map { (i: Int) -> Double in p.fixed[i] ? .infinity : area[i] })
        }
    }

    /// The screen and a tenth more on every side, at least 3 km across each way.
    private nonisolated static func fogBox(_ r: MKCoordinateRegion) -> (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) {
        let c = r.center
        let halfLat: Double = max(r.span.latitudeDelta * 0.6, 1500 / 111_320.0)
        let halfLon: Double = max(r.span.longitudeDelta * 0.6, 1500 / (111_320 * cos(c.latitude * .pi / 180)))
        return (max(-90, c.latitude - halfLat), min(90, c.latitude + halfLat), c.longitude - halfLon, c.longitude + halfLon)
    }
}

struct MapScreen: View {
    @State private var loader = MapLoader()
    @AppStorage("recordedLine") private var recordedLine = false
    @AppStorage("lineColour") private var colour = LineColour.plain
    @AppStorage("mapMode") private var mode = MapMode.streets
    @AppStorage("satellite") private var satellite = false
    @AppStorage("mapLabels") private var labels = MapLabels.few
    @AppStorage("thickerLines") private var thicker = true
    @AppStorage("lineWidth") private var lineWidth = Bundles.usualWidth
    @AppStorage("showSlowTrips") private var showSlow = true
    @AppStorage("showFastTrips") private var showFast = true
    @State private var onScreen = false
    @State private var choosingDates = false
    @State private var choosingLayers = false
    @State private var openPlace: Place?
    @State private var openCity: CityRef?
    @State private var target: MKMapRect?
    @State private var openToday = false
    @AppStorage("countCycling") private var countCycling = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme

    private var visible: Bool { onScreen && scenePhase == .active }

    @State private var panelHeight: CGFloat = 0
    @State private var firstDay = Date.distantPast   // the first recorded day, read when the custom range opens

    var body: some View {
        ZStack {   // the map alone runs full screen; the controls on this stack keep to the safe area
        TrackMapView(data: loader.data, mode: mode, colour: colour, lineWidth: lineWidth, dark: scheme == .dark, satellite: satellite, labels: labels,
                     visible: visible, onRegion: { region, width, still in loader.regionChanged(region, width: width, still: still) },
                     onPlace: { id in openPlace = loader.data?.places.first { $0.id == id } },
                     target: target, onLayers: { choosingLayers = true }, bottomInset: panelHeight)
        .ignoresSafeArea()   // behind the status bar and the tab bar
        }
        .overlay(alignment: .topLeading) { chip }
        .overlay(alignment: .bottomTrailing) { MapCredit(satellite: satellite).padding(.bottom, panelHeight) }
        .overlay(alignment: .bottom) { bottom.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 } }
        .onAppear { onScreen = true; if DemoData.argument("-layers") != nil { choosingLayers = true }; if DemoData.argument("-progress") != nil { Processing.shared.sample() } }   // screenshots of the panel
        .onDisappear { onScreen = false }
        .onChange(of: visible, initial: true) { _, v in loader.setActive(v) }
        .onChange(of: mode, initial: true) { _, m in loader.options.mode = m }
        .onChange(of: loader.options) { _, o in
            loader.reload()
            let d = UserDefaults.standard   // remembered for the next launch
            d.set(o.filter.rawValue, forKey: "period")
            d.set(o.customFrom.timeIntervalSince1970, forKey: "customFrom"); d.set(o.customTo.timeIntervalSince1970, forKey: "customTo")
        }
        .onChange(of: thicker, initial: true) { _, t in loader.options.thicker = t }
        .onChange(of: recordedLine, initial: true) { _, r in loader.options.recorded = r }
        .onChange(of: [showSlow, showFast], initial: true) { _, v in   // lines, Fog and Heat alike
            loader.options.slowTrips = v[0]; loader.options.fastTrips = v[1]
        }
        .onChange(of: countCycling) { loader.reload() }
        .onReceive(NotificationCenter.default.publisher(for: SmoothingService.linesChanged)) { _ in loader.dataChanged() }   // no-op unless visible
        .onReceive(NotificationCenter.default.publisher(for: PlaceService.changed)) { _ in loader.dataChanged() }
        .onReceive(NotificationCenter.default.publisher(for: Recorder.pointsSaved)) { _ in loader.pointsSaved() }   // no-op unless visible
        .sheet(item: $openPlace, onDismiss: { loader.reload() }) { PlaceSheet(place: $0) }
        .sheet(item: $openCity) { ref in PlaceCard(cityId: ref.id) { rect in openCity = nil; target = rect } }
        .sheet(isPresented: $choosingLayers) {
            LayersSheet(colour: $colour, thicker: $thicker, satellite: $satellite, labels: $labels, period: $loader.options.filter, showSlow: $showSlow, showFast: $showFast,
                        chooseDates: { choosingLayers = false; choosingDates = true })
        }
        .onChange(of: loader.options.filter) { _, f in if f == .custom { choosingDates = true } }
        .sheet(isPresented: $choosingDates) { dates }
        .sheet(isPresented: $openToday) { NavigationStack { DayPage(day: Calendar.current.startOfDay(for: Date())) } }
        .onChange(of: AppNav.shared.showDay) { _, day in
            // A day page asked to show its day: that day alone, framed on its lines.
            guard let day else { return }
            AppNav.shared.showDay = nil
            openToday = false
            loader.options.customFrom = day; loader.options.customTo = day; loader.options.filter = .custom
            guard let diary = Recorder.shared.readDiary else { return }
            let end = Calendar.current.date(byAdding: .day, value: 1, to: day)!
            Task {
                let lines = await Task.detached(priority: .userInitiated) { (try? diary.tripLines(from: day, to: end)) ?? [] }.value
                let coords = lines.flatMap { $0.coords.map { (lat: $0.lat, lon: $0.lon) } }
                if !coords.isEmpty { target = mapRect(coords, pad: 200) }
            }
        }
    }

    /// Top left: the area under the map centre and how much of it is walked.
    @ViewBuilder private var chip: some View {
        if let h = loader.here {
            Button { openCity = CityRef(id: h.cityId) } label: {
                HStack(spacing: 6) {
                    Text(h.name).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    Text(h.share.formatted(.percent.precision(.fractionLength(0))))
                        .font(.display(17, relativeTo: .headline))
                        .foregroundStyle(Color.satsuma)
                        .contentTransition(.numericText(value: h.share))
                        .fixedSize()
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .glassEffect(.regular, in: .capsule)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.ink)
            .animation(.snappy, value: h)
            .padding(.leading, 8)
            .padding(.trailing, 8 + 44 + 8)   // a long name stops before the layers and locate buttons
            .padding(.top, 8)
            .accessibilityLabel("\(h.name), \(Int((h.share * 100).rounded())) percent of streets walked")
            .accessibilityHint("Shows progress per neighbourhood")
        }
    }

    /// Bottom: Streets or Fog, the period of your lines, and today in one line.
    private var bottom: some View {
        VStack(alignment: .leading, spacing: 10) {
            if Processing.shared.visible { ProcessingCard() }   // old trips being redone
            Picker("Map", selection: $mode) {
                ForEach(MapMode.allCases, id: \.self) { m in Label(m.rawValue, systemImage: m.symbol).tag(m) }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Show streets walked, fog or heat")
            if let t = loader.data?.today {
                HStack(alignment: .firstTextBaseline, spacing: 22) {
                    stat(Format.distance(t.distance), "today")
                    if let steps = t.steps { stat(steps.formatted(), "steps") }
                    if t.newStreets > 0 { stat("+\(t.newStreets)", t.newStreets == 1 ? "new street" : "new streets", accent: true) }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
                }
                .accessibilityElement(children: .combine)
                .frame(minHeight: 44, alignment: .leading)
                .accessibilityLabel("Today")
                .accessibilityHint("Opens today")
                .accessibilityAddTraits(.isButton)
                .contentShape(.rect)
                .onTapGesture { openToday = true }
            }
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    /// A number over its caption, as in the You tab's facts.
    private func stat(_ value: String, _ caption: String, accent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.display(20, relativeTo: .title3)).foregroundStyle(accent ? Color.satsuma : Color.ink)
                .monospacedDigit().lineLimit(1)
            Text(caption).font(.caption).foregroundStyle(Color.muted).lineLimit(1)
        }
    }

    private var dates: some View {
        NavigationStack {
            Form {   // only days you have recorded: from the first recording up to today
                DatePicker("From", selection: $loader.options.customFrom, in: firstDay...Date(), displayedComponents: .date)
                    .accessibilityLabel("From date")
                DatePicker("To", selection: $loader.options.customTo, in: min(max(firstDay, loader.options.customFrom), Date())...Date(), displayedComponents: .date)
                    .accessibilityLabel("To date")
            }
            .task {
                let first = Recorder.shared.readDiary.flatMap { try? $0.firstPointTime() } ?? Date()
                firstDay = Calendar.current.startOfDay(for: min(first, Date()))
            }
            .navigationTitle("Custom range")
            .toolbar { Button("Done") { choosingDates = false }.accessibilityLabel("Done choosing dates") }
        }
        .presentationDetents([.medium])
    }
}

/// A city to open in a place card.
struct CityRef: Identifiable { var id: Int64 }
