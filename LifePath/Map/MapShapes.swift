import Core
import MapKit

/// What the map can draw itself: the outlines for one zoom step, made off the main thread, and how they are painted, lowest first.
protocol ShapeContent: Sendable {
    func traced(_ box: MKMapRect, step: Int) async -> [[Contours.Shape]]?   // nil: too much to trace, or stopped
    @MainActor func painted(_ shapes: [[Contours.Shape]], box: MKMapRect, step: Int) -> [MKMultiPolygonRenderer]
}

/// The one-colour lines or the fog as shapes the map draws itself: sharp at every size, with nothing to redraw while it moves. Each zoom step
/// has its own shape, made ahead for the steps around the screen's. Only one step shows: blended by zoom (0.9.47 to 0.9.49), the next
/// step stayed half see-through wherever the zoom stopped (owner, 27 Dec: "make it normal steps again").
@MainActor final class MapShapes {
    private final class Level {
        let step: Int, box: MKMapRect, coarse: Bool   // coarse: made from thinned lines
        let renderers: [MKMultiPolygonRenderer]
        var stale = false
        var overlays: [MKOverlay] { renderers.map(\.overlay) }
        init(step: Int, box: MKMapRect, coarse: Bool, renderers: [MKMultiPolygonRenderer]) {
            self.step = step; self.box = box; self.coarse = coarse; self.renderers = renderers
            for r in renderers { r.alpha = 0 }
        }
        var shows: Bool { renderers.contains { $0.alpha != 0 } }
        func show(_ part: CGFloat) { for r in renderers where r.alpha != part { r.alpha = part } }
        /// Fades out while its successor is at `part`, so that the two together stay exactly as see-through as one.
        func makeWay(_ part: CGFloat) {
            for r in renderers {
                let o = r.fillColor?.cgColor.alpha ?? 1
                r.alpha = part >= 1 ? 0 : (1 - (1 - o) / (1 - o * part)) / o
            }
        }
    }

    static func polygons(_ shapes: [Contours.Shape], down d: Double = 0) -> MKMultiPolygon {
        MKMultiPolygon(shapes.map { s in ring(s.outer, s.holes.map { ring($0, down: d) }, down: d) })
    }

    static func ring(_ r: [Contours.Point], _ holes: [MKPolygon]? = nil, down d: Double = 0) -> MKPolygon {
        let p = r.map { MKMapPoint(x: $0.x, y: $0.y + d) }
        return MKPolygon(points: p, count: p.count, interiorPolygons: holes)
    }

    /// Everything around `box` with these openings, so far out that no zoom reaches its edge before the next shape is there. Not the whole
    /// world: from there the map's own numbers are too coarse for a street.
    static func ground(around box: MKMapRect, holes: [MKPolygon]) -> MKPolygon {
        let r = box.insetBy(dx: -256 * box.width, dy: -256 * box.height).intersection(.world)
        return ring([(r.minX, r.minY), (r.maxX, r.minY), (r.maxX, r.maxY), (r.minX, r.maxY)], holes)
    }

    private weak var map: MKMapView?
    private let below: MKOverlay   // the picture layer: shapes lie right above it
    private let closest: Int, fades: Bool   // the finest step; whether a new shape fades in over the old one, for see-through ones
    private var near: (content: any ShapeContent, box: MKMapRect)?, far: (content: any ShapeContent, whole: Bool)?
    private var levels: [Level] = [], making: Task<Void, Never>?, link: CADisplayLink?, round = 0
    private weak var shown: Level?   // the one step on the map, since `since`
    private var since: CFTimeInterval = 0, frames = 0, fadeFrom: CFTimeInterval?, settled = true
    var onFailed: @MainActor () -> Void = {}   // too much to trace: the picture has to do it

    init(below: MKOverlay, closest: Int = LineLook.closest, fades: Bool = false) { self.below = below; self.closest = closest; self.fades = fades }

    func renderer(for overlay: MKOverlay) -> MKOverlayRenderer? {
        for l in levels { if let r = l.renderers.first(where: { $0.overlay === overlay }) { return r } }
        return nil
    }

    /// `changed`: other lines or another look; the old shapes stay until the new ones are there.
    func set(near: any ShapeContent, box: MKMapRect, far: (content: any ShapeContent, whole: Bool)?, changed: Bool, on map: MKMapView) {
        self.map = map; self.near = (near, box); self.far = far
        if changed { for l in levels { l.stale = true }; round += 1; making?.cancel(); making = nil }
        moved()
    }

    func clear() {
        making?.cancel(); making = nil; near = nil; far = nil; round += 1
        link?.invalidate(); link = nil
        map?.removeOverlays(levels.flatMap(\.overlays)); levels = []; shown = nil; settled = true
    }

