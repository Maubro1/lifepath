/// How the map draws your lines.
public enum LineLook {
    /// The zoom (a screen point is 2^5 map points, about 3 m in the Netherlands) whose lines closer zooms show enlarged: more detail than
    /// this looked messy. Measured from the owner's own screenshot (26 Dec).
    public static let closest = 5
    /// Line thickness as a share of the original 3 points: the slider in Settings, with the standard in the middle (owner, 26 Dec: 1 was a bit too thick).
    public static let usualWidth = 0.8, widths = 0.5...1.1
}
