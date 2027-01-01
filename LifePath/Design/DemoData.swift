import Core
import Diary
import Foundation

/// A made-up week in a small grid town near Utrecht, for screenshots of every screen (`-demo` launch argument).
/// Nothing is recorded in demo mode and the real diary is never opened.
enum DemoData {
    static var active: Bool { ProcessInfo.processInfo.arguments.contains("-demo") }

    /// The value after a launch argument, e.g. `-screen you`.
    static func argument(_ name: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        return a.firstIndex(of: name).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil }
    }


    static let origin = (lat: 52.0860, lon: 5.1640)   // Utrecht Science Park area
    static func at(_ north: Double, _ east: Double) -> (lat: Double, lon: Double) {
        Geo.offset(lat: origin.lat, lon: origin.lon, north: north, east: east)
    }

    /// A copy of a given diary (`-diary <file>`), for screenshots with your own data; unpacked at the first launch, used again after that.
    private static func own(_ source: String) throws -> Diary {
        let copy = URL.cachesDirectory.appending(path: "own.sqlite")
        if !FileManager.default.fileExists(atPath: copy.path) { try FileManager.default.copyItem(atPath: source, toPath: copy.path) }
        _ = try Diary.backupSummary(at: copy.path)
        return try Diary(path: copy.path)
    }

    /// A fresh diary in the temporary folder filled with a week of data.
    static func make(now: Date = Date()) throws -> Diary {
        if let source = argument("-diary") { return try own(source) }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("demo-\(UUID().uuidString).sqlite").path
        let diary = try Diary(path: path)
        let cal = Calendar.current, today = cal.startOfDay(for: now)

        // Streets: a 9 x 9 grid, 150 m apart, each street one way; the inner ones walked. For Explore the grid goes on all around.
        let explore = argument("-screen") == "explore" || argument("-whiteSpots") != nil, grid = explore ? -16...24 : 0...8
        var ways: [Way] = []
        for i in grid {
            for (id, horizontal) in [(Int64(100 + i), true), (Int64(200 + i), false)] {
                let coords = grid.map { k in horizontal ? at(Double(i) * 150, Double(k) * 150) : at(Double(k) * 150, Double(i) * 150) }
                ways.append(Way(id: id, kind: .road, name: "\(horizontal ? "Laan" : "Straat") \(i + 1)", oneway: false,
                                nodes: grid.map { k in Int64(horizontal ? 100 * i + k : 100 * k + i) + 100_000 }, coords: coords))
            }
        }
        let rail = Way(id: 900, kind: .rail, name: nil, oneway: false, nodes: [9001, 9002], coords: [at(-400, -3000), at(-400, 4000)], countable: false)
        try diary.saveTile(Tile(lat: origin.lat, lon: origin.lon), ways: ways + [rail],
                           stops: [Stop(id: 1, kind: .rail, lat: at(-400, 0).lat, lon: at(-400, 0).lon)], version: OSM.version)
        let walked = ways.filter { [102, 103, 104, 105, 203, 204, 205, 206].contains($0.id) }
        if explore {   // some streets walked for a part, four of them a square all around
            var hits: Set<SegmentHit> = []
            let walkedParts: [(Int, Double, Double)] = [(101, -300.0, 900.0), (102, 0, 900), (199, -150, 450), (206, 300, 1650), (201, 0, 300), (205, -900, 150), (107, 0, 900), (111, 150, 900),
                                                        (97, -600, 0), (95, -600, 0), (196, -750, -450), (200, -750, -450)]
            for (id, from, to) in walkedParts {
                for s in Int((from + 2400) / 20)..<Int((to + 2400) / 20) { hits.insert(SegmentHit(wayId: Int64(id), seg: s, bike: false)) }
            }
            try diary.saveMatches(tripStart: today.addingTimeInterval(-30 * 86_400), [], modes: [], hits: hits)
        }
        try diary.saveCoverage(CoverageResult(onFoot: walked.count, withBike: walked.count, total: ways.count))

        // Borders: the town and two neighbourhoods.
        func square(_ id: Int64, _ level: Int, _ name: String, _ s: Double, _ w: Double, _ n: Double, _ e: Double) -> Area {
            Area(id: id, level: level, name: name, rings: [[at(s, w), at(s, e), at(n, e), at(n, w), at(s, w)]], holes: [])
        }
        try diary.saveAreas([square(1, 8, "Utrecht", -600, -3200, 1500, 4200), square(2, 10, "Science Park", -100, -100, 1300, 650),
                             square(3, 10, "Rijnsweerd", -100, 650, 1300, 1300), square(4, 10, "Voordorp", 1300, -100, 1500, 4200),
                             square(5, 10, "Oudwijk", -600, -3200, 1500, -100)], tile: Tile(lat: origin.lat, lon: origin.lon))
        try diary.saveProgress([AreaProgress(areaId: 1, covered: 8, total: 27), AreaProgress(areaId: 2, covered: 7, total: 11),
                                AreaProgress(areaId: 3, covered: 1, total: 7), AreaProgress(areaId: 4, covered: 0, total: 4),
                                AreaProgress(areaId: 5, covered: 0, total: 5)], covered: Dictionary(uniqueKeysWithValues: walked.map {
                                    (String($0.id), today.addingTimeInterval(9 * 3600)) }), bike: false)

        // Seven days: a morning walk along the walked streets, stays at home and at work, some days a train ride, then an afternoon
        // without any record, and an evening walk.
        let home = at(150, 150), work = explore ? at(1650, 900) : at(1050, 600)
        var points: [FilteredPoint] = [], lines: [TripLine] = [], days: [DaySummary] = [], steps: [DaySteps] = [], visits: [Visit] = []
        for d in 0..<7 {
            let day = cal.date(byAdding: .day, value: -d, to: today)!
            let start = day.addingTimeInterval(8.5 * 3600)
            let route: [(lat: Double, lon: Double)] = !explore ? [home, at(300, 150), at(300, 600), at(750, 600), at(1050, 600)]
                : d == 2 ? [home, at(1200, 150), at(1200, 900), work] : [home, at(300, 150), at(300, 900), work]
            var trip: [FilteredPoint] = [], t = start
            for (a, b) in zip(route, route.dropFirst()) {
                let n = Int(Geo.distance(a.lat, a.lon, b.lat, b.lon) / 7)
                for k in 0..<n {
                    let f = Double(k) / Double(n), wobble = sin(Double(k) * 0.7) * 0.00002
                    trip.append(FilteredPoint(t: t, lat: a.lat + (b.lat - a.lat) * f + wobble, lon: a.lon + (b.lon - a.lon) * f,
                                              rawLat: a.lat, rawLon: a.lon, hAcc: 6, speed: 1.4, kind: .moving))
                    t += 5
                }
            }
            // An evening walk down one side street; the four streets repeat, so some are walked once and some twice.
            let east = Double([0, 3, 5, 7][d % 4]) * 150, eve = day.addingTimeInterval(19 * 3600)
            let side = (0..<170).map { k in
                let p = at(Double(k) * 7, east + sin(Double(k) * 0.7) * 2)
                return FilteredPoint(t: eve + Double(k) * 5, lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon, hAcc: 6, speed: 1.4, kind: .moving)
            }
            points += side
            try diary.saveMatches(tripStart: eve, [], modes: [ModeStretch(seq: 0, mode: .walk, confidence: 0.9, start: eve, end: side.last!.t)])
            lines.append(TripLine(start: eve, end: side.last!.t, minLat: side.first!.lat, maxLat: side.last!.lat, minLon: side.first!.lon,
                                  maxLon: side.first!.lon, distance: 1190, coords: side.map { ($0.lat, $0.lon, 1.4) }, topSpeed: TripLines.topSpeed(side)))
            if d % 2 == 0 {   // a train ride along the rail in the afternoon
                let ride = day.addingTimeInterval(14.6 * 3600)
                trip += (0..<60).map { k in
                    let p = at(-400 + sin(Double(k) / 6) * 12, -3000 + Double(k) * 110)
                    // 110 m every 6 s: 66 km/h, so the train sits on the fast side of the top-speed filter
                    return FilteredPoint(t: ride + Double(k) * 6, lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon, hAcc: 180, speed: 22, kind: .rough)
                }
            }
            points += trip
            var modes = [ModeStretch(seq: 0, mode: .walk, confidence: 0.9, start: start, end: trip.filter { $0.kind == .moving }.last!.t)]
            if let ride = trip.first(where: { $0.kind == .rough })?.t {
                modes.append(ModeStretch(seq: 1, mode: .train, confidence: 0.9, start: ride, end: trip.last!.t))
                let rail = trip.filter { $0.kind == .rough }, lats = rail.map(\.lat)
                lines.append(TripLine(start: ride, end: rail.last!.t, minLat: lats.min()!, maxLat: lats.max()!, minLon: rail.first!.lon,
                                      maxLon: rail.last!.lon, distance: 6_490, coords: rail.map { ($0.lat, $0.lon, 22.0) }, topSpeed: TripLines.topSpeed(rail)))
            }
            try diary.saveMatches(tripStart: start, [], modes: modes)
            let walkEnd = trip.filter { $0.kind == .moving }.last!.t
            lines.append(TripLine(start: start, end: walkEnd, minLat: home.lat, maxLat: work.lat, minLon: home.lon, maxLon: work.lon,
                                  distance: 1050, coords: trip.filter { $0.kind == .moving }.map { ($0.lat, $0.lon, 1.4) },
                                  topSpeed: TripLines.topSpeed(trip.filter { $0.kind == .moving })))
            var stays = [Visit(start: day, end: start, placeId: 1), Visit(start: walkEnd, end: day.addingTimeInterval(14.5 * 3600), placeId: 2),
                         Visit(start: day.addingTimeInterval(17 * 3600), end: eve, placeId: 1)]
            if d > 0 { stays.append(Visit(start: side.last!.t, end: cal.date(byAdding: .day, value: 1, to: day)!, placeId: 1)) }
            visits += stays
            for v in stays {   // resting saves a point every 15 min, just inside the stay: a point's time is its key
                let p = v.placeId == 1 ? home : work
                points += stride(from: 1, to: v.end.timeIntervalSince(v.start), by: 900).map { (s: Double) -> FilteredPoint in
                    FilteredPoint(t: v.start + s, lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon, hAcc: 10, speed: 0, kind: .still)
                }
            }
            let key = Days.key(day, .current)
            days.append(DaySummary(day: key, distance: d % 2 == 0 ? 8_730 : 2_240, movingTime: d % 2 == 0 ? 1_950 : 1_600, walked: 2_240, points: trip.count))
            steps.append(DaySteps(day: key, steps: 4_000 + d * 900, distance: 1_500, floorsUp: 3))
        }
        if ["you", "outside", "sleep", "edges"].contains(argument("-screen") ?? "") {
            // Most of a year before that: home, a walk or two a day, and now and then some nights elsewhere.
            let away = [at(150, 150), Geo.offset(lat: home.lat, lon: home.lon, north: -21_000, east: -30_000), Geo.offset(lat: home.lat, lon: home.lon, north: 26_000, east: 9_000)]
            for d in 7..<(argument("-days").flatMap(Int.init) ?? 300) where d % 41 != 0 {
                let day = cal.date(byAdding: .day, value: -d, to: today)!, base = away[d % 11 < 7 ? 0 : d % 11 < 10 ? 1 : 2]
                let outs = [(9.0 + Double(d * 7 % 40) / 10, 25), (15 + Double(d * 13 % 60) / 10, 15 + d * 11 % 50)]
                for m in 0..<(24 * 60) {
                    let h = Double(m) / 60, walk = outs.first { h >= $0.0 && h < $0.0 + Double($0.1) / 60 }
                    guard walk != nil || m % 15 == 0 else { continue }
                    let far = walk.map { w in min(h - w.0, w.0 + Double(w.1) / 60 - h) * 4500 } ?? 0
                    let p = Geo.offset(lat: base.lat, lon: base.lon, north: far, east: far * 0.4)
                    points.append(FilteredPoint(t: day.addingTimeInterval(Double(m) * 60 + 7), lat: p.lat, lon: p.lon, rawLat: p.lat, rawLon: p.lon,
                                                hAcc: 8, speed: walk == nil ? 0 : 1.3, kind: walk == nil ? .still : .moving))
                }
            }
            var trips: [(ago: Int, north: Double, east: Double)] = [(250, 31_000, 12_000), (200, 4_000, 58_000), (90, -52_000, -8_000), (20, -9_000, -49_000), (295, -30_000, 38_000)]
            if argument("-all") != nil { trips.append((60, -900_000, -300_000)) }
            for p in trips {
                let day = cal.date(byAdding: .day, value: -p.ago, to: today)!.addingTimeInterval(36_000)
                let coords = (0...30).map { (k: Int) -> (lat: Double, lon: Double) in
                    let f = Double(k) / 30
                    return Geo.offset(lat: home.lat, lon: home.lon, north: p.north * f + sin(f * 10) * 1500, east: p.east * f + sin(f * 7) * 1500)
                }
                lines.append(TripLine(start: day, end: day + 3600, minLat: coords.map(\.lat).min()!, maxLat: coords.map(\.lat).max()!, minLon: coords.map(\.lon).min()!,
                                      maxLon: coords.map(\.lon).max()!, distance: 40_000, coords: coords.map { ($0.lat, $0.lon, 20) }, topSpeed: 20))
            }
        }
        try diary.append(points.sorted { $0.t < $1.t })
        try diary.saveTripLines(lines.sorted { $0.start < $1.start }, replacingFrom: .distantPast)
        try diary.saveDays(days, from: "0000-00-00")
        try diary.saveSteps(steps)
        let place = { (id: Int64, name: String, p: (lat: Double, lon: Double)) in
            Place(id: id, name: name, cells: [PlaceGrid.cell(lat: p.lat, lon: p.lon): 30 * 3600], updatedAt: now, lastVisit: now,
                  totalSeconds: 30 * 3600, visits: 7, isCandidate: false, realDays: Set((0..<7).map { Int((now.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())) / 86_400) - $0 }))
        }
        try diary.savePlaces([place(1, "Home", home), place(2, "Work", work)], removing: [])
        try diary.saveVisits(visits)
        try diary.note(zone: TimeZone.current.identifier, at: now)
        try diary.updateSpans(from: .distantPast, now: now)
        return diary
    }
}
