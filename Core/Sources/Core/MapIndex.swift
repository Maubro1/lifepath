import Foundation

/// One downloadable map, as index.json beside the files lists it.
public struct MapRegion: Codable, Sendable, Equatable, Identifiable {
    public var id: String, name: String, date: String   // date: "yyyy-MM-dd"
    public var file: String, bytes: Int64, sha256: String
    public var bounds: [Double]?   // minLat, minLon, maxLat, maxLon

    public init(id: String, name: String, date: String, file: String, bytes: Int64, sha256: String, bounds: [Double]? = nil) {
        self.id = id; self.name = name; self.date = date; self.file = file; self.bytes = bytes; self.sha256 = sha256; self.bounds = bounds
    }
}

public enum MapIndex {
    /// The maps are made for a newer app.
    public struct NeedsUpdate: Error {}
    private struct Head: Decodable { var format: Int }
    private struct Body: Decodable { var regions: [MapRegion] }

    /// The regions on offer. File names become names on the phone, so anything but a plain "<id>-....sqlite" is left out.
    public static func regions(_ data: Data) throws -> [MapRegion] {
        guard try JSONDecoder().decode(Head.self, from: data).format == MapPack.format else { throw NeedsUpdate() }
        return try JSONDecoder().decode(Body.self, from: data).regions.filter { r in
            let plain = (r.id + r.file).unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || "0123456789-_.".unicodeScalars.contains($0)) }
            return plain && !r.id.isEmpty && !r.id.contains("-") && r.file.hasPrefix(r.id + "-") && r.file.hasSuffix(".sqlite") && r.bytes > 0 && (r.bounds?.count ?? 4) == 4
        }
    }

    /// Whether the map on offer is worth its download: there is none yet, or it is two months newer.
    public static func due(installed: String?, offered: String) -> Bool {
        guard let installed else { return true }
        guard let a = day(installed), let b = day(offered) else { return false }
        return b.timeIntervalSince(a) >= 60 * 86_400
    }

    private static func day(_ key: String) -> Date? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
}
