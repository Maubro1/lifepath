import Core
import Diary
import MapKit

/// A name LifePath puts on the map itself, above your lines (owner, 26 Dec: Apple's coloured labels lie under them and shout).
struct MapName: Sendable {
    enum Kind: Sendable { case area, street, sight }
    var id: String
    var text: String
    var kind: Kind
    var x, y: Double       // map points: the middle of a street or area name, the dot of a sight
    var angle: Double      // radians clockwise from east, on a map with north up; streets only
    var left: Bool         // a sight's name stands left of its dot
}

/// What the screen shows, also when the map is turned.
struct NameView: Sendable {
    var x, y: Double       // map points of the middle
    var scale: Double      // map points in a screen point
    var heading: Double    // radians
    var width, height: Double

    /// Screen points from the middle.
    func screen(_ px: Double, _ py: Double) -> MapNames.Point {
        let dx = (px - x) / scale, dy = (py - y) / scale
        return (dx * cos(heading) + dy * sin(heading), dy * cos(heading) - dx * sin(heading))
    }
    func map(_ s: MapNames.Point) -> (x: Double, y: Double) {
        (x + (s.x * cos(heading) - s.y * sin(heading)) * scale, y + (s.x * sin(heading) + s.y * cos(heading)) * scale)
    }
    var metresPerPoint: Double { scale / pointsPerMetre(MKMapPoint(x: x, y: y).coordinate.latitude) }
    static let margin = 250.0   // names are ready this far past the edge of the screen
    var reach: Double { max(width, height) / 2 + Self.margin }
    func near(_ p: MapNames.Point) -> Bool { abs(p.x) < width / 2 + Self.margin && abs(p.y) < height / 2 + Self.margin }
}

struct Sight: Sendable {
    var name: String, x, y: Double
    var rank: Int          // 0: a station, 1: what people come to see, 2: the rest
}

/// Finds the names for what the map shows and where they fit, off the main thread.
@MainActor final class MapNamer {
    private struct Asked: Equatable { var labels: MapLabels, own: Bool, pins: Int }

    var show: ([MapName], Bool) -> Void = { _, _ in }   // the names, and whether Apple's own are needed
    private var view: NameView?
    private var asked: Asked?
    private var pins: [Place] = []
    private var done: (view: NameView, asked: Asked, calm: Bool)?
    private var resting = true
    private var names: [MapName] = []
    private var task: Task<Void, Never>?
    private var again = false
    private let source = NameSource()
    private var sights: [String: Sight] = [:]
    private var searched = Set<String>()
    private var search: Task<Void, Never>?
    private var recount = false

    /// Trips changed, or how they were travelled: count them per street again.
    func forget() { recount = true; done = nil; if asked != nil { start() } }

    /// Called for every step of a moving map: works only when names could run out or into each other.
    func update(_ v: NameView, labels: MapLabels, own: Bool, places: [Place], still: Bool) {
        var h = Hasher()
        for p in places { h.combine(p.id); h.combine(p.name); h.combine(p.pin?.lat); h.combine(p.pin?.lon) }
        view = v; resting = still; asked = Asked(labels: labels, own: own, pins: h.finalize()); pins = places
        if let d = done, d.asked == asked {
            let zoom = v.scale / d.view.scale, moved = hypot(v.x - d.view.x, v.y - d.view.y) / d.view.scale
            let turned = abs(remainder(v.heading - d.view.heading, 2 * .pi))
            // Zooming in pulls names apart, zooming out pushes them into each other.
            let fine = moved < NameView.margin / 2 && (still ? abs(zoom - 1) < 0.02 && turned < 0.02 && !d.calm : zoom > 0.3 && zoom < 1.15)
            if fine { if still { look() }; return }
        }
        start()
        if still { look() }
    }

