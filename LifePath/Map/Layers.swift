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
        c?.draw(mapRect, scale: zoomScale, in: context, renderer: self)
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

extension MKOverlayRenderer {
    func path(_ coords: [(lat: Double, lon: Double)], closed: Bool = false) -> CGPath {
        let p = CGMutablePath()
        for (i, c) in coords.enumerated() {
            let q = point(for: MKMapPoint(CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon)))
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        if closed { p.closeSubpath() }
        return p
    }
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

    func path(_ pts: [MKMapPoint]) -> CGPath {
        let p = CGMutablePath()
        for (i, m) in pts.enumerated() { if i == 0 { p.move(to: point(for: m)) } else { p.addLine(to: point(for: m)) } }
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

    /// Paints `rect` once through a grey mask (white paints fully), with one colour or an image. Once, because what is painted twice
    /// through a soft edge makes that edge harder: with many trips in one street it turned into steps (owner, 26 Dec).
    func paint(_ rect: MKMapRect, through mask: CGImage, colour: CGColor? = nil, image: CGImage? = nil, in ctx: CGContext) {
        let r = self.rect(for: rect)
        ctx.saveGState()
        ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 2 * r.midY))   // images draw upwards, the map runs down
        ctx.clip(to: r, mask: mask)
        if let colour { ctx.setFillColor(colour); ctx.fill(r) }
        if let image { ctx.draw(image, in: r) }
        ctx.restoreGState()
    }
}

// MARK: - fog

/// The paper over the map, cleared along trips and at places.
struct FogContent: LayerContent {
    var strokes: [(key: String, rect: MKMapRect, stroke: FogStroke)]
    var points: [[MKMapPoint]]
    var grid: GridIndex
    var fills: [(key: String, rect: MKMapRect, rects: [MKMapRect])]
    var dark: Bool
    static let feather = 4.0   // m
    static let opacity = 0.8   // see-through paper; set here, never through the renderer's alpha (stalls tiles on iOS 18)

    var style: String { "fog\(dark)" }
    var items: [String: MKMapRect] { Dictionary(strokes.map { ($0.key, $0.rect) } + fills.map { ($0.key, $0.rect) }, uniquingKeysWith: { a, _ in a }) }

    init(_ strokes: [(key: String, stroke: FogStroke)], fills: [FogFill] = [], dark: Bool) {
        self.dark = dark
        self.fills = fills.map { f in
            let rects = f.rects.map { r in mapRect([(r.minLat, r.minLon), (r.maxLat, r.maxLon)], pad: 0) }
            let all = rects.reduce(MKMapRect.null) { $0.union($1) }
            var h = Hasher()   // a pocket is redrawn only when its shape changes
            for r in rects { h.combine(Int(r.minX)); h.combine(Int(r.minY)); h.combine(Int(r.maxX)); h.combine(Int(r.maxY)) }
            return ("f\(h.finalize())", all.insetBy(dx: -400, dy: -400), rects)
        }
        self.strokes = strokes.map { s in
            let lat = s.stroke.coords.first?.lat ?? 0
            return (s.key, mapRect(s.stroke.coords, pad: (s.stroke.halfWidth + Self.feather) * pointsPerMetre(lat) + 400), s.stroke)
        }
        points = self.strokes.map { mapPoints($0.stroke.coords) }
        grid = GridIndex(self.strokes.map(\.rect))
    }

