import Core
import MapKit
import UIKit
import Accelerate

/// One overlay covering the world for the whole life of the map; its renderer draws whatever content it currently holds.
/// Content is swapped, never the overlay, and only the rects that changed are redrawn: MapKit keeps the old tiles meanwhile, so nothing blinks.
final class LayerOverlay: NSObject, MKOverlay {
    let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    let boundingMapRect = MKMapRect.world
}

/// What a layer draws: immutable, so a tile drawn on a background thread never sees half an update.
protocol LayerContent: Sendable {
    var style: String { get }                 // a change here redraws everything
    var items: [String: MKMapRect] { get }    // key → area it covers; only changed keys redraw
    func draw(_ rect: MKMapRect, scale: MKZoomScale, in ctx: CGContext, renderer: MKOverlayRenderer)
}

final class LayerRenderer: MKOverlayRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var content: LayerContent?

    /// `area`: what was loaded. Outside it a square already drawn is still right after a pan and stays; with new data (`changed`) it may not be.
    func set(_ new: LayerContent?, area: MKMapRect, changed: Bool) {
        lock.lock(); let old = content; content = new; lock.unlock()
        guard let new, let old, new.style == old.style else { setNeedsDisplay(); return }
        let was = old.items, now = new.items   // computed: read once, not once per key
        let items = now.filter { was[$0.key] == nil }.map(\.value) + was.filter { now[$0.key] == nil }.map(\.value)
        let dirty = items.map { $0.intersection(area) }.filter { !$0.isNull }
            .map { MapArea.Box(minX: $0.minX, minY: $0.minY, maxX: $0.maxX, maxY: $0.maxY) }
        for b in MapArea.joined(dirty) {   // far-apart changes apart: what lies between them on screen is not redrawn
            let r = MKMapRect(x: b.minX, y: b.minY, width: b.maxX - b.minX, height: b.maxY - b.minY)
            setNeedsDisplay(r.insetBy(dx: -r.width * 0.02 - 2000, dy: -r.height * 0.02 - 2000))
        }
        guard changed else { return }
        let w = MKMapRect.world
        for r in [MKMapRect(x: 0, y: 0, width: w.width, height: area.minY), MKMapRect(x: 0, y: area.maxY, width: w.width, height: w.maxY - area.maxY),
                  MKMapRect(x: 0, y: area.minY, width: area.minX, height: area.height), MKMapRect(x: area.maxX, y: area.minY, width: w.maxX - area.maxX, height: area.height)]
        where r.width > 0 && r.height > 0 { setNeedsDisplay(r) }
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        lock.lock(); let c = content; lock.unlock()
        guard DemoData.argument("-log") != nil, let c else { c?.draw(mapRect, scale: zoomScale, in: context, renderer: self); return }
        let t = CACurrentMediaTime()
        c.draw(mapRect, scale: zoomScale, in: context, renderer: self)
        print("DRAW \(c.style) items \(c.items.count) here \(c.items.values.filter { $0.intersects(mapRect) }.count) scale \(zoomScale) device \(context.ctm.a) \(Int((CACurrentMediaTime() - t) * 1000)) ms"); fflush(stdout)
    }
}

// MARK: - helpers

func cgColor(_ h: Hex, dark: Bool, alpha: CGFloat = 1) -> CGColor {
    UIColor(rgb: dark ? h.dark : h.light).withAlphaComponent(alpha).cgColor
}

/// The map rect around coordinates, grown by `pad` map points.
func mapRect(_ coords: [(lat: Double, lon: Double)], pad: Double) -> MKMapRect {
    var r = MKMapRect.null
    for c in coords { let p = MKMapPoint(CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon)); r = r.union(MKMapRect(x: p.x, y: p.y, width: 0, height: 0)) }
    return r.insetBy(dx: -pad, dy: -pad)
}

/// Items by grid cell (1/4096 of the world's width, about 10 km at 52°), so a tile visits only the items near it.
struct GridIndex: Sendable {
    static let cell = MKMapRect.world.width / 4096
    private var cells: [Int: [Int]] = [:], big: [Int] = []

    init(_ rects: [MKMapRect]) {
        for (i, r) in rects.enumerated() {
            let x0 = Int(r.minX / Self.cell), x1 = Int(r.maxX / Self.cell), y0 = Int(r.minY / Self.cell), y1 = Int(r.maxY / Self.cell)
            if (x1 - x0 + 1) * (y1 - y0 + 1) > 64 { big.append(i); continue }   // a huge item is checked by every tile
            for x in x0...x1 { for y in y0...y1 { cells[x * 8192 + y, default: []].append(i) } }
        }
    }

    func items(in r: MKMapRect) -> [Int] {
        var out = Set(big)
        for x in Int(r.minX / Self.cell)...Int(r.maxX / Self.cell) {
            for y in Int(r.minY / Self.cell)...Int(r.maxY / Self.cell) { out.formUnion(cells[x * 8192 + y] ?? []) }
        }
        return out.sorted()   // stable drawing order
    }
}

/// Map points of coordinates, converted once when content is built rather than on every tile draw.
func mapPoints(_ coords: [(lat: Double, lon: Double)]) -> [MKMapPoint] {
    coords.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
}