    /// The zoom in steps; the whole part is the step that shows.
    /// Up close it stays at `closest`; for lines from there half a step on, so they keep the thickness they had.
    private func depth(_ map: MKMapView) -> Double {
        let t = log2(map.visibleMapRect.width / Swift.max(1, Double(map.bounds.width))), c = Double(closest)
        if fades { return Swift.min(20, Swift.max(c, t)) }
        return Swift.min(20, Swift.max(c, t + 0.5 * Swift.max(0, Swift.min(1, (t - c) / 2))))
    }

    /// For every step of a moving map: shows the right step and makes the ones that will be needed next.
    func moved() {
        guard let map, near != nil, map.bounds.width > 0 else { return }
        make()
        if link == nil {
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    private func wanted(_ step: Int, _ view: MKMapRect) -> (content: any ShapeContent, box: MKMapRect, coarse: Bool)? {
        guard let near else { return nil }
        let point = pow(2, Double(step)), g = 64 * point, grow = 800 * point
        func out(_ r: MKMapRect) -> MKMapRect {
            let x = (r.minX / g).rounded(.down) * g, y = (r.minY / g).rounded(.down) * g
            return MKMapRect(x: x, y: y, width: (r.maxX / g).rounded(.up) * g - x, height: (r.maxY / g).rounded(.up) * g - y).intersection(.world)
        }
        let box = out(view.insetBy(dx: -grow, dy: -grow))
        if near.box.contains(box) { return (near.content, box, false) }
        if let far, far.whole || !near.box.contains(view) { return (far.content, box, !far.whole) }
        let part = box.intersection(near.box)
        return part.isNull || part.width < g || part.height < g ? nil : (near.content, part, false)
    }

    private func make() {
        guard making == nil, let map else { return }
        let view = map.visibleMapRect, d = depth(map), low = Int(d)
        for step in [low, low + 1, low - 1, low + 2] where step >= closest && step <= 21 {
            guard let w = wanted(step, view) else { continue }
            let edge = -200 * pow(2, Double(step)), room = view.insetBy(dx: edge, dy: edge).intersection(.world)
            if levels.contains(where: { l in
                l.step == step && !l.stale && (!l.coarse || w.coarse) && (l.box.contains(room) || MKMapRectEqualToRect(l.box, w.box))
            }) { continue }
            let mine = round
            making = Task {
                let found = await w.content.traced(w.box, step: step)
                guard !Task.isCancelled, mine == round, let map = self.map else { return }
                making = nil
                guard let found else { clear(); onFailed(); return }
                let new = Level(step: step, box: w.box, coarse: w.coarse, renderers: w.content.painted(found, box: w.box, step: step))
                levels.append(new)
                if let first = new.overlays.first { map.insertOverlay(first, above: below) }
                map.addOverlays(Array(new.overlays.dropFirst()), level: .aboveLabels)
                moved()
            }
            return
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let map else { return }
        let now = CACurrentMediaTime(), view = map.visibleMapRect, low = Int(depth(map))
        let first = levels.enumerated().max { a, b in   // covering the screen first, then fresh, then the nearest step, then detailed, then the newest
            func rank(_ l: (offset: Int, element: Level)) -> [Int] {
                [l.element.box.contains(view) ? 1 : 0, l.element.stale ? 0 : 1, -abs(l.element.step - low), l.element.coarse ? 0 : 1, l.offset]
            }
            return rank(a).lexicographicallyPrecedes(rank(b))
        }?.element
        guard var best = first else { return }
        if fades, !settled, let shown { best = shown }   // a fade always ends first
        if best !== shown { shown = best; since = now; frames = 0; fadeFrom = nil; settled = false; best.show(fades ? 0.01 : 1) }
        frames += 1
        // The step before stays, solid, until the map has drawn this one. In frames too: a busy device shows few in that time (filmed, 27 Dec: no lines for a moment).
        guard now - since > 0.2, frames > 12 else { return }
        if fades, !settled {
            if fadeFrom == nil { fadeFrom = now }
            let part = Swift.min(1, (now - fadeFrom!) / 0.3)
            best.show(part)
            for l in levels where l !== best && l.shows { l.makeWay(part) }
            guard part == 1 else { return }
            settled = true
            if first !== best { return }   // a better one came meanwhile: its turn
        }
        for l in levels where l !== best { l.show(0) }
        let gone = levels.filter { l in
            l !== best && (l.stale || abs(l.step - low) > 2 || levels.contains { $0 !== l && $0.step == l.step && !$0.stale && $0.box.contains(view) && !l.box.contains(view) })
        }
        if !gone.isEmpty {
            map.removeOverlays(gone.flatMap(\.overlays))
            levels.removeAll { l in gone.contains { $0 === l } }
        }
        link.invalidate(); self.link = nil
    }
}
