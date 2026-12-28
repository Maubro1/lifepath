import Core
import MapKit

/// White spots: bits you went all the way around and never into, pale with an orange edge.
final class SpotsCover: MapCover {
    private let fill = CAShapeLayer()
    private var origin = MKMapPoint(), unit = 1.0, count = 0

    func set(_ rings: [[(lat: Double, lon: Double)]], on map: MKMapView) {
        guard !rings.isEmpty, map.bounds.width > 0 else { if count > 0 { count = 0; removeFromSuperview() }; return }
        attach(to: map)
        let all = rings.map(mapPoints)
        guard let o = all.first?.first, let pose = Pose(map, in: self) else { return }
        origin = o; unit = pose.scale; count = rings.count
        let path = CGMutablePath()   // in screen points, as the map stands now
        for r in all where r.count > 2 { path.addLines(between: r.map { CGPoint(x: ($0.x - o.x) / unit, y: ($0.y - o.y) / unit) }); path.closeSubpath() }
        fill.path = path; fill.lineJoin = .round
        fill.fillColor = UIColor.white.withAlphaComponent(0.45).cgColor
        fill.strokeColor = UIColor(Palette.satsuma).cgColor
        if fill.superlayer == nil { layer.addSublayer(fill) }
        moved(map)
    }

    func moved(_ map: MKMapView) {
        guard count > 0, superview != nil, let pose = Pose(map, in: self) else { return }
        Self.still { pose.place(fill, origin: origin, unit: unit); fill.lineWidth = 1.5 * pose.scale / unit }   // the edge stays as thin at every size
    }
}

/// The white spots to draw; `round` counts up with every change.
struct WhiteSpots { var rings: [[(lat: Double, lon: Double)]] = [], round = 0 }