extension MKOverlayRenderer {
    /// Straight between points with every corner rounded by an arc of at most `radius` (never past half a neighbouring
    /// segment), so the line stays within 0.41 × radius of its points: smooth, yet never swinging off the road like a spline.
    func rounded(_ coords: [(lat: Double, lon: Double)], radius: CGFloat) -> CGPath {
        let q = coords.map { point(for: MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon))) }
        let p = CGMutablePath()
        guard let first = q.first else { return p }
        p.move(to: first)
        var a = first   // the last corner kept
        for i in 1..<q.count {
            let b = q[i]
            guard i < q.count - 1 else { p.addLine(to: b); break }
            let c = q[i + 1], l1 = hypot(a.x - b.x, a.y - b.y), l2 = hypot(c.x - b.x, c.y - b.y)
            guard l1 > 0, l2 > 0 else { continue }   // a repeated point
            let cos = ((a.x - b.x) * (c.x - b.x) + (a.y - b.y) * (c.y - b.y)) / (l1 * l2)
            let half = acos(Swift.max(-1, Swift.min(1, cos))) / 2   // half the angle at the corner
            // The last term keeps the 0.41 at sharp turns too: without it the tip of a street walked up and down was cut by up to 51 m.
            let r = Swift.min(radius, 0.5 * Swift.min(l1, l2) * tan(half), 0.41 * radius / (1 / sin(half) - 1))
            if half < 1e-3 || half > .pi / 2 - 1e-3 || r < 1e-6 { p.addLine(to: b) } else { p.addArc(tangent1End: b, tangent2End: c, radius: r) }
            a = b
        }
        return p
    }
}

/// Map points per metre at a latitude (Web Mercator).
func pointsPerMetre(_ lat: Double) -> Double { MKMapPointsPerMeterAtLatitude(lat) }

extension MKOverlayRenderer {
    /// An empty bitmap of `rect`, `width` x `height` pixels, drawn on in the renderer's own coordinates.
    func canvas(_ rect: MKMapRect, width w: Int, height h: Int, colour: Bool = false) -> CGContext? {
        guard w > 0, h > 0, w * h < 16_000_000,
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: colour ? w * 4 : w,
                                space: colour ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: colour ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.none.rawValue) else { return nil }
        let r = self.rect(for: rect)
        c.clear(CGRect(x: 0, y: 0, width: w, height: h))   // a new bitmap's memory is not guaranteed empty
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: CGFloat(w) / r.width, y: -CGFloat(h) / r.height); c.translateBy(x: -r.minX, y: -r.minY)
        c.setLineCap(.round); c.setLineJoin(.round)
        return c
    }

    /// Paints `rect` once through a grey mask (white paints fully), with one colour or an image of a wider area. Once, because what is painted twice
    /// through a soft edge makes that edge harder: with many trips in one street it turned into steps (owner, 26 Dec).
    func paint(_ rect: MKMapRect, through mask: CGImage, colour: CGColor? = nil, image: (CGImage, MKMapRect)? = nil, in ctx: CGContext) {
        let r = self.rect(for: rect)
        ctx.saveGState()
        ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 2 * r.midY))   // images draw upwards, the map runs down
        ctx.clip(to: r, mask: mask)
        if let colour { ctx.setFillColor(colour); ctx.fill(r) }
        if let (image, whole) = image {
            let q = self.rect(for: whole)
            ctx.draw(image, in: CGRect(x: q.minX, y: 2 * r.midY - q.maxY, width: q.width, height: q.height))
        }
        ctx.restoreGState()
    }
}

// MARK: - fog

/// The paper over the map, cleared along trips and at places.
struct FogContent: Sendable {
    private var strokes: [(rect: MKMapRect, points: [MKMapPoint], half: Double, soft: Double)]   // widths in map points
    private var fills: [MKMapRect]
    let dark: Bool
    static let closest = 3     // zoom step: closer in, the same trips will do
    static let finest = 4.0    // map points per pixel, about 0.4 m: closer in, the picture is enlarged
    static let feather = 4.0   // m
    static let opacity = 0.8   // see-through paper

    init(_ strokes: [FogStroke], fills: [FogFill] = [], dark: Bool) {
        self.dark = dark
        self.fills = fills.flatMap { f in f.rects.map { r in mapRect([(r.minLat, r.minLon), (r.maxLat, r.maxLon)], pad: 0) } }
        self.strokes = strokes.map { s in
            let metre = pointsPerMetre(s.coords.first?.lat ?? 0), half = s.halfWidth * metre, soft = Self.feather * metre
            return (mapRect(s.coords, pad: half + soft), mapPoints(s.coords), half, soft)
        }
    }

