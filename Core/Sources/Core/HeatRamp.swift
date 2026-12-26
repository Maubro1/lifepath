import Foundation

/// The heat map's colours: transparent where nothing happened, then mustard, satsuma, cherry and a light core on the
/// most-walked routes (stage 7 spec, section 6).
public enum HeatRamp {
    /// Stops of the ramp: (position, colour 0xRRGGBB, alpha).
    static let stops: [(v: Double, rgb: UInt32, a: Double)] = [
        (0, 0xE7B547, 0), (0.15, 0xE7B547, 0.08), (0.4, 0xF08C4E, 0.65), (0.7, 0xE0503F, 0.88), (1, 0xFFE9C8, 1),
    ]

    /// Colour at `v` in 0...1, linear between stops.
    public static func colour(_ v: Double) -> (r: Double, g: Double, b: Double, a: Double) {
        let v = min(1, max(0, v))
        let k = stops.lastIndex { $0.v <= v } ?? 0, a = stops[k], b = stops[min(k + 1, stops.count - 1)]
        let t = b.v > a.v ? (v - a.v) / (b.v - a.v) : 0
        func ch(_ c: UInt32, _ s: UInt32) -> Double { Double((c >> s) & 0xFF) / 255 }
        func mix(_ s: UInt32) -> Double { ch(a.rgb, s) + (ch(b.rgb, s) - ch(a.rgb, s)) * t }
        return (mix(16), mix(8), mix(0), a.a + (b.a - a.a) * t)
    }

    /// How hot `count` passes are, compared with the hottest spot (`max`, at least `full`, so a young diary starts faint). It rises
    /// slowly: only what comes near the hottest spot gets near its colour. One pass always keeps the same faint trace, however hot the top gets.
    public static func level(count: Double, max: Double, full: Double = 40) -> Double {
        guard max > 0, count > 0 else { return 0 }
        guard count > 1 else { return 0.19 * count }
        return min(1, 0.19 + 0.81 * pow(log(count) / log(Swift.max(max, full)), 1.7))
    }

    /// How much each place counts between `from` and `to`, in passes: 1 for every visit and 1 for every hour there, so often
    /// and long both make it hot.
    public static func stays(_ visits: [Visit], from: Date, to: Date) -> [Int64: Double] {
        visits.reduce(into: [:]) { sum, v in
            let time = min(v.end, to).timeIntervalSince(max(v.start, from))
            if let id = v.placeId, time > 0 { sum[id, default: 0] += 1 + time / 3600 }
        }
    }
}
