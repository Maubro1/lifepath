import Core
import MapKit

/// The one-colour lines as shapes the map draws itself: sharp at every size, with nothing to redraw while it moves. Each zoom step has
/// its own shape, made ahead for the steps around the screen's; while you zoom the next one blends in, so the lines never jump (owner, 27 Dec).
@MainActor final class LineShapes {
    private final class Level {
        let step: Int, box: MKMapRect, coarse: Bool   // coarse: made from thinned lines
        let overlays: [MKOverlay], renderers: [MKOverlayRenderer]   // the shadow, then the lines
        var alpha: CGFloat = 0, stale = false
        init(step: Int, box: MKMapRect, coarse: Bool, shapes: [Contours.Shape], dark: Bool, shadow: Double) {
            self.step = step; self.box = box; self.coarse = coarse
            guard !shapes.isEmpty else { overlays = []; renderers = []; return }
            func polygons(down d: Double) -> MKMultiPolygon {
                func ring(_ r: [Contours.Point], _ holes: [MKPolygon]? = nil) -> MKPolygon {
                    let p = r.map { MKMapPoint(x: $0.x, y: $0.y + d) }
                    return MKPolygon(points: p, count: p.count, interiorPolygons: holes)
                }
                return MKMultiPolygon(shapes.map { s in ring(s.outer, s.holes.map { ring($0) }) })
            }
            let under = MKMultiPolygonRenderer(multiPolygon: polygons(down: 1.2 * pow(2, Double(step))))
            under.fillColor = UIColor(white: 0, alpha: shadow * 0.6)
            under.strokeColor = UIColor(white: 0, alpha: shadow * 0.35); under.lineWidth = 2; under.lineJoin = .round
            let line = MKMultiPolygonRenderer(multiPolygon: polygons(down: 0))
            line.fillColor = UIColor(cgColor: cgColor(Palette.line, dark: dark))
            renderers = [under, line]; overlays = [under.multiPolygon, line.multiPolygon]
            for r in renderers { r.alpha = 0 }
        }
    }

    private weak var map: MKMapView?
    private let below: MKOverlay   // the picture layer: shapes lie right above it
    private var near: (lines: LinesContent, box: MKMapRect)?, far: (lines: LinesContent, whole: Bool)?
    private var levels: [Level] = [], making: Task<Void, Never>?, link: CADisplayLink?, before: CFTimeInterval = 0, round = 0
    private(set) var ready = false { didSet { if ready != oldValue { onReady(ready) } } }
    var onReady: @MainActor (Bool) -> Void = { _ in }   // the shapes show: the picture is no longer needed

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
        ready = false
    }

    /// Where the zoom lies between the steps: a whole number shows that step's shape alone, the rest is the share of the next one.
    /// Up close it stays at `LineLook.closest`; from there half a step on, so the lines keep the thickness they had.
    private func depth(_ map: MKMapView) -> Double {
        let t = log2(map.visibleMapRect.width / Swift.max(1, Double(map.bounds.width))), c = Double(LineLook.closest)
        return Swift.min(20, Swift.max(c, t + 0.5 * Swift.max(0, Swift.min(1, (t - c) / 2))))
    }

    /// For every step of a moving map: blends the shapes and makes the ones that will be needed next.
    func moved() {
        guard let map, near != nil, map.bounds.width > 0 else { return }
        make()
        if link == nil {
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            link = l; before = CACurrentMediaTime()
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
        for step in [low, low + 1, low + 2, low - 1] where step >= LineLook.closest && step <= 21 {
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
                guard let found else { clear(); return }   // too much to trace: the picture does it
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
        let now = CACurrentMediaTime(), most = CGFloat(Swift.min(0.05, now - before) / 0.2); before = now   // a full blend takes 0.2 s
        let view = map.visibleMapRect, d = depth(map), low = Int(d), share = CGFloat(d - Double(low))
        func best(_ ok: (Level) -> Bool) -> Level? {   // covering the screen first, then fresh, then detailed, then the newest
            levels.enumerated().filter { ok($0.element) }.max { a, b in
                func rank(_ l: (offset: Int, element: Level)) -> [Int] {
                    [l.element.box.contains(view) ? 1 : 0, l.element.stale ? 0 : 1, -abs(l.element.step - low), l.element.coarse ? 0 : 1, l.offset]
                }
                return rank(a).lexicographicallyPrecedes(rank(b))
            }?.element
        }
        guard let main = best({ _ in true }) else { return }
        let next = main.step == low && share > 0 ? best { $0.step == low + 1 && $0.box.contains(view) } : nil
        var settled = true
        func move(_ l: Level, to goal: CGFloat) {
            let a = l.alpha < goal ? Swift.min(goal, l.alpha + most) : Swift.max(goal, l.alpha - most)
            if a != goal { settled = false }
            guard a != l.alpha else { return }
            l.alpha = a
            for r in l.renderers { r.alpha = a }
        }
        move(main, to: 1)
        if let next { move(next, to: share) }
        for l in levels where l !== main && l !== next {   // others go only once the new one is fully there
            if main.alpha == 1 { move(l, to: 0) } else if l.alpha > 0 { settled = false }
        }
        if main.alpha == 1 {
            ready = true
            let gone = levels.filter { l in
                l !== main && l !== next && l.alpha == 0 && (l.stale || abs(l.step - low) > 2 || levels.contains { $0 !== l && $0.step == l.step && !$0.stale && $0.box.contains(view) && !l.box.contains(view) })
            }
            if !gone.isEmpty {
                map.removeOverlays(gone.flatMap(\.overlays))
                levels.removeAll { l in gone.contains { $0 === l } }
            }
        }
        if settled { link.invalidate(); self.link = nil }
    }
}