    /// A picture as plain numbers, so it may cross from the thread that made it.
    struct Pixels: Sendable {
        let data: Data, width: Int, height: Int, hex: Hex, dark: Bool
        var colour: CGColor { cgColor(hex, dark: dark) }
        var image: CGImage? {
            guard let p = CGDataProvider(data: data as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                           provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }

    /// The fog over `box`, solid with soft openings. nil: stopped, or no room for it.
    static func picture(_ contents: [FogContent], _ box: MKMapRect, pixel: Double) -> Pixels? {
        let w = Int((box.width / pixel).rounded()), h = Int((box.height / pixel).rounded())
        guard let dark = contents.first?.dark, w > 8, h > 8, w * h < 16_000_000,
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue), let data = c.data else { return nil }
        c.clear(CGRect(x: 0, y: 0, width: w, height: h))
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1 / pixel, y: -1 / pixel); c.translateBy(x: -box.minX, y: -box.minY)
        c.setLineCap(.round); c.setLineJoin(.round); c.setStrokeColor(gray: 1, alpha: 1); c.setFillColor(gray: 1, alpha: 1)
        let near = box.insetBy(dx: -3 * pixel, dy: -3 * pixel)   // a cleared band is never under 2 screen points, 3 pixels, wide
        var sigma = 0.8   // pixels; many trips over each other leave stepped edges otherwise
        for content in contents {
            for s in content.strokes where s.rect.intersects(near) {
                if Task.isCancelled { return nil }
                sigma = Swift.max(sigma, 0.35 * s.soft / pixel)
                let width = Swift.max(2 * s.half + s.soft, 3 * pixel)
                var kept: [CGPoint] = []   // no two within a pixel: nobody sees the difference
                for (i, p) in s.points.enumerated() {
                    if let l = kept.last, i < s.points.count - 1, abs(l.x - p.x) < pixel, abs(l.y - p.y) < pixel { continue }
                    kept.append(CGPoint(x: p.x, y: p.y))
                }
                if kept.count == 1 {
                    c.fillEllipse(in: CGRect(x: kept[0].x - width / 2, y: kept[0].y - width / 2, width: width, height: width))
                } else {
                    c.setLineWidth(width); c.addLines(between: kept); c.strokePath()
                }
            }
            for r in content.fills where r.intersects(near) { c.fill(CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height)) }   // closed pockets between trips, cleared whole
        }
        let clear = withExtendedLifetime(c) { LinesContent.softened(data.assumingMemoryBound(to: UInt8.self), w, h, by: sigma) }
        let fog = dark ? Palette.fog.dark : Palette.fog.light
        let shades = (0..<256).map { v -> UInt32 in   // by how clear a spot is
            let a = UInt32(255 - v)
            func part(_ shift: Int) -> UInt32 { (UInt32(fog >> shift & 0xFF) * a + 127) / 255 }
            return a << 24 | part(16) << 16 | part(8) << 8 | part(0)
        }
        var out = Data(count: 4 * w * h)
        out.withUnsafeMutableBytes { raw in
            let to = raw.bindMemory(to: UInt32.self)
            clear.withUnsafeBufferPointer { from in
                shades.withUnsafeBufferPointer { shades in
                    // Solid at the very edge, where the plain fog around the picture begins.
                    for y in 0..<h { for x in 0..<w { to[y * w + x] = shades[x < 2 || y < 2 || x > w - 3 || y > h - 3 ? 0 : Int(from[y * w + x])] } }
                }
            }
        }
        return Pixels(data: out, width: w, height: h, hex: Palette.fog, dark: dark)
    }
}

// MARK: - lines

/// Your own lines for the chosen period: one colour, or by travel mode, date or speed; never faded with age.
struct LinesContent: LayerContent, ShapeContent {
    var lines: [(rect: MKMapRect, line: MapLine)]
    var colour: LineColour
    var width: Double, often: Double   // thickness of streets taken once and taken often, from Settings
    var shadow: Double   // opacity of the soft drop shadow that lifts the lines off the map (owner, 30 Nov: no hard outline)
    var dark: Bool

    var style: String { "lines\(colour)\(width)\(often)\(shadow)\(dark)" }
    var items: [String: MKMapRect] { Dictionary(lines.map { ($0.line.key, $0.rect) }, uniquingKeysWith: { a, _ in a }) }

    init(_ lines: [MapLine], colour: LineColour, width: Double, often: Double, shadow: Double, dark: Bool) {
        self.colour = colour; self.width = width; self.often = often; self.shadow = shadow; self.dark = dark
        self.lines = lines.map { ($0.rect, $0) }
    }

    /// The scale whose detail and width a tile shows: its own, up close that of `LineLook.closest`, so the lines grow along with the map.
    private func shape(_ scale: MKZoomScale) -> MKZoomScale { Swift.min(scale, 1 / CGFloat(1 << LineLook.closest)) }

    private func hex(_ l: MapLine, _ i: Int) -> Hex {
        switch colour {
        case .plain: return Palette.line
        case .date: let r = Palette.dateRamp(1 - l.dateFraction); return Hex(light: r.light, dark: r.dark)
        case .speed:   // in eighth steps of the log scale: runs of one colour stay long, so a line is a few strokes, not hundreds
            let kmh = Swift.max(1, l.speeds[i] * 3.6), r = Palette.speedRamp(exp((log(kmh) * 8).rounded() / 8))
            return Hex(light: r.light, dark: r.dark)
        }
    }

