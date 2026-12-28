import Core
import MapKit
import UIKit

/// Which tab is showing, and a day the Map tab should show on its own.
@MainActor @Observable final class AppNav {
    static let shared = AppNav()
    var tab = 0          // 0 Map, 1 You, 2 Explore
    var showDay: Date?   // set by a day page; the map takes it and clears it
    var showArea: Int64? // a city or district tapped in the You tab, the same way
}

/// A small picture of a day: the muted map with that day's lines in orange. Made once, kept in Caches.
@MainActor enum DaySnapshot {
    /// Where the picture's map lies: the height and width of a place in it, from two corners (the map is even in longitude and in Mercator latitude).
    struct Frame: Codable {
        var west: Double, east: Double, top: Double, bottom: Double   // degrees, Mercator
        static func height(_ lat: Double) -> Double { log(tan(.pi / 4 + lat * .pi / 360)) }
        func point(_ lat: Double, _ lon: Double, in size: CGSize) -> CGPoint {
            CGPoint(x: (lon - west) / (east - west) * size.width, y: (top - Self.height(lat)) / (top - bottom) * size.height)
        }
    }

    /// The frame of a picture made by `image`, saved beside it.
    static func frame(key: String, lines: [[(lat: Double, lon: Double)]], dark: Bool, size: CGSize) -> Frame? {
        (try? Data(contentsOf: file(key, lines, dark, size).appendingPathExtension("json"))).flatMap { try? JSONDecoder().decode(Frame.self, from: $0) }
    }

    private static func file(_ key: String, _ lines: [[(lat: Double, lon: Double)]], _ dark: Bool, _ size: CGSize) -> URL {
        let name = "\(key)-\(dark ? "d" : "l2")-\(Int(size.width))x\(Int(size.height))-\(lines.reduce(0) { $0 + $1.count })-3.png"
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("daymaps").appendingPathComponent(name)
    }

    static func image(key: String, lines: [[(lat: Double, lon: Double)]], dark: Bool, size: CGSize) async -> UIImage? {
        let all = lines.joined()
        guard let first = all.first else { return nil }
        let file = file(key, lines, dark, size), dir = file.deletingLastPathComponent()
        if let data = try? Data(contentsOf: file), let img = UIImage(data: data, scale: UIScreen.main.scale) { return img }

        var minLat = first.lat, maxLat = first.lat, minLon = first.lon, maxLon = first.lon
        for c in all { minLat = min(minLat, c.lat); maxLat = max(maxLat, c.lat); minLon = min(minLon, c.lon); maxLon = max(maxLon, c.lon) }
        let o = MKMapSnapshotter.Options()
        let span = MKCoordinateSpan(latitudeDelta: max(0.004, (maxLat - minLat) * 1.3), longitudeDelta: max(0.006, (maxLon - minLon) * 1.3))
        o.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2), span: span)
        o.size = size
        o.traitCollection = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let config = MKStandardMapConfiguration(emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        o.preferredConfiguration = config
        guard let shot = try? await MKMapSnapshotter(options: o).start() else { return nil }
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            shot.image.draw(at: .zero)
            let c = ctx.cgContext
            c.setStrokeColor(UIColor(rgb: dark ? Palette.line.dark : Palette.line.light).cgColor)
            c.setLineWidth(2); c.setLineCap(.round); c.setLineJoin(.round)
            for line in lines where line.count > 1 {
                for (i, p) in line.enumerated() {
                    let q = shot.point(for: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon))
                    if i == 0 { c.move(to: q) } else { c.addLine(to: q) }
                }
                c.strokePath()
            }
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sw = CLLocationCoordinate2D(latitude: minLat - 0.01, longitude: minLon - 0.01), ne = CLLocationCoordinate2D(latitude: maxLat + 0.01, longitude: maxLon + 0.01)
        let a = shot.point(for: sw), b = shot.point(for: ne)
        let perX = (ne.longitude - sw.longitude) / (b.x - a.x), perY = (Frame.height(ne.latitude) - Frame.height(sw.latitude)) / (b.y - a.y)
        let west = sw.longitude - a.x * perX, top = Frame.height(sw.latitude) - a.y * perY
        try? JSONEncoder().encode(Frame(west: west, east: west + size.width * perX, top: top, bottom: top + size.height * perY)).write(to: file.appendingPathExtension("json"))
        try? img.pngData()?.write(to: file)
        return img
    }
}
