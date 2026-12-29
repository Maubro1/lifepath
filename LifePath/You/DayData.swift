import Core
import Diary
import MapKit

/// Everything the page of one day shows, read off the main actor in one go.
struct DayData: Sendable {
    struct Stay: Sendable { var hours: ClosedRange<Double>; var lat, lon: Double; var placeId: Int64?; var name: String? }
    /// A trip's line in map points, with the clock hour at some of its corners.
    struct Trip: Sendable {
        var line: [MKMapPoint]
        var times: [(hour: Double, at: Int)]
        func at(_ h: Double) -> MKMapPoint? {
            guard let i = times.firstIndex(where: { $0.hour >= h }) else { return line.last }
            guard i > 0 else { return line.first }
            let a = times[i - 1], b = times[i], x = Double(a.at) + (b.hour > a.hour ? (h - a.hour) / (b.hour - a.hour) : 1) * Double(b.at - a.at)
            let n = min(Int(x), line.count - 1), m = min(n + 1, line.count - 1), f = x - Double(n)
            return MKMapPoint(x: line[n].x + (line[m].x - line[n].x) * f, y: line[n].y + (line[m].y - line[n].y) * f)
        }
    }
    var day: Date
    var stays: [Stay]
    var trips: [Trip]
    var parts: DayParts
    var before: (seen: Date, at: MKMapPoint)?   // the last sure moment before this day
    var distance: Double, moving: TimeInterval, steps: Int?, streets: Int
    var ranks: [Int64: Int]   // places by how often you slept there: their colours in Where you slept

    enum Spot { case sure(MKMapPoint), last(MKMapPoint, hour: Double?), none }

    /// Where you were; when that isn't known, the last sure place.
    func spot(at h: Double) -> Spot {
        guard let i = parts.index(at: h) else { return before.map { .last($0.at, hour: nil) } ?? .none }
        switch parts.pieces[i].kind {
        case let .stay(n): return .sure(point(stays[n]))
        case .moving:
            if let t = trips.first(where: { ($0.times.first?.hour ?? 25) <= h && h <= ($0.times.last?.hour ?? -1) }), let p = t.at(h) { return .sure(p) }
            // Between a line's end and the next stay: from the one to the other.
            let from = parts.pieces[i].from, to = parts.pieces[i].to
            let a = trips.last { ($0.times.last?.hour ?? 25) <= h }.flatMap { t in t.times.last.map { ($0.hour, t.line.last!) } }.flatMap { $0.0 >= from ? $0 : nil } ?? edge(i - 1).map { (from, $0) }
            let b = trips.first { ($0.times.first?.hour ?? -1) >= h }.flatMap { t in t.times.first.map { ($0.hour, t.line[0]) } }.flatMap { $0.0 <= to ? $0 : nil } ?? edge(i + 1).map { (to, $0) }
            guard let a, let b else { return (a ?? b).map { .sure($0.1) } ?? .none }
            let f = b.0 > a.0 ? (h - a.0) / (b.0 - a.0) : 0
            return .sure(MKMapPoint(x: a.1.x + (b.1.x - a.1.x) * f, y: a.1.y + (b.1.y - a.1.y) * f))
        case .unknown:
            let from = parts.pieces[i].from
            if i > 0, case let .sure(p) = spot(at: from - 0.001) { return .last(p, hour: from) }
            return before.map { .last($0.at, hour: nil) } ?? .none
        }
    }

    private func edge(_ i: Int) -> MKMapPoint? {
        guard parts.pieces.indices.contains(i), case let .stay(n) = parts.pieces[i].kind else { return nil }
        return point(stays[n])
    }
    private func point(_ s: Stay) -> MKMapPoint { MKMapPoint(CLLocationCoordinate2D(latitude: s.lat, longitude: s.lon)) }

    /// Everything of this day, for the whole-day view.
    var all: [MKMapPoint] {
        let a = stays.map(point) + trips.flatMap(\.line)
        return a.isEmpty ? before.map { [$0.at] } ?? [] : a
    }

