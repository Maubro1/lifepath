import Foundation

/// Colour maths for the map tab; RGB components in 0...1.
public enum MapColors {
    /// Unknown speeds (< 0) take the median of the known ones, or 0 when none are known.
    public static func filledSpeeds(_ speeds: [Double]) -> [Double] {
        let known = speeds.filter { $0 >= 0 }.sorted()
        let median = known.isEmpty ? 0 : known[known.count / 2]
        return speeds.map { $0 >= 0 ? $0 : median }
    }

    /// One mode per point time: the confident stretch whose `start...end` holds it, else nil. Timed, so points read only in part still line up.
    public static func pointModes(_ stretches: [ModeStretch], times: [Date]) -> [TravelMode?] {
        let confident = stretches.filter { $0.confidence >= TravelModes.confident }
        return times.map { t in confident.first { $0.start <= t && t <= $0.end }?.mode }
    }

    /// The confident mode that covers the most time, nil when none is confident.
    public static func dominantMode(_ stretches: [ModeStretch]) -> TravelMode? {
        var total: [TravelMode: Double] = [:]
        for s in stretches where s.confidence >= TravelModes.confident { total[s.mode, default: 0] += s.end.timeIntervalSince(s.start) }
        return total.max { $0.value < $1.value || ($0.value == $1.value && $0.key.rawValue > $1.key.rawValue) }?.key
    }
}
