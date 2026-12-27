import Foundation

/// The official districts of the Netherlands (Statistics Netherlands, CC0), for the many Dutch towns whose districts OpenStreetMap does not
/// have: 138 of 350. Only the Netherlands (owner, 27 Dec 2026).
public enum DutchDistricts {
    /// The question for a city: `wijken`, or `buurten` for a town that is one district as a whole. nil outside the Netherlands. The box is
    /// rounded to a kilometre, so it tells the town and nothing about the trips.
    public static func url(_ city: Area, finer: Bool) -> URL? {
        let b = city.bounds
        guard b.minLat > 50.7, b.maxLat < 53.7, b.minLon > 3.2, b.maxLon < 7.3 else { return nil }
        let box = [(b.minLat * 100).rounded(.down), (b.minLon * 100).rounded(.down), (b.maxLat * 100).rounded(.up), (b.maxLon * 100).rounded(.up)]
            .map { String($0 / 100) }.joined(separator: ",")
        var c = URLComponents(string: "https://service.pdok.nl/cbs/wijkenbuurten/2025/wfs/v1_0")!
        c.queryItems = [("service", "WFS"), ("version", "2.0.0"), ("request", "GetFeature"), ("typeNames", "wijkenbuurten:" + (finer ? "buurten" : "wijken")),
                        ("outputFormat", "application/json"), ("srsName", "EPSG:4326"), ("bbox", box + ",urn:ogc:def:crs:EPSG::4326")]
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        return c.url
    }

    /// The districts in the answer that lie in the city. One without a name of its own ("Wijk 00") is left out.
    public static func parse(_ data: Data, city: Area) throws -> [Area] {
        try JSONDecoder().decode(Doc.self, from: data).features.compactMap { f in
            let p = f.properties
            guard p.water == "NEE", let code = p.wijkcode ?? p.buurtcode, let id = Int64(p.buurtcode ?? code, radix: 36), let full = p.buurtnaam ?? p.wijknaam else { return nil }
            let name = full.replacing(/^Wijk \d+\s*/, with: "")
            guard !name.isEmpty else { return nil }
            let shapes = f.geometry.shapes.map { $0.map { $0.map { (lat: $0[1], lon: $0[0]) } } }
            let a = Area(id: -id, level: 10, name: name, rings: shapes.compactMap(\.first), holes: shapes.flatMap { $0.dropFirst() })
            return city.contains(lat: a.middle.lat, lon: a.middle.lon) ? a : nil
        }
    }

    private struct Doc: Decodable {
        struct Feature: Decodable { var properties: Properties; var geometry: Geometry }
        struct Properties: Decodable { var wijkcode, wijknaam, buurtcode, buurtnaam: String?; var water: String? }
        struct Geometry: Decodable {
            var shapes: [[[[Double]]]]
            enum Key: CodingKey { case type, coordinates }
            init(from d: Decoder) throws {
                let c = try d.container(keyedBy: Key.self)
                shapes = try c.decode(String.self, forKey: .type) == "Polygon" ? [c.decode([[[Double]]].self, forKey: .coordinates)] : c.decode([[[[Double]]]].self, forKey: .coordinates)
            }
        }
        var features: [Feature]
    }
}
