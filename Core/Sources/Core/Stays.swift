import Foundation

/// Time spent at one spot, told by position alone: what the recorder called the points then doesn't matter.
public struct Stay: Sendable, Equatable {
    public var start, end: Date
    public var lat, lon: Double
    public init(start: Date, end: Date, lat: Double, lon: Double) { self.start = start; self.end = end; self.lat = lat; self.lon = lon }
}

/// Not from the points' kind: a false leaving alarm can mark a whole night as moving, and `.still` points end minutes early.
public enum Stays {
    static let radius = 100.0                    // m around the stay's middle, plus half the fix's own error (at most 25 m)
    static let hold: TimeInterval = 180          // away this long ends it, at the last fix inside
    static let minimum: TimeInterval = 600
    static let rejoin: TimeInterval = 1200       // back at the same spot within this: one stay
    static let silence: TimeInterval = 13 * 3600 // longer without any fix says nothing about where you were

    /// `points` in time order. A stay still going on at the last point is returned too.
    public static func find(_ points: [FilteredPoint]) -> [Stay] {
        let p = points.filter { $0.kind != .rough && (0...100).contains($0.hAcc) }
        var out: [Stay] = [], i = 0
        while i < p.count {
            var lat = p[i].lat, lon = p[i].lon, weight = 1.0, last = p[i].t
            let start = last
            var away: Int?, next: Int?, k = i + 1
            while k < p.count {
                let x = p[k]
                if x.t.timeIntervalSince(last) > silence { next = k; break }
                func inside(_ q: FilteredPoint) -> Bool { Geo.distance(q.lat, q.lon, lat, lon) <= radius + min(q.hAcc, 50) / 2 }
                if inside(x) {
                    let w = (min(x.t.timeIntervalSince(last), 60) + 1) / max(x.hAcc, 5)
                    weight += w; lat += (x.lat - lat) * w / weight; lon += (x.lon - lon) * w / weight
                    last = x.t; away = nil; k += 1
                    continue
                }
                // One wild fix between two inside, minutes apart at most, is no leaving.
                if away == nil, k + 1 < p.count, p[k + 1].t.timeIntervalSince(last) <= hold, inside(p[k + 1]) { k += 1; continue }
                let left = away ?? k
                away = left
                if last.timeIntervalSince(start) < minimum {   // no stay yet: the window slides to the first fix near this one
                    next = (i + 1..<k).first { Geo.distance(p[$0].lat, p[$0].lon, x.lat, x.lon) <= radius } ?? k
                    break
                }
                if Geo.distance(x.lat, x.lon, lat, lon) > 1000 || (k > left && x.t.timeIntervalSince(p[left].t) >= hold) { next = left; break }
                k += 1
            }
            if last.timeIntervalSince(start) >= minimum {
                if let b = out.last, start.timeIntervalSince(b.end) <= rejoin, Geo.distance(b.lat, b.lon, lat, lon) <= radius {
                    out[out.count - 1].end = last
                } else { out.append(Stay(start: start, end: last, lat: lat, lon: lon)) }
            }
            guard let next else { break }
            i = next
        }
        return out
    }
}
