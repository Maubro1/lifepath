import Foundation

/// Finds rests that GPS contradicts: "still" points over 1 km from where a fix or another rest had the phone within the last 10 minutes,
/// too far to have got there, and over 1 km from the next precise fix as well. In doubt a rest stays as it is.
/// Filled-in rests at one place during a trip (the phone's clock was set ahead and back, see `SafeClock`) made the app learn a second spot as part
/// of that place; from then on every rest at the second spot was stored at the first.
public struct RestCheck {
    public private(set) var moved: [(key: Double, lat: Double, lon: Double)] = []   // rests that happened, but somewhere else
    public private(set) var removed: [Double] = []                                  // rests in the middle of a trip: they never happened
    private typealias Spot = (lat: Double, lon: Double)
    private var anchor: (t: Date, lat: Double, lon: Double, reach: Double)?         // where the phone was last; reach: the doubt of a rough fix
    private var lastFix: FilteredPoint?
    private var open: [(key: Double, at: Spot, from: Spot?)] = []   // contradicted rests waiting for the next precise fix; from: nil after a rough one
    private var wrong: Spot?                                        // where the last corrected rest was stored

    public init() {}

    /// Points in time order; `key` is the stored time, untouched by any conversion.
    public mutating func add(_ p: FilteredPoint, key: Double) {
        func far(_ s: Spot) -> Double { Geo.distance(p.lat, p.lon, s.lat, s.lon) }
        switch p.kind {
        case .still:
            // Reachable in that time (over 50 m/s is not): a ride without GPS, unless rests on this very spot were wrong before.
            guard let a = anchor, case let dt = p.t.timeIntervalSince(a.t), dt <= 600, case let d = far((a.lat, a.lon)) - a.reach, d > 1000,
                  d > 50 * dt || [open.last?.at, wrong].contains(where: { $0.map { far($0) <= 100 } ?? false }) else {
                anchor = (p.t, p.lat, p.lon, 0)
                open.removeAll { $0.from == nil && far($0.at) <= 1000 }   // still there 10 min after the rough fix: that one was wrong
                return
            }
            open.append((key, (p.lat, p.lon), a.reach > 0 ? nil : (a.lat, a.lon)))
            if a.reach == 0 { anchor?.t = p.t }
        case .rough:
            let reach = min(p.hAcc, 1500)
            if anchor.map({ p.t.timeIntervalSince($0.t) > 120 || far(($0.lat, $0.lon)) > 1000 + reach }) ?? true { anchor = (p.t, p.lat, p.lon, reach) }
        case .moving:
            guard p.hAcc <= 100 else { return }
            let riding = lastFix.map { p.t.timeIntervalSince($0.t) <= 600 && far(($0.lat, $0.lon)) > 100 } ?? false
            for r in open where far(r.at) > 1000 {
                if riding || r.from == nil { removed.append(r.key) } else if let f = r.from, far(f) <= 1000 { moved.append((r.key, f.lat, f.lon)) } else { continue }
                wrong = r.at
            }
            open = []; lastFix = p; anchor = (p.t, p.lat, p.lon, 0)
        }
    }
}