    private func start() {
        guard task == nil else { again = true; return }
        guard let v = view, let a = asked, let diary = Recorder.shared.readDiary else { return }
        let old = names, known = Array(sights.values), pins = pins, source = source
        // While you zoom, names only leave; new ones come once the map rests (owner, 27 Dec: keep it calm).
        let calm = !resting && done.map { $0.asked == a && abs(v.scale / $0.view.scale - 1) > 0.03 } ?? false
        let recount = recount
        self.recount = false
        task = Task {
            if recount { await source.forget() }
            let found = await source.names(v, labels: a.labels, own: a.own, sights: known, pins: pins, old: old, calm: calm, diary: diary)
            names = found.names; done = (v, a, calm); task = nil
            show(found.names, found.apple)
            if again { again = false; start() }
        }
    }

    /// Sights come from Apple, a square of the map at a time, each asked for once; one question at once, as it allows about 50 a minute.
    private func look() {
        guard search == nil, let v = view, let a = asked, a.labels == .all, v.metresPerPoint <= NameSource.sightsUpTo else { return }
        let side = pow(2, (log2(v.scale)).rounded(.up) + 10), half = max(v.width, v.height) / 2 * v.scale
        var cells: [(key: String, rect: MKMapRect, far: Double)] = []
        for i in Int((v.x - half) / side)...Int((v.x + half) / side) {
            for j in Int((v.y - half) / side)...Int((v.y + half) / side) {
                let r = MKMapRect(x: Double(i) * side, y: Double(j) * side, width: side, height: side), key = "\(side) \(i) \(j)"
                if !searched.contains(key) { cells.append((key, r, hypot(r.midX - v.x, r.midY - v.y))) }
            }
        }
        guard let next = cells.min(by: { $0.far < $1.far }) else { return }
        search = Task {
            let request = MKLocalPointsOfInterestRequest(coordinateRegion: MKCoordinateRegion(next.rect))
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: Array(Self.ranks.keys))
            var ok = false
            do {
                for item in try await MKLocalSearch(request: request).start().mapItems {
                    guard let name = item.name, let c = item.pointOfInterestCategory, let rank = Self.ranks[c] else { continue }
                    let p = MKMapPoint(item.location.coordinate)
                    sights["\(name) \(Int(p.x / 64)) \(Int(p.y / 64))"] = Sight(name: name, x: p.x, y: p.y, rank: rank)
                }
                ok = true
            } catch let e as MKError where e.code == .placemarkNotFound {
                ok = true   // nothing there
            } catch {}      // offline or too many questions: asked again when the map next stops
            search = nil
            guard ok else { return }
            searched.insert(next.key)
            done = nil; start(); look()
        }
    }

    private static let ranks: [MKPointOfInterestCategory: Int] = [
        .publicTransport: 0, .airport: 0, .castle: 1, .fortress: 1, .landmark: 1, .nationalMonument: 1, .museum: 1, .theater: 1, .stadium: 1, .zoo: 1, .amusementPark: 1,
        .aquarium: 1, .nationalPark: 1, .musicVenue: 1, .park: 2, .beach: 2, .marina: 2, .university: 2, .library: 2, .hospital: 2,
    ]
}

