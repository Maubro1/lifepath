import Core
import MapKit

/// One neighbourhood lit, the rest of the map darker, until you move the map (owner, 27 Dec). Shapes the map draws itself, so they stay on
/// their streets however it moves.
@MainActor final class AreaSpotlight {
    private weak var map: MKMapView?
    private var renderers: [MKMultiPolygonRenderer] = [], link: CADisplayLink?
    private var part = 0.0, leaving = false   // how far it has faded in
    private var began: CFTimeInterval = 0, rest = MKMapRect.null   // since when it is lit, and where the map stood then

    func renderer(for overlay: MKOverlay) -> MKOverlayRenderer? { renderers.first { $0.overlay === overlay } }

    func show(_ area: Area, on map: MKMapView) {
        clear()
        func ring(_ c: [(lat: Double, lon: Double)], _ inside: [MKPolygon]? = nil) -> MKPolygon {
            let p = mapPoints(c)
            return MKPolygon(points: p, count: p.count, interiorPolygons: inside)
        }
        let all = mapRect(area.rings.flatMap { $0 }, pad: 0), rings = area.rings.map { ring($0) }, holes = area.holes.map { ring($0) }
        guard !all.isNull else { return }
        let shade = MKMultiPolygonRenderer(multiPolygon: MKMultiPolygon([MapShapes.ground(around: all, holes: rings)] + holes))
        shade.fillColor = UIColor(white: 0, alpha: 0.5)
        func edge(_ width: CGFloat, _ alpha: CGFloat) -> MKMultiPolygonRenderer {
            let r = MKMultiPolygonRenderer(multiPolygon: MKMultiPolygon((area.rings + area.holes).map { ring($0) }))
            r.strokeColor = UIColor(white: 1, alpha: alpha); r.lineWidth = width; r.lineJoin = .round
            return r
        }
        renderers = [shade, edge(9, 0.22), edge(2.5, 1)]   // a soft glow under a clear line
        for r in renderers { r.alpha = 0 }
        self.map = map; part = 0; leaving = false; rest = map.visibleMapRect; began = CACurrentMediaTime()
        map.addOverlays(renderers.map(\.overlay), level: .aboveLabels)
        run()
    }

    /// The map moves: once it is clearly away from where it stood, the light goes.
    func moved(_ view: MKMapRect) {
        guard !renderers.isEmpty, !leaving else { return }
        if CACurrentMediaTime() - began < 0.5 { rest = view }   // the map still settling; after that every move is yours
        guard max(abs(view.midX - rest.midX), abs(view.midY - rest.midY), abs(view.width - rest.width)) > rest.width * 0.02 else { return }
        leave()
    }

    func leave() { guard !renderers.isEmpty else { return }; leaving = true; run() }

    private func run() {
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ link: CADisplayLink) {
        let step = min(0.05, link.targetTimestamp - link.timestamp) / (leaving ? 0.4 : 0.2)
        part = leaving ? max(0, part - step) : min(1, part + step)
        for r in renderers { r.alpha = part * part * (3 - 2 * part) }
        if leaving, part == 0 { clear() } else if !leaving, part == 1 { link.invalidate(); self.link = nil }
    }

    private func clear() {
        link?.invalidate(); link = nil
        map?.removeOverlays(renderers.map(\.overlay)); renderers = []
    }
}