    func draw(_ rect: MKMapRect, scale: MKZoomScale, in ctx: CGContext, renderer: MKOverlayRenderer) {
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        // Up close everything is worked out on the pixels of `LineLook.closest` and only then enlarged, so each zoom shows the very same shape.
        let device = abs(ctx.ctm.a), grid = device * shape(scale) / scale, g = Double(grid)
        let reach = 12 / Double(shape(scale))   // covers the blur, the small gaps and the shadow across tile seams
        let near = Self.snapped(rect.insetBy(dx: -reach, dy: -reach), to: g)
        let lines = self.lines.filter { $0.rect.intersects(near) }
        let rough = lines.filter { $0.line.rough && $0.line.coords.count > 1 }, smooth = lines.filter { !$0.line.rough && $0.line.coords.count > 1 }
        let lift = Self.lift(MKMetersPerMapPointAtLatitude(MKMapPoint(x: near.midX, y: near.midY).coordinate.latitude) / Double(shape(scale)))
        let shade = UIColor(white: 0, alpha: shadow * lift.strength).cgColor
        if !rough.isEmpty {
            ctx.setShadow(offset: CGSize(width: 0, height: 1.2 * lift.size * ctx.ctm.d / shape(scale)), blur: 2.6 * lift.size * device / shape(scale), color: shade)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)   // one shadow under all: crossings don't shadow each other
            for (_, l) in rough { stroke(l, by: width, scale: scale, in: ctx, renderer: renderer) }
            ctx.endTransparencyLayer()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setLineDash(phase: 0, lengths: [])
        }
        guard !smooth.isEmpty else { return }
        guard let look = outline(smooth, near, inside: rect, scale: scale, grid: grid, device: device, renderer: renderer) else {
            for (_, l) in smooth { stroke(l, by: width, scale: scale, in: ctx, renderer: renderer) }
            return
        }
        // The shadow is painted from the lines' own shape: Core Graphics' shadow never showed under what is painted through a mask (0.9.42 to 0.9.44).
        renderer.paint(look.rect, through: look.shadow, colour: shade, in: ctx)
        if colour == .plain {
            renderer.paint(look.rect, through: look.lines, colour: cgColor(Palette.line, dark: dark), in: ctx)
        } else {
            let r = renderer.rect(for: near), fine: CGFloat = device > grid * 1.5 ? 2 : 1
            guard let paint = renderer.canvas(near, width: Int((r.width * grid * fine).rounded()), height: Int((r.height * grid * fine).rounded()), colour: true) else { return }
            // The colours a little wider than the outline so they reach all of it: 7 reaches the middle of a filled hole;
            // then drawn again just over their own line, so none covers its neighbour.
            for extra in [7.0, 3.0] { for (_, l) in smooth { stroke(l, by: Swift.max(1, width), scale: scale, extra: extra, in: paint, renderer: renderer) } }
            renderer.paint(look.rect, through: look.lines, image: paint.makeImage().map { ($0, near) }, in: ctx)
        }
    }

    /// Grown to whole pixels of a grid of `g` per map point, so tiles of every zoom share the same pixels.
    private static func snapped(_ r: MKMapRect, to g: Double) -> MKMapRect {
        let x = (r.minX * g).rounded(.down) / g, y = (r.minY * g).rounded(.down) / g
        return MKMapRect(x: x, y: y, width: (r.maxX * g).rounded(.up) / g - x, height: (r.maxY * g).rounded(.up) / g - y)
    }

    /// Thinner zoomed out (3 pt in the street, ~1.5 pt over a city, 1 pt over a region), so trips side by side stay lines.
    private static func thin(_ metresPerPoint: Double) -> Double { Swift.max(1 / 3, Swift.min(1, 1 - 0.47 * log10(Swift.max(metresPerPoint, 2) / 2))) }

    /// The shadow under the lines, as shares of the one in the street: smaller and lighter as the lines get thinner
    /// (owner, 27 Dec: "too much when zoomed out").
    static func lift(_ metresPerPoint: Double) -> (size: Double, strength: Double) {
        let k = thin(metresPerPoint)
        return (Swift.max(0.4, k), k)
    }

    /// Never under 1 pt.
    private static func held(_ k: Double) -> Double { Swift.max(1 / 3, k) }

    /// All solid lines as one shape with its edge smoothed: bumps and slits between passes of one street go, nothing drawn disappears
    /// (owner, 25 Dec: a visual filter at the end, when the lines are already together). Blurred by half a line's width and cut
    /// where a single line keeps its own width. `grid`: pixels per map point it is worked out at; `device`: those of the tile, more up close.
    private func outline(_ lines: [(rect: MKMapRect, line: MapLine)], _ near: MKMapRect, inside rect: MKMapRect, scale: MKZoomScale, grid: CGFloat,
                         device: CGFloat, renderer: MKOverlayRenderer) -> (lines: CGImage, shadow: CGImage, rect: MKMapRect)? {
        guard let f = field(lines, near, latitude: MKMapPoint(x: rect.midX, y: rect.midY).coordinate.latitude, scale: scale, grid: grid, renderer: renderer) else { return nil }
        var field = f.data
        let point = f.point, fine = f.fine, times = Int(fine), w = f.width, h = f.height, across = w / times, down = h / times
        // The edge of a full line is one pixel soft, of thinner ones less. The map draws at 1 pixel per point and enlarges it up to three times
        // (measured, 26 Dec: a mask any finer than its pixels is only sampled), so a harder edge shows as steps and a softer one makes thin lines pale.
        func edge(_ slope: Double) -> [UInt8] {
            (0..<256).map { (i: Int) -> UInt8 in UInt8(255 * Swift.max(0, Swift.min(1, (Double(i) / 255 - Self.cut) * slope + 0.5))) }
        }
        var solid = filled(f)
        // The shadow: 1.2 pt down, 1.3 pt soft, less under the thin lines of a zoomed out map.
        let small: Double = Swift.max(0.4, f.thin) * point * fine, drop = Int((1.2 * small).rounded()) * w
        let spread = Self.softened(&solid, w, h, by: 1.3 * small)
        var shade = [UInt8](repeating: 0, count: w * h)
        for i in drop..<(w * h) { shade[i] = spread[i - drop] }
        let larger = Double(device / grid)
        guard larger > 1.5 else {
            // Back to the screen's pixels as averages: Core Graphics would pick one of the finer pixels and leave steps (owner, 26 Dec).
            SmallGaps.shrink(&solid, width: w, height: h, by: times)
            SmallGaps.shrink(&shade, width: w, height: h, by: times)
            guard let a = Self.image(solid, across, down), let b = Self.image(shade, across, down) else { return nil }
            return (a, b, near)
        }
        // Up close the still soft shape is enlarged and gets its edge only then: the same outline at every zoom, always sharp. Filled gaps join softly.
        Self.join(&solid, into: &field, w, h)
        let g = Double(grid), pixel: Double = 1 / g, part = Self.snapped(rect.insetBy(dx: -pixel, dy: -pixel), to: g)
        let x = Int(((part.minX - near.minX) * g).rounded()) * times, y = Int(((part.minY - near.minY) * g).rounded()) * times
        let from = (w: Int((part.width * g).rounded()) * times, h: Int((part.height * g).rounded()) * times)
        let to = (w: Int((part.width * Double(device)).rounded()), h: Int((part.height * Double(device)).rounded()))
        guard x >= 0, y >= 0, x + from.w <= w, y + from.h <= h, to.w > 0, to.h > 0, to.w * to.h < 16_000_000 else { return nil }
        func enlarged(_ a: inout [UInt8]) -> [UInt8]? {
            var out = [UInt8](repeating: 0, count: to.w * to.h)
            let done = a.withUnsafeMutableBytes { s -> Bool in
                out.withUnsafeMutableBytes { t -> Bool in
                    var src = vImage_Buffer(data: s.baseAddress! + y * w + x, height: vImagePixelCount(from.h), width: vImagePixelCount(from.w), rowBytes: w)
                    var dst = vImage_Buffer(data: t.baseAddress!, height: vImagePixelCount(to.h), width: vImagePixelCount(to.w), rowBytes: to.w)
                    return vImageScale_Planar8(&src, &dst, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError
                }
            }
            return done ? out : nil
        }
        guard let shape = enlarged(&field), let dim = enlarged(&shade) else { return nil }
        let last = edge(3.75 * point * larger)
        guard let a = Self.image(shape.map { last[Int($0)] }, to.w, to.h), let b = Self.image(dim, to.w, to.h) else { return nil }
        return (a, b, part)
    }

    private static let cut: Double = 0.5 * erf(2.0.squareRoot())   // half of 3 pt over 1.5 pt of blur

    /// The lines as one soft shape: `cut` (of 255) is where their edge comes.
    private struct Field { var data: [UInt8]; var width, height: Int; var fine, point, thin, sigma, metres: Double }

    /// `latitude`: for the thickness. `grid`: pixels per map point, `fine` times as many on each side in the field.
    private func field(_ lines: [(rect: MKMapRect, line: MapLine)], _ near: MKMapRect, latitude: Double, scale: MKZoomScale, grid: CGFloat,
                       renderer: MKOverlayRenderer) -> Field? {
        let like = Double(shape(scale)), metres: Double = 1 / (like * pointsPerMetre(latitude)), point: Double = Double(grid) / like   // pixels in a screen point
        // The blur is only a pixel or two, which left slits between lines half see-through: drawn up to three times finer.
        let k = Self.thin(metres), blur: Double = 1.5 * k * point
        let fine: Double = Swift.max(1, Swift.min(3, (4 / blur).rounded(.up))), times = Int(fine)
        let r = renderer.rect(for: near), w = Int((r.width * grid).rounded()) * times, h = Int((r.height * grid).rounded()) * times, sigma: Double = blur * fine
        func soft(by share: Double) -> [UInt8]? {
            guard let mask = renderer.canvas(near, width: w, height: h), let data = mask.data else { return nil }
            for (_, l) in lines { stroke(l, by: share, scale: scale, white: true, in: mask, renderer: renderer) }
            return withExtendedLifetime(mask) { Self.softened(data.assumingMemoryBound(to: UInt8.self), w, h, by: sigma * share) }
        }
        let share: Double = Self.held(k * width) / k
        guard var field = soft(by: share) else { return nil }
        // Slimmer lines alone would come apart where they lie together. So the full-width shape is added, cut higher so its edge moves in
        // by as much as a line loses: what is merged stays merged and slims along (single lines are thinner in it than their own).
        if share < 0.999 {
            guard let full = soft(by: 1) else { return nil }
            let less = UInt8(255 * 0.5 * erf((1 - share) / 2.0.squareRoot()))
            for i in field.indices { field[i] = Swift.max(field[i], full[i] > less ? full[i] - less : 0) }
        }
        return Field(data: field, width: w, height: h, fine: fine, point: point, thin: k, sigma: sigma, metres: metres)
    }

    /// The field with its edge (one pixel soft). Zoomed out, gaps narrower than a line and tiny holes fill up; the colour strokes reach their
    /// middle. From 2 m per point they are real: the two sides of a street, or walks up and down it.
    private func filled(_ f: Field) -> [UInt8] {
        let slope = 3.75 * f.point, table = (0..<256).map { (i: Int) -> UInt8 in UInt8(255 * Swift.max(0, Swift.min(1, (Double(i) / 255 - Self.cut) * slope + 0.5))) }
        var solid = f.data.map { table[Int($0)] }
        SmallGaps.fill(&solid, width: f.width, height: f.height, radius: f.sigma * Swift.max(0, Swift.min(1, (f.metres - 2) / 3)))
        return solid
    }

    /// Adds the filled gaps to the field, softly.
    private static func join(_ solid: inout [UInt8], into field: inout [UInt8], _ w: Int, _ h: Int) {
        let soft = softened(&solid, w, h, by: 1.5)
        for i in field.indices { field[i] = Swift.max(field[i], UInt8(Swift.min(255, 2 * cut * Double(soft[i])))) }
    }

    /// The lines as outlines the map itself draws, for one zoom step: pictures come at a third of the screen's sharpness, however fine they
    /// are made (owner, 27 Dec). Your own trips, as thick as the street was taken often. nil: too much to trace, or stopped.
    func traced(_ box: MKMapRect, step: Int) async -> [[Contours.Shape]]? {
        let map = pow(2, Double(step)), pixel = map / 2   // map points in a screen point, and in a pixel
        let w = Int((box.width / pixel).rounded()), h = Int((box.height / pixel).rounded())
        guard w > 8, h > 8, w * h < 64_000_000 else { return nil }
        let metres = map / pointsPerMetre(MKMapPoint(x: box.midX, y: box.midY).coordinate.latitude), cut = metres * metres
        var trips: [[CentreLines.Point]] = []
        for (rect, l) in lines where !l.rough && l.coords.count > 1 && rect.intersects(box) {
            trips.append(l.coords.indices.filter { l.importance.count != l.coords.count || l.importance[$0] >= cut }.map { i in
                let p = MKMapPoint(CLLocationCoordinate2D(latitude: l.coords[i].lat, longitude: l.coords[i].lon))
                return ((p.x - box.minX) / pixel, (p.y - box.minY) / pixel)
            })
        }
        guard !trips.isEmpty else { return [] }
        // Smoothed by 3 m or a point: more cuts the corners.
        let streets = CentreLines.of(trips, width: w, height: h, soft: Swift.max(2, 6 / metres), beside: 2)
        guard !Task.isCancelled, let shapes = Self.shapes(streets, width: w, height: h, metres: metres, once: width, often: often) else { return nil }
        func place(_ r: [Contours.Point]) -> [Contours.Point] { r.map { (box.minX + $0.x * pixel, box.minY + $0.y * pixel) } }
        return [shapes.map { (place($0.outer), $0.holes.map(place)) }]
    }

    /// The shadow, then the lines.
    func painted(_ shapes: [[Contours.Shape]], box: MKMapRect, step: Int) -> [MKMultiPolygonRenderer] {
        guard let shapes = shapes.first, !shapes.isEmpty else { return [] }
        let map = pow(2, Double(step)), lift = Self.lift(MKMetersPerMapPointAtLatitude(MKMapPoint(x: box.midX, y: box.midY).coordinate.latitude) * map)
        let under = MKMultiPolygonRenderer(multiPolygon: MapShapes.polygons(shapes, down: 1.2 * lift.size * map))
        under.fillColor = UIColor(white: 0, alpha: shadow * 0.6 * lift.strength)
        under.strokeColor = UIColor(white: 0, alpha: shadow * 0.35 * lift.strength); under.lineWidth = 2 * lift.size; under.lineJoin = .round
        let line = MKMultiPolygonRenderer(multiPolygon: MapShapes.polygons(shapes))
        line.fillColor = UIColor(cgColor: cgColor(Palette.line, dark: dark))
        return [under, line]
    }

    /// Streets as the outlines of their lines, in the pixels of a picture `w` x `h` at two pixels per point. Also draws the preview in Settings.
    static func shapes(_ streets: [CentreLines.Line], width w: Int, height h: Int, metres: Double, once: Double, often: Double) -> [Contours.Shape]? {
        let k = thin(metres), least = 6 * held(k * Swift.min(once, often))   // in pixels: 3 points are 6
        // Slits under 8 m and holes under 18 m between lines fill up; zoomed out, any narrower than a standard line. The same at every
        // thickness, or gaps would come and go with the slider.
        let gap = Swift.max(8 / metres, 3 * held(k * LineLook.once) * Swift.max(0, Swift.min(1, (metres - 2) / 3)))
        func drawn(_ once: Double, _ often: Double) -> CGContext? {
            guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue), let data = c.data else { return nil }
            c.clear(CGRect(x: 0, y: 0, width: w, height: h))
            c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
            c.setLineCap(.round); c.setLineJoin(.round); c.setStrokeColor(gray: 1, alpha: 1)
            for s in streets {   // stretches of about one thickness as one stroke
                let wide = s.passes.map { (6 * held(k * LineLook.width($0, once: once, often: often)) * 8).rounded() / 8 }
                var a = 0
                for b in 1..<s.points.count where b == s.points.count - 1 || wide[b] != wide[a] {
                    c.setLineWidth(wide[a])
                    c.addLines(between: s.points[a...b].map { CGPoint(x: $0.x, y: $0.y) }); c.strokePath()
                    a = b
                }
            }
            SmallGaps.fill(data.assumingMemoryBound(to: UInt8.self), width: w, height: h, radius: gap)
            return c
        }
        guard let c = drawn(once, often), let data = c.data else { return nil }
        // Thinner lines would come apart where they lie together. There the standard shape, cut back from its edges, holds them together:
        // the slider changes how thick the map is, never which gaps it has (owner, 27 Dec: "the map changes a lot when you move those sliders").
        let less = 3 * Swift.max(held(k * LineLook.once) - held(k * once), held(k * LineLook.often) - held(k * often))
        if less > 0.5 {
            guard let full = drawn(LineLook.once, LineLook.often), let whole = full.data else { return nil }
            withExtendedLifetime((c, full)) {
                let a = data.assumingMemoryBound(to: UInt8.self), b = whole.assumingMemoryBound(to: UInt8.self)
                SmallGaps.inset(b, width: w, height: h, by: less)
                for i in 0..<(w * h) { a[i] = Swift.max(a[i], b[i]) }
            }
        }
        // Softened a little and cut halfway: corners where streets meet get round, a line keeps its thickness.
        let soft = withExtendedLifetime(c) { softened(data.assumingMemoryBound(to: UInt8.self), w, h, by: 0.35 * least) }
        // Finer than a tenth of a pixel only gave the phone up to twice the corners to draw.
        func centred(_ r: [Contours.Point]) -> [Contours.Point] { r.map { ($0.x + 0.5, $0.y + 0.5) } }
        return soft.withUnsafeBufferPointer { Contours.shapes($0, width: w, height: h, cut: 127.5, within: 0.1, least: 2) }
            .map { (centred($0.outer), $0.holes.map(centred)) }
    }

    /// Blurred by a tent that spreads as much as a Gaussian of `sigma` pixels.
    static func softened(_ data: UnsafeMutablePointer<UInt8>, _ w: Int, _ h: Int, by sigma: Double) -> [UInt8] {
        let reach = Int((sqrt(6 * sigma * sigma + 1) - 1).rounded()), size = UInt32(2 * reach + 1)
        guard reach > 0 else { return Array(UnsafeBufferPointer(start: data, count: w * h)) }
        var out = [UInt8](repeating: 0, count: w * h)
        out.withUnsafeMutableBytes { t in
            var src = vImage_Buffer(data: data, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
            var dst = vImage_Buffer(data: t.baseAddress, height: src.height, width: src.width, rowBytes: w)
            _ = vImageTentConvolve_Planar8(&src, &dst, nil, 0, 0, size, size, 0, vImage_Flags(kvImageEdgeExtend))
        }
        return out
    }

    /// The first `w` x `h` bytes as a grey picture.
    private static func image(_ bytes: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let data = CGDataProvider(data: Data(bytes.prefix(w * h)) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private func stroke(_ l: MapLine, by share: Double, scale: MKZoomScale, extra: Double = 0, white: Bool = false, in ctx: CGContext, renderer: MKOverlayRenderer) {
        // Only vertices whose Visvalingam area beats this zoom's pixel² (nested sets: zooming never reshapes a line).
        let like = Double(shape(scale)), px = 1 / (like * pointsPerMetre(l.coords[0].lat)), cut = px * px
        let k = Self.held(Self.thin(px) * share)
        let width: Double = (l.rough ? 2.0 : 3.0) * k / like, more: Double = extra * k / like
        ctx.setLineDash(phase: 0, lengths: l.rough ? [4 / shape(scale), 4 / shape(scale)] : [])
        let shown = l.importance.count == l.coords.count ? l.coords.indices.filter { l.importance[$0] >= cut } : Array(l.coords.indices)
        // Runs of one colour as one line, corners rounded by at most 12 pt: the spline used before bulged off the road
        // (over 10 m in 38 of 99 trips in a real backup) and plain straight lines looked jagged (owner, 30 Nov). By 6 pt in the shape that
        // closer zooms enlarge, so there a wide corner stays on its street.
        let corner: CGFloat = (scale > 0.99 / CGFloat(1 << LineLook.closest) ? 6 : 12) / shape(scale)
        var a = 0
        guard shown.count > 1 else { return }
        ctx.setLineWidth(CGFloat(width + more))
        for b in 1..<shown.count where b == shown.count - 1 || (!white && hex(l, shown[b]) != hex(l, shown[a])) {
            defer { a = b }
            if white { ctx.setStrokeColor(gray: 1, alpha: 1) } else { ctx.setStrokeColor(cgColor(hex(l, shown[a]), dark: dark)) }
            ctx.addPath(renderer.rounded(shown[a...b].map { l.coords[$0] }, radius: corner)); ctx.strokePath()
        }
    }
}

// MARK: - heat

/// Where you go most: every trip line added into a soft density image per tile (a quarter of its pixels, blurred once),
/// coloured through the warm ramp. Places glow by visits and hours together. Scaled by the hottest spot.
struct HeatContent: LayerContent {
    var lines: [(key: String, rect: MKMapRect, points: [MKMapPoint])]
    var places: [(point: MKMapPoint, count: Double)]
    var grid: GridIndex
    var max: Double   // what the hottest spot counts
    var dark: Bool
    /// A Gaussian blur row with standard deviation `sigma` buffer px, normalised: one pass whose width follows the zoom smoothly.
    static func row(sigma: Double) -> [Float] {
        let r = Int((3 * sigma).rounded(.up)), w = (-r...r).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }, s = w.reduce(0, +)
        return w.map { Float($0 / s) }
    }
    /// Passes for full heat.
    static let full: Double = 40
    /// Restores one trip to a count of 1 on its centre line after the blur spreads it out, so counts stay true passes.
    static func gain(width: CGFloat, row: [Float]) -> Double {
        let n = 81, r = row.count / 2, k = row.map(Double.init)
        let p = (0..<n).map { abs(Double($0 - n / 2)) <= Double(width) / 2 ? 1.0 : 0 }
        let q = (0..<n).map { i in (0..<k.count).reduce(0.0) { a, j in let x = i + j - r; return x >= 0 && x < n ? a + p[x] * k[j] : a } }
        return 1 / q[n / 2]
    }
    static let pass: Float = 1 / 4096   // grey added per trip (plusLighter clamps at 1): up to 4096 passes; count = value × 4096

    var style: String { "heat\(dark)\(Int(max))" }
    var items: [String: MKMapRect] {
        var out = Dictionary(lines.map { ($0.key, $0.rect) }, uniquingKeysWith: { a, _ in a })
        for p in places { out["p\(p.point.x),\(p.point.y),\(Int(p.count * 4))"] = MKMapRect(x: p.point.x - 800, y: p.point.y - 800, width: 1600, height: 1600) }
        return out
    }

    init(_ lines: [(key: String, coords: [(lat: Double, lon: Double)])], places: [(lat: Double, lon: Double, count: Double)], max: Double, dark: Bool) {
        self.lines = lines.map { ($0.key, mapRect($0.coords, pad: 800), mapPoints($0.coords)) }
        self.places = places.map { (MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)), $0.count) }
        grid = GridIndex(self.lines.map(\.rect))
        self.max = max; self.dark = dark
    }

    func draw(_ rect: MKMapRect, scale: MKZoomScale, in ctx: CGContext, renderer: MKOverlayRenderer) {
        // Density at half the tile's points, a margin so strokes and blur cross tile seams, then smoothly scaled up to full points.
        let px = Double(scale) / 2, m = 16   // margin covers the blur reach (3 sigma, at most 8 px) plus half the line
        // Narrower and less blurred zoomed out (like the lines), so trips side by side stay apart instead of melting into blobs.
        // Width and blur follow the zoom continuously (one Gaussian pass whose sigma scales), never in steps: 4 px wide with
        // sigma 2.45 px (exactly the old three binomial passes: variance 3 x 2) in the street, down to 2 px and 0.8 px over a region.
        let mid = MKMapPoint(x: rect.midX, y: rect.midY).coordinate.latitude
        let mpp = 1 / (Double(scale) * pointsPerMetre(mid))
        let thin = Swift.max(1 / 3, Swift.min(1, 1 - 0.47 * log10(Swift.max(mpp, 2) / 2)))
        // Past region zoom (150 m per point) it grows again, gradually, so a whole country's heat stays visible (owner, 25 Nov),
        // up to country zoom (~860 m per point) and no further: over all of Europe 1.2 was too big (owner, 30 Nov).
        let k = Swift.max(thin, Swift.min(0.8, sqrt(Swift.max(mpp, 150) / 150) / 3))
        let width = CGFloat(Swift.max(2, 4 * k)), row = Self.row(sigma: 2.45 * k), gain = Self.gain(width: width, row: row)
        let w = Int((rect.width * px).rounded(.up)) + 2 * m, h = Int((rect.height * px).rounded(.up)) + 2 * m
        let ow = Swift.max(1, Int((rect.width * Double(scale)).rounded())), oh = Swift.max(1, Int((rect.height * Double(scale)).rounded()))
        guard w > 2 * m, h > 2 * m, max > 0,
              let density = CGContext(data: nil, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      // little-endian floats, as vImage reads them (the default byte order is big-endian)
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        density.clear(CGRect(x: 0, y: 0, width: w, height: h))   // a new bitmap's memory is not guaranteed empty
        // Buffer coordinates: y grows downwards like map points.
        density.translateBy(x: 0, y: CGFloat(h)); density.scaleBy(x: 1, y: -1)
        func b(_ p: MKMapPoint) -> CGPoint { CGPoint(x: (p.x - rect.minX) * px + Double(m), y: (p.y - rect.minY) * px + Double(m)) }
        density.setBlendMode(.plusLighter); density.setLineCap(.round); density.setLineJoin(.round)
        let near = rect.insetBy(dx: -Double(m) / px, dy: -Double(m) / px)
        for i in grid.items(in: near) where lines[i].rect.intersects(near) && lines[i].points.count > 1 {
            let path = CGMutablePath()
            path.addLines(between: lines[i].points.map(b))
            density.setStrokeColor(gray: 1, alpha: CGFloat(Self.pass)); density.setLineWidth(width)
            density.addPath(path); density.strokePath()   // one stroke per trip: a trip counts once where it overlaps itself
        }
        guard let data = density.data else { return }
        // One Gaussian blur pass: the lines soften into gradients as wide as this zoom calls for.
        var src = vImage_Buffer(data: data, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
        let n = UInt32(row.count)
        let kernel = row.flatMap { a in row.map { a * $0 } }
        var blurred = [Float](repeating: 0, count: w * h)
        var big = [Float](repeating: 0, count: ow * oh)
        blurred.withUnsafeMutableBytes { t in
            var dst = vImage_Buffer(data: t.baseAddress, height: src.height, width: src.width, rowBytes: w * 4)
            _ = vImageConvolve_PlanarF(&src, &dst, nil, 0, 0, kernel, n, n, 0, vImage_Flags(kvImageEdgeExtend))
            // Crop the margins and scale up to the tile's points with high-quality resampling: no visible pixels.
            var crop = vImage_Buffer(data: t.baseAddress! + (m * w + m) * 4, height: vImagePixelCount(h - 2 * m),
                                     width: vImagePixelCount(w - 2 * m), rowBytes: w * 4)
            big.withUnsafeMutableBytes { o in
                var out = vImage_Buffer(data: o.baseAddress, height: vImagePixelCount(oh), width: vImagePixelCount(ow), rowBytes: ow * 4)
                _ = vImageScale_PlanarF(&crop, &out, nil, vImage_Flags(kvImageHighQualityResampling))
            }
        }
        // Colour through the ramp, the count restored from the blur's spread.
        var level = [Double](repeating: 0, count: ow * oh)
        for i in 0..<(ow * oh) {
            let count = Double(big[i] / Self.pass) * gain
            if count > 0.05 { level[i] = HeatRamp.level(count: count, max: max, full: Self.full) }
        }
        // A place is a soft round glow of the same size whatever it counts, flowing into the lines (a smooth maximum of the two). A flatter top than
        // a plain Gaussian: the hottest one's white core is wide enough to see (owner, 26 Dec).
        let glow: Double = 9 * k, reach: Double = 3 * glow, spread: Double = 2 * glow * glow   // screen points; they shrink with the lines
        for p in places {
            let x = (p.point.x - rect.minX) * Double(scale), y = (p.point.y - rect.minY) * Double(scale)
            let x0 = Swift.max(0, Int(x - reach)), x1 = Swift.min(ow - 1, Int(x + reach)), y0 = Swift.max(0, Int(y - reach)), y1 = Swift.min(oh - 1, Int(y + reach))
            guard x0 <= x1, y0 <= y1 else { continue }
            let top = HeatRamp.level(count: p.count, max: max, full: Self.full)
            for j in y0...y1 {
                for i in x0...x1 {
                    let dx: Double = Double(i) + 0.5 - x, dy: Double = Double(j) + 0.5 - y
                    let far: Double = dx * dx + dy * dy
                    let own: Double = top * exp(-pow(far / spread, 1.5)), was: Double = level[j * ow + i]
                    let sum: Double = pow(was, 4) + pow(own, 4)
                    level[j * ow + i] = Swift.min(1, pow(sum, 0.25))
                }
            }
        }
        var rgba = [UInt8](repeating: 0, count: ow * oh * 4)
        for i in 0..<(ow * oh) where level[i] > 0.01 {
            let c = HeatRamp.colour(level[i]), k = i * 4
            rgba[k] = UInt8(c.r * c.a * 255); rgba[k + 1] = UInt8(c.g * c.a * 255); rgba[k + 2] = UInt8(c.b * c.a * 255); rgba[k + 3] = UInt8(c.a * 255)
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: ow, height: oh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: ow * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return }
        // The map's context runs y downwards; an image draws y upwards, so flip around the tile.
        let r = renderer.rect(for: rect)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: r.minY + r.maxY); ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: r)
        ctx.restoreGState()
    }
}
