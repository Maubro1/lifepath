import Foundation

/// The phone's time zones over the years, so a day abroad keeps its own clock after you are home again.
public struct Zones: Sendable {
    private let entries: [(since: Date, zone: TimeZone)]
    /// In time order; an unknown name is skipped.
    public init(_ entries: [(since: Date, name: String)]) {
        self.entries = entries.compactMap { e in TimeZone(identifier: e.name).map { (e.since, $0) } }.sorted { $0.since < $1.since }
    }
    public func zone(at t: Date) -> TimeZone { (entries.last { $0.since <= t } ?? entries.first)?.zone ?? .current }

    /// Every local day from the one holding `from` to the one holding `to`.
    public func days(from: Date, to: Date) -> [LocalDay] {
        guard from <= to else { return [] }
        func calendar(_ t: Date) -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = zone(at: t); return c }
        var out: [LocalDay] = [], start = calendar(from).startOfDay(for: from)
        while start <= to {
            let c = calendar(start.addingTimeInterval(43_200))   // on a day you fly, the zone you are in at noon
            let next = c.startOfDay(for: start.addingTimeInterval(36 * 3600)), later = calendar(next.addingTimeInterval(43_200)).startOfDay(for: next.addingTimeInterval(6 * 3600))
            let end = later > start ? later : next
            out.append(LocalDay(key: Days.key(start.addingTimeInterval(43_200), c), start: start, end: end, zone: c.timeZone))
            start = end
        }
        return out
    }
}

public struct LocalDay: Sendable, Equatable {
    public let key: String   // "yyyy-MM-dd"
    public let start, end: Date
    public let zone: TimeZone

    /// What the clock said at `t`, in hours, 0...24. Right on the two days a year with 23 or 25 hours too.
    public func clock(_ t: Date) -> Double {
        func wall(_ d: Date) -> Double { d.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: d)) }
        let day = (wall(start.addingTimeInterval(43_200)) / 86_400).rounded(.down) * 86_400
        return min(max((wall(t) - day) / 3600, 0), 24)
    }

    /// The part of a stretch inside this day, in clock hours.
    public func hours(_ a: Date, _ b: Date) -> ClosedRange<Double>? {
        guard b > start, a < end else { return nil }
        let x = a <= start ? 0 : clock(a), y = b >= end ? 24 : clock(b)
        return x < y ? x...y : nil
    }
}

/// Sunrise and sunset from the place and the date (NOAA's formula, within about a minute of the official times).
public enum Sun {
    public enum Light: Sendable, Equatable { case up(Date, Date), always, never }

    public static func light(on day: LocalDay, lat: Double, lon: Double) -> Light {
        let noon = day.start.addingTimeInterval(43_200)
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let g = 2 * Double.pi / 365 * (Double(utc.ordinality(of: .day, in: .year, for: noon)!) - 0.5)
        let equation = 229.18 * (0.000075 + 0.001868 * cos(g) - 0.032077 * sin(g) - 0.014615 * cos(2 * g) - 0.040849 * sin(2 * g))
        let tilt: Double = {
            let a = 0.006918 - 0.399912 * cos(g) + 0.070257 * sin(g), b = 0.000907 * sin(2 * g) - 0.006758 * cos(2 * g)
            return a + b - 0.002697 * cos(3 * g) + 0.00148 * sin(3 * g)
        }()
        let la = lat * .pi / 180
        let c = (cos(90.833 * .pi / 180) - sin(la) * sin(tilt)) / (cos(la) * cos(tilt))
        if c < -1 { return .always }
        if c > 1 { return .never }
        // The sun's highest point nearest to noon on the clock.
        var high = (noon.timeIntervalSince1970 / 86_400).rounded(.down) * 86_400 + (720 - 4 * lon - equation) * 60
        high += ((noon.timeIntervalSince1970 - high) / 86_400).rounded() * 86_400
        let half = acos(c) * 180 / .pi / 15 * 3600
        return .up(Date(timeIntervalSince1970: high - half), Date(timeIntervalSince1970: high + half))
    }
}

/// One day of the Time outside picture, in clock hours.
public struct OutsideDay: Sendable, Equatable {
    public var day: LocalDay
    public var recorded: [ClosedRange<Double>]
    public var sun: ClosedRange<Double>?   // nil: the sun stays down, or the place is unknown
    public var light: [ClosedRange<Double>], dark: [ClosedRange<Double>]
    public var outside: Double { (light + dark).reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
}

public struct OutsideFacts: Sendable, Equatable {
    public var hours: [Double]        // hours outside per hour of the clock, all days together
    public var busiest: Int?
    public var usual: Double?         // hours outside on the middle one of the well recorded days
    public var daylight: Double?      // share
    public var firstOut, lastIn: Double?
    public var days: Int              // well recorded ones
}

public enum Outside {
    /// `spans` in time order, of every kind, overlapping `days`.
    public static func days(_ days: [LocalDay], _ spans: [Span]) -> [OutsideDay] {
        var from = 0, seen: Span?
        return days.map { d in
            while from < spans.count, spans[from].end <= d.start { seen = spans[from]; from += 1 }
            var recorded: [ClosedRange<Double>] = [], out: [ClosedRange<Double>] = [], here: Span? = nil
            let noon = d.start.addingTimeInterval(43_200)
            for s in spans[from...] {
                if s.start >= d.end { break }
                guard let h = d.hours(s.start, s.end) else { continue }
                if s.kind == .outside { out.append(h) } else { recorded.append(h) }
                if here == nil || s.start <= noon { here = s }
            }
            var sun: ClosedRange<Double>?
            if let p = here ?? seen {
                switch Sun.light(on: d, lat: p.lat, lon: p.lon) {
                case .always: sun = 0...24
                case .never: sun = nil
                case let .up(a, b): sun = d.hours(a, b)
                }
            }
            var light: [ClosedRange<Double>] = [], dark: [ClosedRange<Double>] = []
            for o in out {
                guard let s = sun, s.overlaps(o) else { dark.append(o); continue }
                let a = max(o.lowerBound, s.lowerBound), b = min(o.upperBound, s.upperBound)
                if b > a { light.append(a...b) }
                if o.lowerBound < a { dark.append(o.lowerBound...a) }
                if o.upperBound > b { dark.append(b...o.upperBound) }
            }
            return OutsideDay(day: d, recorded: joined(recorded), sun: sun, light: light, dark: dark)
        }
    }

