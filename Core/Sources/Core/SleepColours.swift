import Foundation

/// The colours of Where you slept: one per place, the owner's choice first (owner, 29 Dec 2026: "too samey").
public enum SleepColours {
    /// Neighbours in this order differ most. Choices are kept as an index into it: only ever add at the end.
    public static let all = [
        Palette.satsuma, Palette.navy, Hex(light: 0xD99A1C, dark: 0xEBC04F), Palette.plum,
        Hex(light: 0x5FA3CC, dark: 0x9CCDEB), Hex(light: 0x6B8F2E, dark: 0xA5C96A), Hex(light: 0xE08A9B, dark: 0xF2A9B8),
        Hex(light: 0x227A72, dark: 0x4FB3A5), Palette.sand, Palette.earth, Palette.cherry,
    ]

    public struct Choice: Codable, Sendable, Equatable {
        public var lat, lon: Double, colour: Int
        public init(lat: Double, lon: Double, colour: Int) { self.lat = lat; self.lon = lon; self.colour = colour }
    }

    /// A choice belongs to where the place is, so it survives a new pin or name: the nearest one within reach.
    static func near(_ lat: Double, _ lon: Double, _ choices: [Choice]) -> Int? {
        choices.indices.map { (i: $0, m: Geo.distance(lat, lon, choices[$0].lat, choices[$0].lon)) }
            .filter { $0.m <= Nights.sameSpot }.min { $0.m < $1.m }?.i
    }

    /// The colour of every spot, as an index. Spots without a choice keep the colour of their rank; only where a choice took that one
    /// they get the first that is free. nil: more places than colours.
    public static func of(_ spots: [SleepSpot], _ choices: [Choice]) -> [Int?] {
        var out: [Int?] = spots.map { s in near(s.lat, s.lon, choices).map { choices[$0].colour }.flatMap { all.indices.contains($0) ? $0 : nil } }
        let chosen = Set(out.compactMap { $0 })
        for i in out.indices where out[i] == nil && i < all.count && !chosen.contains(i) { out[i] = i }
        for i in out.indices where out[i] == nil { out[i] = all.indices.first { !out.contains($0) } }
        return out
    }

    public static func choosing(_ colour: Int, for spot: SleepSpot, in choices: [Choice]) -> [Choice] {
        var out = choices
        if let i = near(spot.lat, spot.lon, out) { out.remove(at: i) }
        return out + [Choice(lat: spot.lat, lon: spot.lon, colour: colour)]
    }
}
