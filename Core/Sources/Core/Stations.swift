import Foundation

/// Train station positions (OpenStreetMap, Europe, Dec 2026), so the recorder knows a station on the first visit, without a download.
/// Little-endian Int32 pairs of latitude and longitude in 1e-5 degrees, sorted by latitude.
public struct Stations: Sendable {
    private let data: Data
    public init(_ data: Data) { self.data = data }
    public var count: Int { data.count / 8 }

    private func value(_ i: Int) -> Double {
        Double(Int32(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i * 4, as: Int32.self) })) / 1e5
    }

    /// Metres to the nearest station within `radius`; nil when there is none.
    public func distance(lat: Double, lon: Double, within radius: Double) -> Double? {
        let reach = radius / 111_000
        var lo = 0, hi = count
        while lo < hi { let mid = (lo + hi) / 2; if value(mid * 2) < lat - reach { lo = mid + 1 } else { hi = mid } }
        var best: Double?
        while lo < count, value(lo * 2) <= lat + reach {
            let d = Geo.distance(lat, lon, value(lo * 2), value(lo * 2 + 1))
            if d <= radius, d < best ?? .infinity { best = d }
            lo += 1
        }
        return best
    }
}