    private static func joined(_ r: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for x in r.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let l = out.last, x.lowerBound <= l.upperBound + 0.02 { out[out.count - 1] = l.lowerBound...max(l.upperBound, x.upperBound) } else { out.append(x) }
        }
        return out
    }

    public static func facts(_ days: [OutsideDay]) -> OutsideFacts {
        var hours = [Double](repeating: 0, count: 24), light = 0.0, all = 0.0, first: [Double] = [], last: [Double] = [], usual: [Double] = []
        for d in days {
            let out = (d.light + d.dark).sorted { $0.lowerBound < $1.lowerBound }
            for o in out { for h in Int(o.lowerBound)..<min(24, Int(o.upperBound.rounded(.up))) { hours[h] += min(o.upperBound, Double(h + 1)) - max(o.lowerBound, Double(h)) } }
            light += d.light.reduce(0) { $0 + $1.upperBound - $1.lowerBound }; all += d.outside
            let morning = out.filter { $0.lowerBound >= 4 }   // before that it is still last night
            if let a = morning.first, let b = morning.last { first.append(a.lowerBound); last.append(b.upperBound) }
            if d.recorded.reduce(0, { $0 + $1.upperBound - $1.lowerBound }) >= 12 { usual.append(d.outside) }
        }
        func middle(_ x: [Double]) -> Double? { x.isEmpty ? nil : x.sorted()[x.count / 2] }
        return OutsideFacts(hours: hours, busiest: all > 0 ? hours.indices.max { hours[$0] < hours[$1] } : nil, usual: middle(usual),
                            daylight: all > 0 ? light / all : nil, firstOut: middle(first), lastIn: middle(last), days: usual.count)
    }
}

/// Where each night was spent. A night carries the date of its evening.
public struct Night: Sendable, Equatable {
    public var day: String
    public var date: Date             // noon of that evening's day
    public var spot: Int?             // index into the spots, nil: not known
    public var byHand: Bool
}

public struct SleepSpot: Sendable, Equatable {
    public var lat, lon: Double
    public var placeId: Int64?        // the pin it belongs to
    public var nights: Int
}

public enum Nights {
    static let latest = 10.0, least = 2.0   // the longest stay between 0:00 and 10:00, of two hours at least
    static let pinReach = 120.0, sameSpot = 150.0

    /// `stays` with the place each belongs to; only `pins`, the visible places, give a spot its name. `fixed`: nights filled in by hand, by date.
    public static func find(_ days: [LocalDay], stays: [(span: Span, placeId: Int64?)], pins: [(id: Int64, lat: Double, lon: Double)],
                            fixed: [String: (lat: Double, lon: Double)]) -> (nights: [Night], spots: [SleepSpot]) {
        var spots: [SleepSpot] = [], nights: [Night] = [], from = 0
        let visible = Set(pins.map(\.id))
        func spot(_ lat: Double, _ lon: Double, _ id: Int64?) -> Int {
            let pin = id.flatMap { visible.contains($0) ? $0 : nil } ?? Nights.pin(lat, lon, pins)
            if let i = spots.firstIndex(where: { pin != nil ? $0.placeId == pin : $0.placeId == nil && Geo.distance($0.lat, $0.lon, lat, lon) <= sameSpot }) { return i }
            spots.append(SleepSpot(lat: lat, lon: lon, placeId: pin, nights: 0))
            return spots.count - 1
        }
        for (evening, morning) in zip(days, days.dropFirst()) {
            while from < stays.count, stays[from].span.end <= morning.start { from += 1 }
            var best: (hours: Double, stay: (span: Span, placeId: Int64?))?
            for s in stays[from...] {
                if s.span.start >= morning.end { break }
                guard let h = morning.hours(s.span.start, s.span.end) else { continue }
                let slept = min(h.upperBound, latest) - h.lowerBound
                if slept >= least, slept > best?.hours ?? 0 { best = (slept, s) }
            }
            let hand = fixed[evening.key]
            let i = hand.map { spot($0.lat, $0.lon, nil) } ?? best.map { spot($0.stay.span.lat, $0.stay.span.lon, $0.stay.placeId) }
            if let i { spots[i].nights += 1 }
            nights.append(Night(day: evening.key, date: evening.start.addingTimeInterval(43_200), spot: i, byHand: hand != nil))
        }
        return (nights, spots)
    }

    public static func pin(_ lat: Double, _ lon: Double, _ pins: [(id: Int64, lat: Double, lon: Double)]) -> Int64? {
        pins.map { (id: $0.id, d: Geo.distance($0.lat, $0.lon, lat, lon)) }.filter { $0.d <= pinReach }.min { $0.d < $1.d }?.id
    }
}
