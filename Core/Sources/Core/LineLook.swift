import Foundation

/// How the map draws your lines.
public enum LineLook {
    /// The zoom (a screen point is 2^5 map points, about 3 m in the Netherlands) whose lines closer zooms show enlarged: more detail than
    /// this looked messy. Measured from the owner's own screenshot (26 Dec).
    public static let closest = 5
    /// Line thickness as a share of 3 points, the slider with two handles in Settings: the two ends of one scale, from a street
    /// taken once to one taken `many` times or more, with every other street in between
    /// (owner, 26 and 27 Dec). The standard draws as wide as 0.9.45 did, the owner's golden standard: 2.6 and 6.7 points.
    public static let once = 0.9, often = 2.45, range = 0.2...9.0   // thinner than 0.6 points a line breaks up in the pixels its outline is made of
    public static let many = 40.0

    /// Where a thickness is on the slider, 0 to 1, and back in steps of 0.05. By ratio: thin lines need the finest control.
    public static func place(_ width: Double) -> Double {
        log(Swift.max(range.lowerBound, Swift.min(range.upperBound, width)) / range.lowerBound) / log(range.upperBound / range.lowerBound)
    }
    public static func width(at place: Double) -> Double {
        let w = range.lowerBound * pow(range.upperBound / range.lowerBound, Swift.max(0, Swift.min(1, place)))
        return (w * 20).rounded() / 20
    }

    /// The thickness after `passes` trips. A few more trips hardly show at first (owner, 25 Dec: it got thick too quickly).
    public static func width(_ passes: Double, once: Double, often: Double) -> Double {
        once + (often - once) * pow(Swift.max(0, Swift.min(1, (passes - 1) / (many - 1))), 0.7)
    }
}
