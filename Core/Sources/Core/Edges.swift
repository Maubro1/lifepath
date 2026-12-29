import Foundation

/// The outline around everywhere you have been: its corners, each reached on a day you can open.
public struct EdgeCorner: Sendable, Equatable {
    public var lat, lon: Double
    public var day: Date
    public init(lat: Double, lon: Double, day: Date) { self.lat = lat; self.lon = lon; self.day = day }
}

/// A day that stretched your world.
public struct EdgeStep: Sendable, Equatable {
    public var day: Date
    public var outline: [EdgeCorner]   // counterclockwise, from that day on
    public var across: Double          // metres between the two corners furthest apart
}

public struct WorldEdges: Sendable, Equatable {
    public var steps: [EdgeStep]          // how the everyday world grew, oldest first, never empty
    public var all: [EdgeCorner]          // journeys too; the same when you never went far
    public var furthest: EdgeCorner?      // of everything, only when it lies outside the everyday world
    public var first, last: Date          // days with a trip
    public var everyday: [EdgeCorner] { steps.last?.outline ?? [] }
    /// The world as it was on that day.
    public func at(_ day: Date) -> EdgeStep? { steps.last { $0.day <= day } }
}

public enum Edges {
    /// `lines`: every trip as drawn, with its local day, in time order.
    public static func find(_ lines: [(day: Date, coords: [(lat: Double, lon: Double)])], home: (lat: Double, lon: Double)) -> WorldEdges? {
        // One small outline per day, so a life of trips never has to be compared point by point.
        var days: [(day: Date, outline: [EdgeCorner], reach: Double)] = []
        for l in lines where !l.coords.isEmpty {
            let corners = l.coords.map { EdgeCorner(lat: $0.lat, lon: $0.lon, day: l.day) }
            if days.last?.day == l.day { days[days.count - 1].outline = hull(days[days.count - 1].outline + hull(corners)) } else { days.append((l.day, hull(corners), 0)) }
        }
        guard let first = days.first?.day, let last = days.last?.day else { return nil }
        for i in days.indices { days[i].reach = days[i].outline.map { Geo.distance(home.lat, home.lon, $0.lat, $0.lon) }.max() ?? 0 }
        let limit = everydayReach(days.map(\.reach)), everyday = days.filter { $0.reach <= limit }
        let all = hull(days.flatMap(\.outline))
        let flat = Flat(home)
        var steps: [EdgeStep] = [], now: [EdgeCorner] = [], across = 0.0
        for d in everyday {
            var left = d.outline, grew = false
            while true {   // a few hundred metres further is GPS or the other side of the street; the first to get there keeps the corner
                let least = max(300, across / 100)
                left = left.filter { flat.gap(now, $0) > least }
                guard let next = left.max(by: { flat.gap(now, $0) < flat.gap(now, $1) }) else { break }
                now = hull(now + [next]); across = width(now); grew = true
                left.removeAll { $0 == next }
            }
            if grew { steps.append(EdgeStep(day: d.day, outline: now, across: across)) }
        }
        guard !steps.isEmpty else { return nil }
        return WorldEdges(steps: steps, all: all, furthest: everyday.count == days.count ? nil : all.max {
            Geo.distance(home.lat, home.lon, $0.lat, $0.lon) < Geo.distance(home.lat, home.lon, $1.lat, $1.lon)
        }, first: first, last: last)
    }

    /// How far your ordinary days go. A journey goes over three times as far and over 15 km, on at most one time in ten.
    static func everydayReach(_ reach: [Double]) -> Double {
        let sorted = reach.sorted()
        for i in sorted.indices.dropLast() where sorted[i + 1] > 3 * max(sorted[i], 5000) && Double(i + 1) >= 0.6 * Double(sorted.count) {
            let journeys = reach.indices.filter { reach[$0] > sorted[i] && ($0 == 0 || reach[$0 - 1] <= sorted[i]) }.count   // days in a row are one
            if i >= 2, Double(journeys) <= max(1, Double(reach.count) / 10) { return sorted[i] }
        }
        return .infinity
    }

    /// The outline when it is pulled to a spot; the same one when that lies inside.
    public static func pulled(_ outline: [EdgeCorner], to p: EdgeCorner) -> [EdgeCorner] { hull(outline + [p]) }

    /// Metres from the outline to a spot outside it, 0 inside.
    public static func gap(_ outline: [EdgeCorner], _ p: EdgeCorner) -> Double { Flat((p.lat, p.lon)).gap(outline, p) }

    static func width(_ o: [EdgeCorner]) -> Double {
        var most = 0.0
        for i in o.indices { for j in o.indices where j > i { most = max(most, Geo.distance(o[i].lat, o[i].lon, o[j].lat, o[j].lon)) } }
        return most
    }

    /// Metres on a flat map around one spot.
    private struct Flat {
        let lat, lon, k: Double
        init(_ at: (lat: Double, lon: Double)) { lat = at.lat; lon = at.lon; k = cos(at.lat * .pi / 180) }
        func xy(_ c: EdgeCorner) -> (Double, Double) { ((c.lon - lon) * k * 111_195, (c.lat - lat) * 111_195) }

        func gap(_ o: [EdgeCorner], _ c: EdgeCorner) -> Double {
            guard !o.isEmpty else { return .infinity }
            let p = xy(c), q = o.map(xy)
            var inside = q.count > 2, best = Double.infinity
            for i in q.indices {
                let a = q[i], b = q[(i + 1) % q.count], x = b.0 - a.0, y = b.1 - a.1, l = x * x + y * y
                if x * (p.1 - a.1) - y * (p.0 - a.0) < 0 { inside = false }
                let t = l > 0 ? min(max(((p.0 - a.0) * x + (p.1 - a.1) * y) / l, 0), 1) : 0
                best = min(best, hypot(a.0 + x * t - p.0, a.1 + y * t - p.1))
            }
            return inside ? 0 : best
        }
    }

    /// Andrew's monotone chain on degrees: a straight line stays straight on the map we draw it on.
    // shortcut: across the date line (Fiji, Chukotka) the outline goes the long way round, upgrade if the owner ever goes there
    static func hull(_ points: [EdgeCorner]) -> [EdgeCorner] {
        let p = points.sorted { ($0.lon, $0.lat, $0.day) < ($1.lon, $1.lat, $1.day) }
        guard p.count > 2 else { return p }
        func half(_ p: [EdgeCorner]) -> [EdgeCorner] {
            var out: [EdgeCorner] = []
            for c in p {
                while out.count >= 2 {
                    let a = out[out.count - 2], b = out[out.count - 1]
                    if (b.lon - a.lon) * (c.lat - a.lat) - (b.lat - a.lat) * (c.lon - a.lon) > 0 { break }
                    out.removeLast()
                }
                out.append(c)
            }
            return Array(out.dropLast())
        }
        return half(p) + half(p.reversed())
    }
}
