import Core
import MapKit
import SwiftUI

/// The day on the map with a dot where you were. Everything on it is the map's own, so it all moves in the same frame.
struct DayMap: UIViewRepresentable {
    let data: DayData
    let at: Double
    let below: CGFloat   // how much of it lies under the panel
    /// A tap on your line: when you were there.
    let turn: (Double) -> Void
    @Environment(\.colorScheme) private var scheme

    final class Dot: NSObject, MKAnnotation { @objc dynamic var coordinate = CLLocationCoordinate2D() }
    final class Stop: MKPointAnnotation { var colour = UIColor.gray; var size: CGFloat = 10 }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> CreditedMapView {
        let map = CreditedMapView()
        map.delegate = context.coordinator
        map.preferredConfiguration = TrackMapView.style(satellite: false, names: false)
        map.showsCompass = false; map.isRotateEnabled = false; map.isPitchEnabled = false
        map.panel = below
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        tap.delegate = context.coordinator
        map.addGestureRecognizer(tap)
        map.accessibilityLabel = "Map of this day"
        return map
    }

    func updateUIView(_ map: CreditedMapView, context: Context) {
        let c = context.coordinator
        c.parent = self
        c.draw(map)
        map.onLayout = { [weak c, weak map] in if let c, let map { c.fit(map) } }
        c.move(map)
    }

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: DayMap
        private let dot = Dot()
        private var drawn: (day: Date, dark: Bool, names: Int)?, fitted = false
        private weak var mark: MKAnnotationView?

        init(_ parent: DayMap) { self.parent = parent }

        private func colour(_ s: DayData.Stay) -> UIColor { UIColor(parent.data.colour(s)) }

        func draw(_ map: MKMapView) {
            let d = parent.data, dark = parent.scheme == .dark, names = d.ranks.hashValue
            if let now = drawn, now.day == d.day, now.dark == dark, now.names == names { return }
            drawn = (d.day, dark, names)
            map.removeOverlays(map.overlays); map.removeAnnotations(map.annotations)
            let lines = d.trips.map { t in t.line.withUnsafeBufferPointer { MKPolyline(points: $0.baseAddress!, count: $0.count) } }
            if !lines.isEmpty { for title in ["edge", "line"] { let m = MKMultiPolyline(lines); m.title = title; map.addOverlay(m, level: .aboveLabels) } }
            var stops: [(s: DayData.Stay, time: Double)] = []   // one dot per place, larger the longer you were there
            for s in d.stays {
                let time = s.hours.upperBound - s.hours.lowerBound
                if let i = stops.firstIndex(where: { Geo.distance($0.s.lat, $0.s.lon, s.lat, s.lon) < 60 }) { stops[i].time += time } else { stops.append((s, time)) }
            }
            for s in stops {
                let a = Stop(); a.coordinate = CLLocationCoordinate2D(latitude: s.s.lat, longitude: s.s.lon)
                a.colour = colour(s.s); a.size = min(18, 9 + 3 * s.time.squareRoot()); a.title = s.s.name
                map.addAnnotation(a)
            }
            map.addAnnotation(dot)
        }

        /// The whole day in the part of the map that is free.
        func fit(_ map: MKMapView) {
            guard !fitted, map.bounds.width > 0, map.bounds.height > 200 else { return }
            let all = parent.data.all
            guard let f = all.first else { return }
            fitted = true
            var r = MKMapRect(origin: f, size: MKMapSize(width: 0, height: 0))
            for p in all { r = r.union(MKMapRect(origin: p, size: MKMapSize(width: 0, height: 0))) }
            let least = 700 * MKMapPointsPerMeterAtLatitude(f.coordinate.latitude)
            r = r.insetBy(dx: min(0, (r.width - least) / 2), dy: min(0, (r.height - least) / 2))
            map.setVisibleMapRect(r, edgePadding: UIEdgeInsets(top: map.safeAreaInsets.top + 24, left: 40, bottom: parent.below + 40, right: 40), animated: false)
            move(map)
        }

