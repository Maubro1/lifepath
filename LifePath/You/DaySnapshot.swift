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
    private static func file(_ key: String, _ lines: [[(lat: Double, lon: Double)]], _ dark: Bool, _ size: CGSize) -> URL {
        let name = "\(key)-\(dark ? "d" : "l2")-\(Int(size.width))x\(Int(size.height))-\(lines.reduce(0) { $0 + $1.count })-3.png"
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("daymaps").appendingPathComponent(name)
    }

    /// The muted map of exactly this piece of the world; nil without one, or when Apple's map doesn't fit it.
    static func map(_ rect: MKMapRect, dark: Bool, size: CGSize) async -> UIImage? {
        guard MKMapRect.world.contains(rect) else { return nil }
        let o = MKMapSnapshotter.Options()
        o.mapRect = rect; o.size = size
        o.traitCollection = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let config = MKStandardMapConfiguration(emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        o.preferredConfiguration = config
        guard let shot = try? await MKMapSnapshotter(options: o).start() else { return nil }
        // Drawn at another scale than asked, everything on it would stand in the wrong place.
        let a = shot.point(for: rect.origin.coordinate), b = shot.point(for: MKMapPoint(x: rect.maxX, y: rect.maxY).coordinate)
        return hypot(a.x, a.y) < 2 && hypot(b.x - size.width, b.y - size.height) < 2 ? shot.image : nil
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
        try? img.pngData()?.write(to: file)
        return img
    }
}
