import Foundation

/// The outline around everywhere you have been: its corners, each reached on a day you can open.
public struct EdgeCorner: Sendable, Equatable {
    public var lat, lon: Double
    public var day: Date
    public init(lat: Double, lon: Double, day: Date) { self.lat = lat; self.lon = lon; self.day = day }
}

public struct WorldEdges: Sendable, Equatable {
    public var everyday: [EdgeCorner]     // counterclockwise
    public var all: [EdgeCorner]          // the same when you never went far
    public var furthest: EdgeCorner?      // of everything, only when it lies outside the everyday world
    public var stages: [(label: Stage, outline: [EdgeCorner])]   // how the everyday world grew, oldest first
    public enum Stage: Sendable, Equatable { case day(Int), week(Int), month(Int), year(Int), now }
    public static func == (a: WorldEdges, b: WorldEdges) -> Bool { a.everyday == b.everyday && a.all == b.all && a.furthest == b.furthest }
}

public enum Edges {
    static let far = 4.0   // a day this many times further than nearly all others is a journey, not your everyday world

    /// `lines`: every trip as drawn, with its local day, in time order.
    public static func find(_ lines: [(day: Date, coords: [(lat: Double, lon: Double)])], home: (lat: Double, lon: Double)) -> WorldEdges? {
        // One small outline per day, so a life of trips never has to be compared point by point.
        var days: [(day: Date, outline: [EdgeCorner], reach: Double)] = []
        for l in lines {
            let corners = l.coords.map { EdgeCorner(lat: $0.lat, lon: $0.lon, day: l.day) }
            if days.last?.day == l.day { days[days.count - 1].outline = hull(days[days.count - 1].outline + hull(corners)) } else { days.append((l.day, hull(corners), 0)) }
        }
        guard let first = days.first?.day, let last = days.last?.day else { return nil }
        for i in days.indices { days[i].reach = days[i].outline.map { Geo.distance(home.lat, home.lon, $0.lat, $0.lon) }.max() ?? 0 }
        let sorted = days.map(\.reach).sorted(), usual = max(sorted[min(sorted.count - 1, sorted.count * 9 / 10)], 25_000)   // 100 km at least
        let everyday = sorted.last! > far * usual ? days.filter { $0.reach <= far * usual } : days
        let all = hull(days.flatMap(\.outline)), near = hull(everyday.flatMap(\.outline))
        guard near.count >= 3 else { return nil }
        let age = Int((last.timeIntervalSince(first) / 86_400).rounded())
        var marks: [(WorldEdges.Stage, Int)] = [(.day(1), 0), (.week(1), 6), (.month(1), 30), (.month(3), 91), (.year(1), 365)]
        marks += (2..<max(3, age / 365 + 1)).map { (.year($0), $0 * 365) }
        let stages = marks.filter { $0.1 < age }.suffix(3).map { m in
            (label: m.0, outline: hull(everyday.filter { $0.day.timeIntervalSince(first) < Double(m.1) * 86_400 + 43_200 }.flatMap(\.outline)))
        }
        return WorldEdges(everyday: near, all: all, furthest: everyday.count == days.count ? nil : all.max {
            Geo.distance(home.lat, home.lon, $0.lat, $0.lon) < Geo.distance(home.lat, home.lon, $1.lat, $1.lon)
        }, stages: stages + [(.now, near)])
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
