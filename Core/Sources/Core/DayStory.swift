import Foundation

/// One line of a day told as a story: a stay at a place, the trip to the next one, or a stretch without any record.
public enum StoryItem: Sendable, Equatable {
    case stay(name: String, placeId: Int64?, start: Date, end: Date)
    case trip(start: Date, end: Date, time: TimeInterval, distance: Double)
    case gap(start: Date, end: Date)

    public var start: Date { switch self { case .stay(_, _, let s, _), .trip(let s, _, _, _), .gap(let s, _): s } }
}

public enum DayStory {
    static let wait: TimeInterval = 600        // a shorter stop is part of the trip: a place needs 10 min (`Places.visits`)
    static let silence: TimeInterval = 1800    // resting stores a point at least every 15 min, so half an hour without one is a gap
    static let shuffle: Double = 100           // m: less is moving about at a place

    /// Stays, trips and gaps of the day starting at `day`, in time order, clipped to that day. `recorded`: the times of its stored points,
    /// in order. Trips with no stay or gap between them are one; stays at the same place with nothing in between are one.
    /// An unnamed place is called after the nearest downloaded street. How you travelled is not told: it stays internal (stage 7).
    public static func build(day: Date, now: Date = Date(), calendar: Calendar = .current, visits: [Visit], places: [Place],
                             lines: [TripLine], recorded: [Date], nearestStreet: (Double, Double) -> String?) -> [StoryItem] {
        let end = calendar.date(byAdding: .day, value: 1, to: day)!
        let byId = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var all: [StoryItem] = []
        for v in visits where v.end > day && v.start < end {
            let p = v.placeId.flatMap { byId[$0] }
            let name = p?.name ?? p?.pin.flatMap { nearestStreet($0.lat, $0.lon) }.map { "near \($0)" } ?? "A place"
            all.append(.stay(name: name, placeId: v.placeId, start: max(v.start, day), end: min(v.end, end)))
        }
        for l in lines where l.end > day && l.start < end {
            // The line as drawn: `l.distance` leaves out train rides, whose rough fixes it skips.
            let drawn = zip(l.coords, l.coords.dropFirst()).reduce(0.0) { $0 + Geo.distance($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon) }
            let a = max(l.start, day), b = min(l.end, end), time = b.timeIntervalSince(a), whole = l.end.timeIntervalSince(l.start)
            // shortcut: a trip over midnight splits its distance by time, upgrade to timed line points if such days show odd splits
            all.append(.trip(start: a, end: b, time: time, distance: whole > 0 ? drawn * time / whole : drawn))
        }
        guard !all.isEmpty else { return [] }
        // The day's own edges count too, but today's last points may still be on their way to the diary.
        let marks = [day] + recorded.filter { $0 > day && $0 < end } + (end <= now ? [end] : [])
        for (a, b) in zip(marks, marks.dropFirst()) where b.timeIntervalSince(a) > silence { all.append(.gap(start: a, end: b)) }
        all.sort { $0.start < $1.start }

        var joined: [StoryItem] = []
        for item in all {
            if case let .trip(_, b, time, distance) = item, case let .trip(a0, b0, time0, distance0)? = joined.last {
                let hole = max(0, item.start.timeIntervalSince(b0))   // a longer stop that is no place counts as neither
                joined[joined.count - 1] = .trip(start: a0, end: max(b, b0), time: time0 + time + (hole <= wait ? hole : 0), distance: distance0 + distance)
            } else { joined.append(item) }
        }
        var out: [StoryItem] = []
        for item in joined {
            if case let .trip(_, _, _, distance) = item, distance < shuffle { continue }
            if case let .stay(_, id?, _, b) = item, case let .stay(name, id0, a0, b0)? = out.last, id == id0 {
                out[out.count - 1] = .stay(name: name, placeId: id0, start: a0, end: max(b, b0))
            } else { out.append(item) }
        }
        return out
    }
}