        func move(_ map: MKMapView) {
            let sure: Bool, p: MKMapPoint
            var colour = UIColor(Palette.satsuma)
            switch parent.data.spot(at: parent.at) {
            case let .sure(q):
                (sure, p) = (true, q)
                if let i = parent.data.parts.index(at: parent.at), case let .stay(n) = parent.data.parts.pieces[i].kind { colour = self.colour(parent.data.stays[n]) }
            case let .last(q, _): (sure, p) = (false, q)
            case .none: mark?.isHidden = true; return
            }
            dot.coordinate = p.coordinate
            mark?.isHidden = false
            paint(sure, colour)
            // Zoomed in by hand, the map comes along.
            guard fitted else { return }
            let q = map.convert(p.coordinate, toPointTo: map), free = map.bounds.inset(by: UIEdgeInsets(top: map.safeAreaInsets.top + 12, left: 20, bottom: parent.below + 16, right: 20))
            if !free.contains(q) { map.setCenter(p.coordinate, animated: false) }
        }

        private func paint(_ sure: Bool, _ colour: UIColor) {
            guard let l = mark?.layer.sublayers?.first as? CAShapeLayer else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            l.fillColor = (sure ? colour : UIColor(Palette.page)).resolvedColor(with: mark!.traitCollection).cgColor
            l.strokeColor = (sure ? UIColor.white : UIColor(Palette.muted)).resolvedColor(with: mark!.traitCollection).cgColor
            l.lineDashPattern = sure ? nil : [3, 3]
            CATransaction.commit()
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            let v = MKAnnotationView(annotation: annotation, reuseIdentifier: nil)
            v.displayPriority = .required; v.isEnabled = false
            if let s = annotation as? Stop {
                v.frame = CGRect(x: 0, y: 0, width: s.size, height: s.size)
                v.backgroundColor = s.colour; v.layer.cornerRadius = s.size / 2
                v.layer.borderWidth = 2; v.layer.borderColor = UIColor(Palette.page).resolvedColor(with: map.traitCollection).cgColor
                return v
            }
            v.frame = CGRect(x: 0, y: 0, width: 28, height: 28)
            v.zPriority = .max
            let l = CAShapeLayer(); l.path = CGPath(ellipseIn: CGRect(x: 2, y: 2, width: 24, height: 24), transform: nil); l.lineWidth = 4
            v.layer.addSublayer(l)
            v.layer.shadowOpacity = 0.28; v.layer.shadowRadius = 4; v.layer.shadowOffset = CGSize(width: 0, height: 1)
            mark = v
            Task { self.move(map) }
            return v
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let m = overlay as? MKMultiPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let r = MKMultiPolylineRenderer(multiPolyline: m), line = m.title == "line"
            r.strokeColor = UIColor(line ? Palette.satsuma : Palette.page).resolvedColor(with: map.traitCollection)
            r.lineWidth = line ? 4.5 : 8; r.lineCap = .round; r.lineJoin = .round
            return r
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        /// The next time after now that you were within a fingertip of the tap; from the start of the day again after the last one.
        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let map = g.view as? MKMapView else { return }
            let to = g.location(in: map), d = parent.data
            var hits: [(hour: Double, off: CGFloat)] = []
            for m in 0..<Int(d.parts.end * 60) {
                let h = (Double(m) + 0.5) / 60
                guard case let .sure(p) = d.spot(at: h) else { continue }
                let q = map.convert(p.coordinate, toPointTo: map), off = hypot(q.x - to.x, q.y - to.y)
                if off < 26 { hits.append((h, off)) }
            }
            guard let near = hits.map(\.off).min() else { return }
            var visits: [(hour: Double, off: CGFloat, last: Double)] = []
            for x in hits where x.off < near + 7 {
                if let v = visits.last, x.hour - v.last < 0.1 { visits[visits.count - 1].last = x.hour; if x.off < v.off { visits[visits.count - 1].hour = x.hour; visits[visits.count - 1].off = x.off } }
                else { visits.append((x.hour, x.off, x.hour)) }
            }
            if let v = visits.first(where: { $0.hour > parent.at + 0.05 }) ?? visits.first { parent.turn(v.hour) }
        }
    }
}