    func draw(_ rect: MKMapRect, scale: MKZoomScale, in ctx: CGContext, renderer: MKOverlayRenderer) {
        let near = rect.insetBy(dx: -8 / scale, dy: -8 / scale)   // strokes wider than an item's padding when zoomed out
        let minimum = 2 / scale   // a cleared band never drawn under 2 pt on screen
        let paper = cgColor(Palette.fog, dark: dark, alpha: Self.opacity), all = renderer.rect(for: near), pixels = abs(ctx.ctm.a)
        // How much fog is left, white to black, worked out first and painted in one go.
        guard let left = renderer.canvas(near, width: Int((all.width * pixels).rounded(.up)), height: Int((all.height * pixels).rounded(.up))),
              let data = left.data else { ctx.setFillColor(paper); ctx.fill(renderer.rect(for: rect)); return }
        left.setFillColor(gray: 1, alpha: 1); left.fill(all)
        // Soft edge first (half cleared, wider), then the band itself fully cleared.
        for (extra, grey) in [(Self.feather, 0.5), (0, 0)] as [(Double, CGFloat)] {
            left.setStrokeColor(gray: grey, alpha: 1); left.setFillColor(gray: grey, alpha: 1)
            for i in grid.items(in: near) where strokes[i].rect.intersects(near) {
                let s = strokes[i]
                let w = max(2 * (s.stroke.halfWidth + extra) * pointsPerMetre(s.stroke.coords[0].lat), minimum)
                if points[i].count == 1 {
                    let c = renderer.point(for: points[i][0])
                    left.fillEllipse(in: CGRect(x: c.x - w / 2, y: c.y - w / 2, width: w, height: w))
                } else {
                    left.setLineWidth(w); left.addPath(renderer.path(points[i])); left.strokePath()
                }
            }
        }
        for f in fills where f.rect.intersects(near) {   // closed pockets between nearby trips, cleared whole
            for r in f.rects where r.intersects(near) { left.fill(renderer.rect(for: r)) }
        }
        // Many trips over each other leave stepped edges: softened by one pixel.
        var src = vImage_Buffer(data: data, height: vImagePixelCount(left.height), width: vImagePixelCount(left.width), rowBytes: left.bytesPerRow)
        var soft = [UInt8](repeating: 0, count: left.width * left.height)
        soft.withUnsafeMutableBytes { t in
            var dst = vImage_Buffer(data: t.baseAddress, height: src.height, width: src.width, rowBytes: left.width)
            _ = vImageTentConvolve_Planar8(&src, &dst, nil, 0, 0, 3, 3, 0, vImage_Flags(kvImageEdgeExtend))
            _ = vImageCopyBuffer(&dst, &src, 1, vImage_Flags(kvImageNoFlags))
        }
        if let mask = left.makeImage() { renderer.paint(near, through: mask, colour: paper, in: ctx) }
    }
}

// MARK: - lines

/// Your own lines for the chosen period: one colour, or by travel mode, date or speed; never faded with age.
struct LinesContent: LayerContent {
    var lines: [(rect: MKMapRect, line: MapLine)]
    var colour: LineColour
    var width: Double   // thickness, from Settings (`Bundles.widths`)
    var shadowed: Bool   // a soft drop shadow lifts the lines off the map (owner, 30 Nov: no hard outline)
    var dark: Bool

    var style: String { "lines\(colour)\(width)\(shadowed)\(dark)" }
    var items: [String: MKMapRect] { Dictionary(lines.map { ($0.line.key, $0.rect) }, uniquingKeysWith: { a, _ in a }) }

    init(_ lines: [MapLine], colour: LineColour, width: Double, shadowed: Bool, dark: Bool) {
        self.colour = colour; self.width = width; self.shadowed = shadowed; self.dark = dark
        self.lines = lines.map { ($0.rect, $0) }
        zooms = Set(lines.compactMap(\.zoom)).sorted()
    }

    /// The scale whose detail and width a tile shows: its own, up close that of `Bundles.closest`, so the lines grow along with the map.
    private func shape(_ scale: MKZoomScale) -> MKZoomScale { Swift.min(scale, 1 / CGFloat(1 << Bundles.closest)) }

