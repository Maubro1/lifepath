import Foundation

/// How the map draws your lines.
public enum LineLook {
    /// The zoom (a screen point is 2^5 map points, about 3 m in the Netherlands) whose lines closer zooms show enlarged: more detail than
    /// this looked messy. Measured from the owner's own screenshot (26 Dec).
    public static let closest = 5
    /// Line thickness as a share of 3 points, the two sliders in Settings: streets taken once, and streets taken `many` times or more
    /// (owner, 26 and 27 Dec).
    public static let once = 0.8, onceRange = 0.4...1.6, often = 2.0, oftenRange = 0.4...3.6
    public static let many = 40.0

    /// The thickness after `passes` trips. A few more trips hardly show at first (owner, 25 Dec: it got thick too quickly).
    public static func width(_ passes: Double, once: Double, often: Double) -> Double {
        once + (often - once) * pow(Swift.max(0, Swift.min(1, (passes - 1) / (many - 1))), 0.7)
    }
}
