import Foundation

/// The phone's clock checked against one nobody can set (it runs on during sleep). Set a day ahead and
/// back within minutes, the app once took that for days of rest and filled them in. A changed clock is not followed until it
/// has stayed for an hour, so the diary keeps the real time through a short change. Time zones and daylight saving never move `Date`.
public struct SafeClock: Sendable {
    static let hold: TimeInterval = 3600, slack: TimeInterval = 30   // network corrections are far smaller than the slack
    /// Seconds the phone's clock is ahead of the diary's time; 0 while it is trusted.
    public private(set) var offset: TimeInterval = 0
    private var last: (wall: Date, steady: TimeInterval)?
    private var changedAt: TimeInterval = 0
    private var followed: TimeInterval = 0   // changes followed since launch, so setting the clock back is believed at once

    public init() {}

    /// The diary's time for the phone's time `wall`; `steady`: seconds on the clock nobody can set.
    public mutating func read(wall: Date, steady: TimeInterval) -> Date {
        if let l = last {
            let jump = wall.timeIntervalSince(l.wall) - (steady - l.steady)
            if abs(jump) > Self.slack { offset += jump; changedAt = steady }
            if abs(offset) <= Self.slack { offset = 0 }   // set back
        }
        last = (wall, steady)
        return wall.addingTimeInterval(-offset)
    }

    /// A changed clock that has stayed is followed from now on: returns the change once. Everything timed must then start over.
    public mutating func follow() -> TimeInterval? {
        guard offset != 0, let l = last, l.steady - changedAt >= Self.hold || abs(offset + followed) <= Self.slack else { return nil }
        defer { followed += offset; if abs(followed) <= Self.slack { followed = 0 }; offset = 0 }
        return offset
    }
}
