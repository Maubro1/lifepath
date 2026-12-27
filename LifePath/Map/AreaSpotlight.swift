import Core
import MapKit

/// One neighbourhood lit, the rest of the map darker, until you move the map (owner, 27 Dec). It stays on its streets while it goes.
final class AreaSpotlight: MapCover {
    private let shade = CAShapeLayer(), glow = CAShapeLayer(), edge = CAShapeLayer()
    private var origin = MKMapPoint(), unit = 1.0, lit = false
    private var began: CFTimeInterval = 0, rest = MKMapRect.null   // since when it is lit, and where the map stood then

    func show(_ area: Area, on map: MKMapView) {
        removeFromSuperview(); attach(to: map)
        let rings = (area.rings + area.holes).map(mapPoints)
        guard let p = rings.first?.first, let pose = Pose(map, in: self) else { removeFromSuperview(); return }
        origin = p; unit = pose.scale; lit = true; rest = map.visibleMapRect; began = CACurrentMediaTime()
        let line = CGMutablePath()   // in screen points, as the map stands now
        for r in rings where r.count > 2 { line.addLines(between: r.map { CGPoint(x: ($0.x - p.x) / unit, y: ($0.y - p.y) / unit) }); line.closeSubpath() }
        let all = CGMutablePath()   // the screen and enough around it for the moment it takes to fade
        all.addRect(line.boundingBox.union(CGRect(x: (rest.minX - p.x) / unit, y: (rest.minY - p.y) / unit, width: rest.width / unit, height: rest.height / unit)).insetBy(dx: -2000, dy: -2000))
        all.addPath(line)
        shade.path = all; shade.fillRule = .evenOdd; shade.fillColor = UIColor(white: 0, alpha: 0.5).cgColor
        for (l, width, part) in [(glow, 9.0, 0.22), (edge, 2.5, 1)] {   // a soft glow under a clear line
            l.path = line; l.fillColor = nil; l.lineWidth = width; l.lineJoin = .round; l.strokeColor = UIColor(white: 1, alpha: part).cgColor
        }
        for l in [shade, glow, edge] { layer.addSublayer(l) }
        moved(map)
        alpha = 0
        UIView.animate(withDuration: 0.2) { self.alpha = 1 }
    }

    /// The map moves: once it is clearly away from where it stood, the light goes.
    func moved(_ map: MKMapView) {
        guard superview != nil, let pose = Pose(map, in: self) else { return }
        Self.still { for l in [shade, glow, edge] { pose.place(l, origin: origin, unit: unit) } }
        let view = map.visibleMapRect
        if CACurrentMediaTime() - began < 0.5 { rest = view }   // the map still settling; after that every move is yours
        if max(abs(view.midX - rest.midX), abs(view.midY - rest.midY), abs(view.width - rest.width)) > rest.width * 0.02 { leave() }
    }

    func leave() {
        guard lit else { return }
        lit = false
        let mine = began
        UIView.animate(withDuration: 0.4, delay: 0, options: .beginFromCurrentState) { self.alpha = 0 } completion: { _ in
            if !self.lit, self.began == mine { self.removeFromSuperview() }
        }
    }
}