    private let zooms: [Int]   // the zooms the thicker stretches were worked out for
    /// Tile scales go in powers of two: the zoom is how often a screen point doubles from one map point, held to the zooms at hand.
    private func zoom(_ scale: MKZoomScale) -> Int? {
        guard let first = zooms.first, let last = zooms.last else { return nil }
        return Swift.min(last, Swift.max(first, Int((-log2(Double(scale))).rounded())))
    }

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
        let near = rect.insetBy(dx: -10 / shape(scale), dy: -10 / shape(scale))   // also covers the shadow's reach across tile seams
        let z = zoom(shape(scale)), lines = self.lines.filter { ($0.line.zoom == nil || $0.line.zoom == z) && $0.rect.intersects(near) }
        if shadowed {
            // Shadows are set in device pixels: convert 1.5 pt down and 2 pt of blur through the tile's transform (flip included).
            // 1 pt / 2.5 pt / 35% was invisible on the dark map in the v0.9.24 screenshots; a dark map needs a stronger shadow.
            let t = ctx.ctm, a = abs(t.a) / scale, down = 1.5 * t.d / scale
            ctx.setShadow(offset: CGSize(width: 0, height: down), blur: 2 * a, color: UIColor(white: 0, alpha: dark ? 0.85 : 0.5).cgColor)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)   // one shadow under all lines: crossings and colour runs don't shadow each other
        }
        for (r, l) in lines where l.rough && r.intersects(near) && l.coords.count > 1 { stroke(l, by: width, scale: scale, in: ctx, renderer: renderer) }
        if lines.contains(where: { !$0.line.rough && $0.rect.intersects(near) && $0.line.coords.count > 1 }) {
            let smooth = lines.filter { !$0.line.rough && $0.line.coords.count > 1 }
            if let shape = outline(lines, near, scale: scale, pixels: abs(ctx.ctm.a), renderer: renderer) {
                if colour == .plain {
                    renderer.paint(near, through: shape, colour: cgColor(Palette.line, dark: dark), in: ctx)
                } else if let paint = renderer.canvas(near, width: shape.width, height: shape.height, colour: true) {
                    // The colours a little wider than the outline so they reach all of it: 7 reaches the middle of a filled hole;
                    // then drawn again just over their own line, so none covers its neighbour.
                    for extra in [7.0, 3.0] { for (_, l) in smooth { stroke(l, by: Swift.max(1, width), scale: scale, extra: extra, in: paint, renderer: renderer) } }
                    renderer.paint(near, through: shape, image: paint.makeImage(), in: ctx)
                }
            } else {
                for (_, l) in smooth { stroke(l, by: width, scale: scale, in: ctx, renderer: renderer) }
            }
        }
        if shadowed { ctx.endTransparencyLayer() }
        ctx.setLineDash(phase: 0, lengths: [])
    }

    /// Thinner zoomed out (3 pt in the street, ~1.5 pt over a city, 1 pt over a region), so trips side by side stay lines.
    private func thin(_ metresPerPoint: Double) -> Double { Swift.max(1 / 3, Swift.min(1, 1 - 0.47 * log10(Swift.max(metresPerPoint, 2) / 2))) }

    /// Never under 1 pt.
    private static func held(_ k: Double) -> Double { Swift.max(1 / 3, k) }

    /// All solid lines as one shape with its edge smoothed: bumps and slits between passes of one street go, nothing drawn disappears
    /// (owner, 25 Dec: a visual filter at the end, when the lines are already together). Blurred by half a line's width and cut
    /// where a single line keeps its own width.
    private func outline(_ lines: [(rect: MKMapRect, line: MapLine)], _ rect: MKMapRect, scale: MKZoomScale, pixels device: CGFloat, renderer: MKOverlayRenderer) -> CGImage? {
        let middle = MKMapPoint(x: rect.midX, y: rect.midY).coordinate.latitude
        let like = Double(shape(scale)), metres: Double = 1 / (like * pointsPerMetre(middle))
        // Zoomed out the blur is only a pixel or two, which left slits between lines half see-through: drawn up to three times finer there.
        let blur: Double = 1.5 * thin(metres) * Double(device) / like
        let fine: Double = Swift.max(1, Swift.min(3, (4 / blur).rounded(.up))), times = Int(fine)
        let r = renderer.rect(for: rect), across = Int((r.width * device).rounded(.up)), down = Int((r.height * device).rounded(.up))
        let w = across * times, h = down * times
        let sigma: Double = blur * fine   // pixels
        let half: Double = 0.5 * erf(2.0.squareRoot()), slope: Double = 3.75 * Double(device) / like   // half of 3 pt over 1.5 pt of blur
        // The edge of a full line is one pixel soft, of thinner ones less. The map draws at 1 pixel per point and enlarges it up to three times
        // (measured, 26 Dec: a mask any finer than its pixels is only sampled), so a harder edge shows as steps and a softer one makes thin lines pale.
        func drawn(by share: Double, cut: Double) -> (owner: CGContext, data: UnsafeMutablePointer<UInt8>)? {
            guard let mask = renderer.canvas(rect, width: w, height: h), let data = mask.data else { return nil }
            for (box, l) in lines where !l.rough && box.intersects(rect) && l.coords.count > 1 { stroke(l, by: share, scale: scale, white: true, in: mask, renderer: renderer) }
            let spread: Double = sigma * share, reach = Int((sqrt(6 * spread * spread + 1) - 1).rounded()), size = UInt32(2 * reach + 1)   // a tent of this size spreads as much
            let bytes = data.assumingMemoryBound(to: UInt8.self)
            guard reach > 0 else { return (mask, bytes) }
            var src = vImage_Buffer(data: data, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
            var soft = [UInt8](repeating: 0, count: w * h)
            let table = (0..<256).map { (i: Int) -> UInt8 in
                let v: Double = (Double(i) / 255 - cut) * slope + 0.5
                return UInt8(255 * Swift.max(0, Swift.min(1, v)))
            }
            soft.withUnsafeMutableBytes { t in
                var dst = vImage_Buffer(data: t.baseAddress, height: src.height, width: src.width, rowBytes: w)
                _ = vImageTentConvolve_Planar8(&src, &dst, nil, 0, 0, size, size, 0, vImage_Flags(kvImageEdgeExtend))
                _ = vImageTableLookUp_Planar8(&dst, &src, table, vImage_Flags(kvImageNoFlags))
            }
            return (mask, bytes)
        }
        let k = thin(metres), share: Double = Self.held(k * width) / k
        guard let own = drawn(by: share, cut: half) else { return nil }
        let data = own.data
        // Slimmer lines alone would come apart where they lie together. So the full-width shape is added, cut higher so its edge moves in
        // by as much as a line loses: what is merged stays merged and slims along (single lines are thinner in it than their own).
        if share < 0.999 {
            guard let full = drawn(by: 1, cut: half + 0.5 * erf((1 - share) / 2.0.squareRoot())) else { return nil }
            withExtendedLifetime(full.owner) { for i in 0..<(w * h) { data[i] = Swift.max(data[i], full.data[i]) } }
        }
        // Zoomed out, gaps narrower than a line and tiny holes fill up; the colour strokes above reach their middle. From 2 m per point they are
        // real: the two sides of a street, or walks up and down it.
        let out: Double = Swift.max(0, Swift.min(1, (metres - 2) / 3))
        SmallGaps.fill(data, width: w, height: h, radius: sigma * out)
        // Back to the screen's pixels as averages: Core Graphics would pick one of the finer pixels and leave steps (owner, 26 Dec).
        SmallGaps.shrink(data, width: w, height: h, by: times)
        return withExtendedLifetime(own.owner) {   // it owns the memory of `data`
            CGContext(data: data, width: across, height: down, bitsPerComponent: 8, bytesPerRow: across, space: CGColorSpaceCreateDeviceGray(),
                      bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()
        }
    }

    private func stroke(_ l: MapLine, by share: Double, scale: MKZoomScale, extra: Double = 0, white: Bool = false, in ctx: CGContext, renderer: MKOverlayRenderer) {
        // Only vertices whose Visvalingam area beats this zoom's pixel² (nested sets: zooming never reshapes a line).
        let like = Double(l.rough ? scale : shape(scale)), px = 1 / (like * pointsPerMetre(l.coords[0].lat)), cut = px * px
        let k = Self.held(thin(px) * share)
        let width: Double = (l.rough ? 2.0 : 3.0) * k / like, more: Double = extra * k / like
        ctx.setLineDash(phase: 0, lengths: l.rough ? [4 / scale, 4 / scale] : [])
        let shown = l.importance.count == l.coords.count ? l.coords.indices.filter { l.importance[$0] >= cut } : Array(l.coords.indices)
        func level(_ i: Int) -> Int { l.levels.isEmpty ? 0 : l.levels[i] }
        // Runs of one colour and thickness as one line, corners rounded by at most 12 pt: the spline used before bulged off the road
        // (over 10 m in 38 of 99 trips in a real backup) and plain straight lines looked jagged (owner, 30 Nov). At this zoom's own scale,
        // so up close a wide corner stays on its street.
        var a = 0
        guard shown.count > 1 else { return }
        for b in 1..<shown.count where b == shown.count - 1 || (!white && hex(l, shown[b]) != hex(l, shown[a])) || level(shown[b]) != level(shown[a]) {
            defer { a = b }
            if !l.levels.isEmpty, level(shown[a]) == 0 { continue }   // passed once: the trip itself is there already
            ctx.setLineWidth(CGFloat(width * Bundles.width(level: level(shown[a])) + more))
            if white { ctx.setStrokeColor(gray: 1, alpha: 1) } else { ctx.setStrokeColor(cgColor(hex(l, shown[a]), dark: dark)) }
            ctx.addPath(renderer.rounded(shown[a...b].map { l.coords[$0] }, radius: 12 / scale)); ctx.strokePath()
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
    /// Passes for full heat; variant 2 (screenshots only) heats up sooner, for comparison.
    static let full: Double = DemoData.variant == 2 ? 15 : 40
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
        // A place is a soft round glow of the same size whatever it counts, flowing into the lines (a smooth maximum of the two).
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
                    let own: Double = top * exp(-far / spread), was: Double = level[j * ow + i]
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