    static func load(_ day: Date, bike: Bool, places: [Place]) async -> DayData? {
        guard let diary = await Recorder.shared.readDiary else { return nil }
        return await Task.detached(priority: .userInitiated) { try? read(day, diary, bike: bike, places: places) }.value
    }

    private static func read(_ day: Date, _ diary: Diary, bike: Bool, places: [Place]) throws -> DayData? {
        let key = Days.key(day, .current), now = Date()
        // In the clock of where you were that day, also after a trip across time zones.
        guard let local = try diary.zones().days(from: day.addingTimeInterval(-86_400), to: day.addingTimeInterval(2 * 86_400)).first(where: { $0.key == key }) else { return nil }
        let names = Dictionary(places.filter { $0.isRecalled(at: now) }.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let end = local.end > now ? local.clock(now) : 24
        let stays = try diary.stays(from: local.start, to: local.end).compactMap { s in
            local.hours(s.span.start, s.span.end).map { Stay(hours: $0, lat: s.span.lat, lon: s.span.lon, placeId: s.placeId, name: s.placeId.flatMap { names[$0] ?? nil }) }
        }
        let moves = try diary.spans(from: local.start, to: local.end).filter { $0.kind != .stay }
        let points = try diary.points(from: local.start.addingTimeInterval(-86_400), to: local.end.addingTimeInterval(86_400)).filter { $0.hAcc <= 200 }
        let trips = try diary.tripLines(from: local.start, to: local.end).compactMap { l -> Trip? in
            guard l.coords.count > 1 else { return nil }
            // Corners close enough together for a dot that runs over them.
            var line: [(lat: Double, lon: Double)] = []
            let gap = max(20, l.distance / 600)
            for (a, b) in zip(l.coords, l.coords.dropFirst()) {
                let n = max(1, min(400, Int(Geo.distance(a.lat, a.lon, b.lat, b.lon) / gap)))
                for i in 0..<n { let f = Double(i) / Double(n); line.append((a.lat + (b.lat - a.lat) * f, a.lon + (b.lon - a.lon) * f)) }
            }
            line.append((l.coords.last!.lat, l.coords.last!.lon))
            let track = points.filter { $0.t >= l.start && $0.t <= l.end }, step = max(1, track.count / 150)
            let some = track.indices.filter { $0 % step == 0 || $0 == track.count - 1 }.map { track[$0] }
            var times = zip(some, DayParts.follow(line, some.map { ($0.lat, $0.lon) })).map { (t: $0.t, at: $1) }
            if times.count < 2 { times = [(l.start, 0), (l.end, line.count - 1)] }
            // The part on this day only: a trip over midnight goes on in the next one.
            guard let first = times.lastIndex(where: { $0.t <= local.start }) ?? times.indices.first, let last = times.firstIndex(where: { $0.t >= local.end }) ?? times.indices.last, first < last else { return nil }
            let from = times[first].at, to = max(from + 1, times[last].at)
            guard to < line.count else { return nil }
            return Trip(line: line[from...to].map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) },
                        times: times[first...last].map { (local.clock($0.t), $0.at - from) })
        }
        let parts = DayParts(stays: stays.map { ($0.hours, $0.placeId) }, recorded: moves.compactMap { local.hours($0.start, $0.end) }, end: end)
        let last = try diary.spans(from: local.start.addingTimeInterval(-30 * 86_400), to: local.start).last { $0.start < local.start }
        let summary = try diary.days().first { $0.summary.day == key }
        var ranks: [Int64: Int] = [:]
        if let habits = try HabitData.read(diary) { for (i, s) in habits.spots.enumerated() { if let id = s.placeId, ranks[id] == nil { ranks[id] = i } } }
        return DayData(day: day, stays: stays, trips: trips, parts: parts,
                       before: last.map { (min($0.end, local.start), MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon))) },
                       distance: summary?.summary.distance ?? 0, moving: summary?.summary.movingTime ?? 0, steps: summary?.steps,
                       streets: (try? diary.newStreets(from: local.start, to: local.end, bike: bike)) ?? 0, ranks: ranks)
    }
}
