import Core
import MapKit

/// The one-colour lines as shapes the map draws itself: sharp at every size, with nothing to redraw while it moves. Each zoom step has
/// its own shape, made ahead for the steps around the screen's. Only one step shows, always solid: blended by zoom (0.9.47 to 0.9.49), the next
/// step stayed half see-through wherever the zoom stopped (owner, 27 Dec: "make it normal steps again").
@MainActor final class LineShapes {
    private final class Level {
        let step: Int, box: MKMapRect, coarse: Bool   // coarse: made from thinned lines
        let overlays: [MKOverlay], renderers: [MKOverlayRenderer]   // the shadow, then the lines
        var stale = false
        init(step: Int, box: MKMapRect, coarse: Bool, shapes: [Contours.Shape], dark: Bool, shadow: Double) {
            let lift = LinesContent.lift(MKMetersPerMapPointAtLatitude(MKMapPoint(x: box.midX, y: box.midY).coordinate.latitude) * pow(2, Double(step)))
            self.step = step; self.box = box; self.coarse = coarse
            guard !shapes.isEmpty else { overlays = []; renderers = []; return }
            func polygons(down d: Double) -> MKMultiPolygon {
                func ring(_ r: [Contours.Point], _ holes: [MKPolygon]? = nil) -> MKPolygon {
                    let p = r.map { MKMapPoint(x: $0.x, y: $0.y + d) }
                    return MKPolygon(points: p, count: p.count, interiorPolygons: holes)
                }
                return MKMultiPolygon(shapes.map { s in ring(s.outer, s.holes.map { ring($0) }) })
            }
            let under = MKMultiPolygonRenderer(multiPolygon: polygons(down: 1.2 * lift.size * pow(2, Double(step))))
            under.fillColor = UIColor(white: 0, alpha: shadow * 0.6 * lift.strength)
            under.strokeColor = UIColor(white: 0, alpha: shadow * 0.35 * lift.strength); under.lineWidth = 2 * lift.size; under.lineJoin = .round
            let line = MKMultiPolygonRenderer(multiPolygon: polygons(down: 0))
            line.fillColor = UIColor(cgColor: cgColor(Palette.line, dark: dark))
            renderers = [under, line]; overlays = [under.multiPolygon, line.multiPolygon]
            for r in renderers { r.alpha = 0 }
        }
    }

    private weak var map: MKMapView?
    private let below: MKOverlay   // the picture layer: shapes lie right above it
    private var near: (lines: LinesContent, box: MKMapRect)?, far: (lines: LinesContent, whole: Bool)?
    private var levels: [Level] = [], making: Task<Void, Never>?, link: CADisplayLink?, round = 0
    private weak var shown: Level?   // the one step on the map, since `since`
    private var since: CFTimeInterval = 0, frames = 0
    var onFailed: @MainActor () -> Void = {}   // too much to trace: the picture has to do it

    init(below: MKOverlay) { self.below = below }

    func renderer(for overlay: MKOverlay) -> MKOverlayRenderer? {
        for l in levels { if let i = l.overlays.firstIndex(where: { $0 === overlay }) { return l.renderers[i] } }
        return nil
    }

    /// `changed`: other lines or another look; the old shapes stay until the new ones are there.
    func set(near: LinesContent, box: MKMapRect, far: (lines: LinesContent, whole: Bool)?, changed: Bool, on map: MKMapView) {
        self.map = map; self.near = (near, box); self.far = far
        if changed { for l in levels { l.stale = true }; round += 1; making?.cancel(); making = nil }
        moved()
    }

    func clear() {
        making?.cancel(); making = nil; near = nil; far = nil; round += 1
        link?.invalidate(); link = nil
        map?.removeOverlays(levels.flatMap(\.overlays)); levels = []
    }

    /// The zoom in steps; the whole part is the step that shows.
    /// Up close it stays at `LineLook.closest`; from there half a step on, so the lines keep the thickness they had.
    private func depth(_ map: MKMapView) -> Double {
        let t = log2(map.visibleMapRect.width / Swift.max(1, Double(map.bounds.width))), c = Double(LineLook.closest)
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

    private func wanted(_ step: Int, _ view: MKMapRect) -> (lines: LinesContent, box: MKMapRect, coarse: Bool)? {
        guard let near else { return nil }
        let point = pow(2, Double(step)), g = 64 * point, grow = 800 * point
        func out(_ r: MKMapRect) -> MKMapRect {
            let x = (r.minX / g).rounded(.down) * g, y = (r.minY / g).rounded(.down) * g
            return MKMapRect(x: x, y: y, width: (r.maxX / g).rounded(.up) * g - x, height: (r.maxY / g).rounded(.up) * g - y).intersection(.world)
        }
        let box = out(view.insetBy(dx: -grow, dy: -grow))
        if near.box.contains(box) { return (near.lines, box, false) }
        if let far, far.whole || !near.box.contains(view) { return (far.lines, box, !far.whole) }
        let part = box.intersection(near.box)
        return part.isNull || part.width < g || part.height < g ? nil : (near.lines, part, false)
    }

    private func make() {
        guard making == nil, let map else { return }
        let view = map.visibleMapRect, d = depth(map), low = Int(d)
        for step in [low, low + 1, low - 1, low + 2] where step >= LineLook.closest && step <= 21 {
            guard let w = wanted(step, view) else { continue }
            let edge = -200 * pow(2, Double(step)), room = view.insetBy(dx: edge, dy: edge).intersection(.world)
            if levels.contains(where: { l in
                l.step == step && !l.stale && (!l.coarse || w.coarse) && (l.box.contains(room) || MKMapRectEqualToRect(l.box, w.box))
            }) { continue }
            let mine = round
            making = Task {
                let found = await w.lines.traced(w.box, step: step)
                guard !Task.isCancelled, mine == round, let map = self.map else { return }
                making = nil
                guard let found else { clear(); onFailed(); return }
                let new = Level(step: step, box: w.box, coarse: w.coarse, shapes: found, dark: w.lines.dark, shadow: w.lines.shadow)
                levels.append(new)
                if let shade = new.overlays.first, let line = new.overlays.last {
                    map.insertOverlay(shade, above: below)
                    map.addOverlay(line, level: .aboveLabels)
                }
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
        guard let best = first else { return }
        if best !== shown { shown = best; since = now; frames = 0; for r in best.renderers { r.alpha = 1 } }
        frames += 1
        // The step before stays, solid, until the map has drawn this one. In frames too: a busy device shows few in that time (filmed, 27 Dec: no lines for a moment).
        guard now - since > 0.2, frames > 12 else { return }
        for l in levels where l !== best { for r in l.renderers where r.alpha != 0 { r.alpha = 0 } }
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