/// Reads names from the downloaded map and the diary, and keeps the streets of the last tiles.
actor NameSource {
    static let sightsUpTo = 9.0, streetsUpTo = 6.0, cityUpTo = 40.0, mineUpTo = 10.0   // metres in a screen point
    private struct Street: Sendable { var id: Int64, name: String, first, last: Int64, line: [(x: Double, y: Double)] }
    private struct Part { var streets: [Street], stations: [(x: Double, y: Double)] }
    private var parts: [Tile: Part] = [:]
    private var passes = MapPasses(), counted = Set<Tile>(), countedTo: Date?
    private var centres: [Int64: MKMapPoint?] = [:]   // of cities; nil: not known
    private var files: [MapFile]?, looked = Date.distantPast

    private func centre(of id: Int64, _ diary: Diary) -> MKMapPoint? {
        if let c = centres[id] { return c }
        let c = (files ?? []).lazy.compactMap { try? $0.centre(of: id) }.first ?? (try? diary.centre(of: id))
        let p = c.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
        centres[id] = .some(p)
        return p
    }

    func names(_ v: NameView, labels: MapLabels, own: Bool, sights: [Sight], pins: [Place], old: [MapName], calm: Bool, diary: Diary) -> (names: [MapName], apple: Bool) {
        if labels == .off { return ([], false) }
        if files == nil || Date().timeIntervalSince(looked) > 60 { files = MapStore.files(); looked = Date() }   // a map can come or go
        let metres = v.metresPerPoint, half = v.reach * v.scale
        let a = MKMapPoint(x: v.x - half, y: v.y + half).coordinate, b = MKMapPoint(x: v.x + half, y: v.y - half).coordinate
        let streetsUpTo = labels == .mine ? NameSource.mineUpTo : NameSource.streetsUpTo
        var streets: [Int64: Street] = [:], stations: [(x: Double, y: Double)] = [], known = false
        if metres <= max(streetsUpTo, labels == .all ? NameSource.sightsUpTo : 0) {
            let low = Tile(lat: a.latitude, lon: a.longitude), high = Tile(lat: b.latitude, lon: b.longitude)
            if parts.count > 150 { parts = parts.filter { (low.x...high.x).contains($0.key.x) && (low.y...high.y).contains($0.key.y) } }
            for x in low.x...high.x {
                for y in low.y...high.y {
                    guard let p = part(Tile(x: x, y: y), diary) else { continue }
                    if metres <= streetsUpTo { for s in p.streets { streets[s.id] = s } }
                    stations += p.stations
                }
            }
        }
        if labels == .mine, metres <= streetsUpTo { count(from: Tile(lat: a.latitude, lon: a.longitude), to: Tile(lat: b.latitude, lon: b.longitude), diary) }
        var areas: [Int64: AreaName] = [:]
        if own, metres <= NameSource.cityUpTo {
            for f in files ?? [] { for n in (try? f.areaNames(minLat: a.latitude, maxLat: b.latitude, minLon: a.longitude, maxLon: b.longitude)) ?? [] { areas[n.id] = n } }
            for n in (try? diary.areaNames(minLat: a.latitude, maxLat: b.latitude, minLon: a.longitude, maxLon: b.longitude)) ?? [] { areas[n.id] = n }
            let c = MKMapPoint(x: v.x, y: v.y).coordinate
            known = areas.values.contains { $0.minLat <= c.latitude && $0.maxLat >= c.latitude && $0.minLon <= c.longitude && $0.maxLon >= c.longitude }
        }
        // Far out, and where no streets of ours are stored: Apple's own names, or the map would have none.
        let apple = !own || !known

        var wanted: [MapName] = [], boxes: [MapNames.Name] = []
        let standing = Dictionary(grouping: old, by: \.id)
        func add(_ n: MapName, _ size: CGSize, gap: Double, spots: [MapNames.Spot], again: Double = .infinity, main: Bool = false) {
            guard !spots.isEmpty else { return }
            let held = (standing[n.id] ?? []).compactMap { o -> MapNames.Spot? in
                if n.kind == .sight { return spots.first { ($0.variant == 1) == o.left } }
                let p = v.screen(o.x, o.y), angle = n.kind == .street ? MapNames.upright(o.angle - v.heading) : 0
                // A street name only while it still lies along its street.
                if n.kind == .street, !spots.contains(where: { hypot($0.x - p.x, $0.y - p.y) < 6 && abs(remainder($0.angle - angle, .pi)) < 0.15 }) { return nil }
                return v.near(p) ? .init(x: p.x, y: p.y, angle: angle) : nil
            }
            wanted.append(n); boxes.append(MapNames.Name(width: size.width, height: size.height, gap: gap, spots: spots, again: again, held: held, main: main))
        }
        let near = { (p: MapNames.Point) in v.near(p) }

        if metres <= NameSource.sightsUpTo, labels == .all {
            // Of all the stops Apple knows only the one at each railway station.
            var stops: [Int: Double] = [:]
            for s in stations {
                let best = sights.indices.filter { sights[$0].rank == 0 }.map { ($0, hypot(sights[$0].x - s.x, sights[$0].y - s.y)) }.min { $0.1 < $1.1 }
                if let best, best.1 < 250 * v.scale / metres { stops[best.0] = min(best.1, stops[best.0] ?? .infinity) }
            }
            let shown = sights.indices.filter { sights[$0].rank > 0 || stops[$0] != nil }
            for s in shown.map({ sights[$0] }).sorted(by: { ($0.rank, $0.name.count, $0.name) < ($1.rank, $1.name.count, $1.name) }) {
                let p = v.screen(s.x, s.y)
                guard near(p) else { continue }
                let size = NameLook.size(s.name, .sight), side = size.width / 2 - NameLook.dot
                add(MapName(id: "p\(s.name)\(Int(s.x / 64))", text: s.name, kind: .sight, x: s.x, y: s.y, angle: 0, left: false), size, gap: 5,
                    spots: [.init(x: p.x + side, y: p.y), .init(x: p.x - side, y: p.y, variant: 1)])
            }
        }
        let before = Dictionary(grouping: old.filter { $0.kind == .street }, by: \.text)
        func kept(_ name: String) -> [MapNames.Point] { (before[name] ?? []).map { v.screen($0.x, $0.y) } }
        func lines(_ all: [Street]) -> [[MapNames.Point]] {
            MapNames.joined(all.sorted { $0.id < $1.id }.map { ($0.first, $0.last, $0.line.map { v.screen($0.x, $0.y) }) }).filter { $0.contains(where: near) }
        }
        if labels == .mine, metres <= NameSource.mineUpTo {
            // Counted on the lines as drawn, not on the streets they were matched to: a trip is matched only where that is certain, which
            // left out most of the busiest streets (owner, 26 Dec). The most often taken first.
            var ranked: [(name: String, size: CGSize, spots: [MapNames.Spot], passes: Int)] = []
            for (name, all) in Dictionary(grouping: streets.values.filter { passes.near($0.line) }, by: \.name) {
                let size = NameLook.size(name, .street), whole = lines(all), stood = kept(name)
                // A name may stick out a little past a short or curved street, and further where nothing better is left.
                let spots = [(0.35, 5.0), (0.2, 7.0)].flatMap { (part, bend) -> [(spot: MapNames.Spot, passes: Int)] in
                    let half = size.width * part
                    return whole.flatMap { MapNames.along($0, width: 2 * half, kept: stood, bend: bend, step: 12) }.compactMap { s in
                        guard near((s.x, s.y)) else { return nil }
                        let dx = cos(s.angle) * half, dy = sin(s.angle) * half
                        return (s, passes.along(v.map((s.x - dx, s.y - dy)), v.map((s.x + dx, s.y + dy))))
                    }
                }
                // Only on the part of the street you take most: a canal can run on for a kilometre past it.
                guard let most = spots.map(\.passes).max(), most > 0 else { continue }
                ranked.append((name, size, spots.filter { s in s.passes * 10 >= most * (stood.contains { hypot($0.x - s.spot.x, $0.y - s.spot.y) < 6 } ? 4 : 7) }.map(\.spot), most))
            }
            // Compared with the busiest street around: one you took once is not among the most visited where you took another thirty times.
            let top = ranked.map(\.passes).max() ?? 0
            ranked.removeAll { $0.passes * (before[$0.name] == nil ? 12 : 24) < top }   // one that stands there goes less easily
            for s in ranked.sorted(by: { ($0.passes, $1.name) > ($1.passes, $0.name) }) {
                add(MapName(id: "s\(s.name)", text: s.name, kind: .street, x: 0, y: 0, angle: 0, left: false), s.size, gap: 1, spots: s.spots, again: 450)
            }
        }
        if !apple {
            let sized = areas.values.map { n -> (n: AreaName, x: Double, y: Double, across: Double) in
                let p = MKMapPoint(CLLocationCoordinate2D(latitude: (n.minLat + n.maxLat) / 2, longitude: (n.minLon + n.maxLon) / 2))
                return (n, p.x, p.y, (n.maxLon - n.minLon) * 111_320 * cos(n.minLat * .pi / 180) / metres)
            }
            let whole = sized.filter { $0.n.level == 7 }.map(\.n)
            func city(_ z: (n: AreaName, x: Double, y: Double, across: Double)) -> Bool {   // a borough of London is a part of London
                let lat = (z.n.minLat + z.n.maxLat) / 2, lon = (z.n.minLon + z.n.maxLon) / 2
                return z.n.level <= 8 && !whole.contains { $0.id != z.n.id && $0.maxLon - $0.minLon > z.n.maxLon - z.n.minLon && $0.minLat <= lat && $0.maxLat >= lat && $0.minLon <= lon && $0.maxLon >= lon }
            }
            // Those that fill a fair part of the screen; a city only from where the street names stop, neighbourhoods only in All (owner, 27 Dec).
            for z in sized.filter({ city($0) ? metres > NameSource.streetsUpTo : labels == .all && $0.across < v.width * 2 }).sorted(by: { ($0.across, $0.n.id) > ($1.across, $1.n.id) }) {
                let at = city(z) ? centre(of: z.n.id, diary) ?? MKMapPoint(x: z.x, y: z.y) : MKMapPoint(x: z.x, y: z.y)
                let p = v.screen(at.x, at.y), size = NameLook.size(z.n.name, .area)
                guard near(p), size.width < z.across * 1.2 else { continue }
                add(MapName(id: "a\(z.n.id)", text: z.n.name, kind: .area, x: at.x, y: at.y, angle: 0, left: false), size, gap: 10,
                    spots: [(0, 0), (0, -24), (0, 24), (-40, 0), (40, 0), (0, -48), (0, 48)].map { .init(x: p.x + $0.0, y: p.y + $0.1) })
            }
            if labels != .mine {
                // One entry for all parts of a street: every street gets a name before any gets a second one.
                let long = Dictionary(grouping: streets.values, by: \.name).compactMap { name, all -> (name: String, lines: [[MapNames.Point]], length: Double)? in
                    let l = lines(all).map { l in (l, zip(l, l.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }) }.sorted { $0.1 > $1.1 }
                    return l.isEmpty ? nil : (name, l.map(\.0), l.reduce(0) { $0 + ($1.0.first! == $1.0.last! ? 0 : $1.1) })
                }
                for l in long.sorted(by: { ($0.length, $0.name) > ($1.length, $1.name) }) {   // all lanes together: a main road has several, however short it is; the outline of a square does not count
                    if Task.isCancelled { break }
                    let size = NameLook.size(l.name, .street), stood = kept(l.name), main = l.length > 2 * size.width
                    // Every street gets its name once there is room (owner, 27 Dec): zoomed in, it may stick out past a short or winding one,
                    // and past a main road at any zoom.
                    let ways = [(part: 1.0, bend: 3.0, below: Double.infinity), (main ? 0.55 : 0.65, 5, main ? .infinity : 1.5), (0.4, 7, 0.7)].filter { metres < $0.below }
                    add(MapName(id: "s\(l.name)", text: l.name, kind: .street, x: 0, y: 0, angle: 0, left: false), size, gap: 5,
                        spots: ways.flatMap { w in l.lines.flatMap { MapNames.along($0, width: size.width * w.part, kept: stood, bend: w.bend, step: 8) } }.filter { near(($0.x, $0.y)) }, again: 450, main: main)
                }
            }
        }
        // Your own places come first: theirs is the only name there.
        let taken = pins.compactMap { p -> MapNames.Name? in
            guard let pin = p.pin else { return nil }
            let m = MKMapPoint(CLLocationCoordinate2D(latitude: pin.lat, longitude: pin.lon)), s = v.screen(m.x, m.y)
            return MapNames.Name(width: max(16, Double(p.name?.count ?? 0) * 6.5), height: 32, gap: 0, spots: [.init(x: s.x, y: s.y + 9)])
        }
        let out = MapNames.placed(boxes, taken: taken, onlyHeld: calm).map { r -> MapName in
            var n = wanted[r.name]
            switch n.kind {
            case .sight: n.left = r.spot.variant == 1
            case .area, .street:
                let m = v.map((r.spot.x, r.spot.y))
                n.x = m.x; n.y = m.y
                n.angle = r.spot.angle + v.heading
            }
            // One that stays is the very same, not one a hair away.
            return standing[n.id]?.first { $0.left == n.left && hypot($0.x - n.x, $0.y - n.y) < 0.01 * v.scale } ?? n
        }
        return (out, apple)
    }

    /// The named streets and railway stations of a tile; nil when it is not stored on this phone.
    private func part(_ t: Tile, _ diary: Diary) -> Part? {
        if let p = parts[t] { return p }
        let b = t.bounds
        var ways: [Way] = [], stops: [Stop] = []
        if (try? diary.hasTile(t, version: OSM.version)) == true, let w = try? diary.ways(minLat: b.minLat, maxLat: b.maxLat, minLon: b.minLon, maxLon: b.maxLon) {
            ways = w
            stops = (try? diary.stops(minLat: b.minLat, maxLat: b.maxLat, minLon: b.minLon, maxLon: b.maxLon)) ?? []
        } else {
            var found = false
            for f in files ?? [] { if let p = try? f.tile(t) { ways = p.ways; stops = p.stops; found = true; break } }
            guard found else { return nil }
        }
        let p = Part(streets: ways.compactMap(Self.street), stations: stops.filter { $0.kind == .rail }.map { Self.point($0.lat, $0.lon) })
        parts[t] = p
        return p
    }

    func forget() { countedTo = .distantPast }

    /// Where the trip's rides on tracks or water began and ended.
    private static func rides(_ modes: [ModeStretch], _ diary: Diary) -> [(from: (lat: Double, lon: Double)?, to: (lat: Double, lon: Double)?)] {
        modes.indices.filter { [.train, .tram, .boat].contains(modes[$0].mode) }.compactMap { i in
            guard let p = try? diary.points(from: modes[i].start, to: modes[i].end), let a = p.first, let b = p.last else { return nil }
            return (i == 0 ? nil : (a.lat, a.lon), i == modes.count - 1 ? nil : (b.lat, b.lon))
        }
    }

    /// Counts the trips on these tiles, each tile once until new trips are ready.
    private func count(from low: Tile, to high: Tile, _ diary: Diary) {
        let until = try? diary.tripLinesUntil()
        if until != countedTo || counted.count > 300 { passes = MapPasses(); counted = []; countedTo = until }
        let new = Set((low.x...high.x).flatMap { x in (low.y...high.y).map { Tile(x: x, y: $0) } }).subtracting(counted)
        guard !new.isEmpty else { return }
        let b = new.map(\.bounds)
        guard let trips = try? diary.tripLines(minLat: b.map(\.minLat).min()!, maxLat: b.map(\.maxLat).max()!, minLon: b.map(\.minLon).min()!,
                                               maxLon: b.map(\.maxLon).max()!, from: .distantPast, to: .distantFuture) else { return }
        let modes = trips.isEmpty ? [:] : (try? diary.modes(from: trips.map(\.start).min()!, to: .distantFuture)) ?? [:]
        for t in trips {
            passes.add(t.onStreets(rides: Self.rides(modes[t.start] ?? [], diary)).map { $0.map { Self.point($0.lat, $0.lon) } }) { p in
                let c = MKMapPoint(x: p.x, y: p.y).coordinate
                return new.contains(Tile(lat: c.latitude, lon: c.longitude))
            }
        }
        counted.formUnion(new)
    }

    private static func point(_ lat: Double, _ lon: Double) -> (x: Double, y: Double) {
        let p = MKMapPoint(CLLocationCoordinate2D(latitude: lat, longitude: lon))
        return (p.x, p.y)
    }

    private static func street(_ w: Way) -> Street? {
        guard [.road, .foot, .cycle].contains(w.kind), let name = w.name, !name.isEmpty, let first = w.nodes.first, let last = w.nodes.last, w.coords.count > 1 else { return nil }
        return Street(id: w.id, name: name, first: first, last: last, line: w.coords.map { point($0.lat, $0.lon) })
    }
}
