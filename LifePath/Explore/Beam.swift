import Core
import MapKit
import UIKit

/// The side you never go: a light that shines out from the pin, with the streets there that are new to you in blue.
/// The map's own overlay, so it moves in the same frame.
final class Beam: NSObject, MKOverlay {
    let coordinate: CLLocationCoordinate2D
    let boundingMapRect: MKMapRect
    let dark: Bool
    let light, fade: CGImage?                            // how strong the light and the streets are, white is full
    let small, main: [[(lat: Double, lon: Double)]]
    static let blue = Hex(light: 0x2F5DA8, dark: 0x8FB0F2)

    init(_ a: Around, _ s: Around.Side, dark: Bool) {
        coordinate = CLLocationCoordinate2D(latitude: a.lat, longitude: a.lon)
        boundingMapRect = ExploreMap.around(a.lat, a.lon, a.radius)
        self.dark = dark
        let inset = min(5, s.width / 8)
        light = Self.mask(from: s.from + inset, width: s.width - 2 * inset, soft: 0.01, [(0, 0.78), (0.18, 0.6), (0.42, 0.36), (0.7, 0.14), (1, 0)])
        fade = Self.mask(from: s.from + inset, width: s.width - 2 * inset, soft: 0.044, [(0, 0.5), (0.11, 0.8), (0.28, 1), (0.51, 0.82), (0.74, 0.34), (0.93, 0)])
        let scale = cos(a.lat * .pi / 180)
        // Alleys without a name and the short joints between two lanes only make it messy.
        let new = a.blocks.filter { b in
            guard !b.been, b.counts, b.name != nil, !(b.busy && b.length < 22), let p = b.coords.dropFirst(b.coords.count / 2).first else { return false }
            return Self.turn(atan2((p.lon - a.lon) * scale, p.lat - a.lat) * 180 / .pi - s.from + 9) < s.width + 18
        }
        small = new.filter { !$0.busy }.map(\.coords)
        main = new.filter(\.busy).map(\.coords)
    }

    private static func turn(_ degrees: Double) -> Double { degrees - 360 * (degrees / 360).rounded(.down) }

    /// A wedge in a square twice as wide as the light reaches: `stops` from the pin outwards, sides as soft as `soft` (1 = the reach).
    private static func mask(from: Double, width: Double, soft: Double, _ stops: [(at: Double, strength: Double)]) -> CGImage? {
        let n = 600
        var bytes = [UInt8](repeating: 0, count: n * n)
        for row in 0..<n {
            for column in 0..<n {
                let x = (Double(column) + 0.5) / Double(n) * 2 - 1, north = 1 - (Double(row) + 0.5) / Double(n) * 2, r = hypot(x, north)
                guard let k = stops.indices.dropFirst().first(where: { r < stops[$0].at }) else { continue }
                let p = stops[k - 1], q = stops[k]
                let strength = p.strength + (q.strength - p.strength) * (r - p.at) / (q.at - p.at)
                let angle = (atan2(x, north) * 180 / .pi - from) * .pi / 180
                let one = (1 + erf(r * sin(angle) / (soft * 2.squareRoot()))) / 2
                let other = (1 + erf(r * sin(width * .pi / 180 - angle) / (soft * 2.squareRoot()))) / 2
                let inside = width <= 180 ? one * other : 1 - (1 - one) * (1 - other)
                bytes[row * n + column] = UInt8((255 * strength * inside).rounded())
            }
        }
        guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

final class BeamRenderer: MKOverlayRenderer, @unchecked Sendable {
    private let beam: Beam
    private var streets: [(path: CGPath, width: CGFloat)] = []   // filled once, before the first tile

    init(_ beam: Beam) {
        self.beam = beam
        super.init(overlay: beam)
        for (lines, width) in [(beam.small, 1.5), (beam.main, 2.6)] as [([[(lat: Double, lon: Double)]], CGFloat)] {
            let path = CGMutablePath()
            for l in lines where l.count > 1 {
                path.addLines(between: l.map { point(for: MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon))) })
            }
            streets.append((path, width))
        }
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let whole = beam.boundingMapRect
        if let light = beam.light { paint(whole, through: light, colour: cgColor(Beam.blue, dark: beam.dark, alpha: beam.dark ? 0.85 : 0.8), in: context) }
        guard let fade = beam.fade else { return }
        let r = rect(for: whole), flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 2 * r.midY)
        context.saveGState()
        context.concatenate(flip); context.clip(to: r, mask: fade); context.concatenate(flip)   // images draw upwards, the map runs down
        context.setStrokeColor(cgColor(Beam.blue, dark: beam.dark))
        context.setLineCap(.round); context.setLineJoin(.round)
        for s in streets { context.setLineWidth(s.width / zoomScale); context.addPath(s.path); context.strokePath() }
        context.restoreGState()
    }
}
