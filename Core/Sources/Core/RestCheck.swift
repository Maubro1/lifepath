import Foundation

/// Finds rests that GPS contradicts: "still" points over 1 km from where a fix or another rest had the phone within the last 10 minutes.
/// Filled-in rests at one place during a trip (what wrote them is unknown) made the app learn a second spot as part of that place; from then
/// on every rest at the second spot was stored at the first.
public struct RestCheck {
    public private(set) var moved: [(key: Double, lat: Double, lon: Double)] = []   // rests that happened, but somewhere else
    public private(set) var removed: [Double] = []                                  // rests in the middle of a trip: they never happened
    private var anchor: (t: Date, lat: Double, lon: Double, reach: Double)?         // where the phone was last; reach: the doubt of a rough fix
    private var lastFix: FilteredPoint?
    private var open = 0   // how many of `moved`, from the end, came after the last precise fix

    public init() {}

    /// Points in time order; `key` is the stored time, untouched by any conversion.
    public mutating func add(_ p: FilteredPoint, key: Double) {
        switch p.kind {
        case .still:
            guard let a = anchor, p.t.timeIntervalSince(a.t) <= 600, Geo.distance(p.lat, p.lon, a.lat, a.lon) > 1000 + a.reach else {
                anchor = (p.t, p.lat, p.lon, 0); return
            }
            if a.reach > 0 { removed.append(key) } else { moved.append((key, a.lat, a.lon)); open += 1 }
            anchor?.t = p.t
        case .rough:
            if anchor.map({ p.t.timeIntervalSince($0.t) > 120 }) ?? true { anchor = (p.t, p.lat, p.lon, min(p.hAcc, 1500)) }
        case .moving:
            guard p.hAcc <= 100 else { return }
            if open > 0, let l = lastFix, p.t.timeIntervalSince(l.t) <= 600, Geo.distance(l.lat, l.lon, p.lat, p.lon) > 100 {
                removed += moved.suffix(open).map(\.key); moved.removeLast(open)
            }
            open = 0; lastFix = p; anchor = (p.t, p.lat, p.lon, 0)
        }
    }
}
