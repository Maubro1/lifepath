import Foundation

/// A stretch of time told by the points alone: a stay, a stretch outside on foot or by bike, or time that was recorded at all.
/// `lat`, `lon`: the middle of a stay, else where it began.
public struct Span: Sendable, Equatable {
    public enum Kind: String, Sendable { case stay, outside, recorded }
    public var kind: Kind
    public var start, end: Date
    public var lat, lon: Double
    public init(kind: Kind, start: Date, end: Date, lat: Double, lon: Double) {
        self.kind = kind; self.start = start; self.end = end; self.lat = lat; self.lon = lon
    }
}

public enum Spans {
    static let silence: TimeInterval = 1800    // resting stores a point at least every 15 min, so half an hour without one is a gap

    /// `vehicles`: stretches the trips call a ride. A second witness only: a tram in traffic is as slow as a bike.
    public static func find(_ points: [FilteredPoint], vehicles: [(start: Date, end: Date)]) -> [Span] {
        let stays = Stays.find(points).map { Span(kind: .stay, start: $0.start, end: $0.end, lat: $0.lat, lon: $0.lon) }
        return (stays + outside(points, vehicles: vehicles) + recorded(points)).sorted { $0.start < $1.start }
    }

    /// Without a hole of half an hour (resting stores a point every 15 min), cut at each UTC midnight so a stretch never grows endless.
    static func recorded(_ points: [FilteredPoint]) -> [Span] {
        var out: [Span] = []
        for p in points {
            let midnight = Date(timeIntervalSince1970: (p.t.timeIntervalSince1970 / 86_400).rounded(.down) * 86_400)
            if let last = out.last, p.t.timeIntervalSince(last.end) <= silence {
                if last.start >= midnight { out[out.count - 1].end = p.t; continue }
                out[out.count - 1].end = midnight
                out.append(Span(kind: .recorded, start: midnight, end: p.t, lat: p.lat, lon: p.lon))
            } else { out.append(Span(kind: .recorded, start: p.t, end: p.t, lat: p.lat, lon: p.lon)) }
        }
        return out
    }

    static let further = 72.0   // m in the 4 minutes around a minute: about 90 m in 5, a stroll
    static let fast = 30.0, jog = 9.0   // km/h

    /// Minute by minute: outside when you got somewhere in the minutes around it and nothing fast was going on.
    static func outside(_ points: [FilteredPoint], vehicles: [(start: Date, end: Date)]) -> [Span] {
        let p = points.filter { (0..<60).contains($0.hAcc) }
        guard let first = p.first, let last = p.last else { return [] }
        let m0 = Int(first.t.timeIntervalSince1970 / 60), n = Int(last.t.timeIntervalSince1970 / 60) - m0 + 1
        // Where you were at the middle of each minute, nil where that isn't known.
        var at = [(lat: Double, lon: Double)?](repeating: nil, count: n), j = 0
        for m in 0..<n {
            let t = Date(timeIntervalSince1970: Double((m0 + m) * 60 + 30))
            while j < p.count, p[j].t < t { j += 1 }
            let a = p[max(j - 1, 0)], b = p[min(j, p.count - 1)], gap = b.t.timeIntervalSince(a.t)
            guard gap <= 180 || min(abs(t.timeIntervalSince(a.t)), abs(b.t.timeIntervalSince(t))) <= 90 else { continue }
            let f = gap > 0 ? min(max(t.timeIntervalSince(a.t) / gap, 0), 1) : 0
            at[m] = (a.lat + (b.lat - a.lat) * f, a.lon + (b.lon - a.lon) * f)
        }
        func moved(_ m: Int, _ w: Int) -> Double? {
            guard let a = at[max(m - w, 0)], let b = at[min(m + w, n - 1)] else { return nil }
            return Geo.distance(a.lat, a.lon, b.lat, b.lon)
        }
        let speed = (0..<n).map { m in at[m] == nil ? 0 : (moved(m, 1) ?? 0) / 2 * 0.06 }
        var ride = speed.map { $0 > fast }
        for v in vehicles where v.end >= first.t && v.start <= last.t {
            let a = max(0, Int(v.start.timeIntervalSince1970 / 60) - m0), b = min(n - 1, Int(v.end.timeIntervalSince1970 / 60) - m0)
            if a <= b { for m in a...b { ride[m] = true } }
        }
        // Quicker than a jog and touching something fast: the ride pulling up or away.
        for r in runs(speed.map { $0 > jog }) where ride[r].contains(true) { for m in r { ride[m] = true } }
        var before: Int?
        for m in 0..<n where ride[m] {   // a stop or a traffic light
            if let b = before, m - b > 1, m - b <= 4 { for k in b..<m { ride[k] = true } }
            before = m
        }
        let out = (0..<n).map { m in !ride[m] && at[m] != nil && (moved(m, 2) ?? 0) >= further }
        return runs(out).filter { $0.count >= 3 }.map { r in
            Span(kind: .outside, start: Date(timeIntervalSince1970: Double((m0 + r.lowerBound) * 60)),
                 end: Date(timeIntervalSince1970: Double((m0 + r.upperBound) * 60)), lat: at[r.lowerBound]!.lat, lon: at[r.lowerBound]!.lon)
        }
    }

    private static func runs(_ on: [Bool]) -> [Range<Int>] {
        var out: [Range<Int>] = [], from: Int?
        for i in 0...on.count {
            if i < on.count, on[i] { from = from ?? i } else if let a = from { out.append(a..<i); from = nil }
        }
        return out
    }
}
