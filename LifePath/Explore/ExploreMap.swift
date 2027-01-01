import Core
import MapKit
import SwiftUI

/// Apple's map with what Explore lays over it. Everything on it is the map's own, so it pans, pinches and moves in the same frame.
struct ExploreMap: UIViewRepresentable {
    struct Shade: Equatable {
        enum Kind { case mist, night }
        var kind: Kind
        var clear: [[CLLocationCoordinate2D]]   // the ground left clear
        var key: String
        static func == (a: Shade, b: Shade) -> Bool { a.key == b.key }
    }

    let look: ExploreStore.Look
    var shade: Shade?
    var side: Around.Side?
    var round: [(lat: Double, lon: Double)] = []
    var spot: CLLocationCoordinate2D?
    /// What to bring into view, in a new go whenever `key` changes.
    var frame: (rect: MKMapRect, key: String)
    var below: CGFloat                          // how much of it lies under the card
    var tap: ((CLLocationCoordinate2D) -> Void)?
    @Environment(\.colorScheme) private var scheme

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> CreditedMapView {
        let map = CreditedMapView()
        map.delegate = context.coordinator
        map.preferredConfiguration = TrackMapView.style(satellite: false, names: false)
        map.showsCompass = false; map.isRotateEnabled = false; map.isPitchEnabled = false
        map.cameraZoomRange = MKMapView.CameraZoomRange(maxCenterCoordinateDistance: 60_000)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        let twice = UITapGestureRecognizer(); twice.numberOfTapsRequired = 2; twice.cancelsTouchesInView = false; twice.delegate = context.coordinator
        tap.delegate = context.coordinator; tap.require(toFail: twice)   // zooming in with two taps picks nothing
        map.addGestureRecognizer(tap); map.addGestureRecognizer(twice)
        map.accessibilityLabel = "Map"
        return map
    }

    func updateUIView(_ map: CreditedMapView, context: Context) {
        let c = context.coordinator
        c.parent = self
        map.panel = below
        map.onLayout = { [weak c, weak map] in if let c, let map { c.fit(map) } }
        c.draw(map)
        c.fit(map)
    }

    /// A square of `metres` either way around a spot.
    static func around(_ lat: Double, _ lon: Double, _ metres: Double) -> MKMapRect {
        let p = MKMapPoint(CLLocationCoordinate2D(latitude: lat, longitude: lon)), r = metres * MKMapPointsPerMeterAtLatitude(lat)
        return MKMapRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
    }
    static func holding(_ coords: [(lat: Double, lon: Double)]) -> MKMapRect {
        coords.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: MKMapPoint(CLLocationCoordinate2D(latitude: $1.lat, longitude: $1.lon)), size: MKMapSize(width: 0, height: 0))) }
    }

    final class Mark: MKPointAnnotation { var words: String?; var home = false }

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: ExploreMap
        private var drawn: [String: String] = [:], framed = ""
        private var layers: [String: [MKOverlay]] = [:], marks: [String: Mark] = [:]
        private static let order = ["trips", "side", "shade", "edges", "round"]

        init(_ parent: ExploreMap) { self.parent = parent }

        /// Swaps one layer: the new one is there before the old one goes, so nothing blinks.
        private func put(_ name: String, _ key: String, on map: MKMapView, _ make: () -> [MKOverlay]) {
            guard drawn[name] != key else { return }
            drawn[name] = key
            let old = layers[name] ?? [], new = make()
            let above = Self.order.drop { $0 != name }.dropFirst().lazy.compactMap { self.layers[$0]?.first }.first
            for o in new { if let above { map.insertOverlay(o, below: above) } else { map.addOverlay(o, level: .aboveLabels) } }
            layers[name] = new
            map.removeOverlays(old)
        }

        func draw(_ map: MKMapView) {
            let p = parent, a = p.look.around, base = "\(a.lat) \(a.lon) \(p.scheme == .dark)"
            func line(_ c: [(lat: Double, lon: Double)]) -> MKPolyline { MKPolyline(coordinates: c.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }, count: c.count) }
            put("trips", base + " \(p.look.trips.count) \(p.round.isEmpty)", on: map) {
                let m = MKMultiPolyline(p.look.trips.map { t in t.withUnsafeBufferPointer { MKPolyline(points: $0.baseAddress!, count: $0.count) } })
                m.title = p.round.isEmpty ? "trips" : "pale"
                return [m]
            }
            put("side", base + " \(p.side.map { "\($0.from) \($0.width)" } ?? "")", on: map) {
                guard let s = p.side else { return [] }
                let arc = stride(from: 0.0, through: s.width, by: 2.5).map { Self.out(a, s.from + $0, a.radius) }
                let wedge: [(lat: Double, lon: Double)] = [(lat: a.lat, lon: a.lon)] + arc, area = MKPolygon(coordinates: wedge.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }, count: wedge.count)
                area.title = "side"
                return [area]
            }
            put("edges", base + " \(p.side.map { "\($0.from) \($0.width)" } ?? "")", on: map) {
                guard let s = p.side else { return [] }
                let corner = line([Self.out(a, s.from, a.radius), (a.lat, a.lon), Self.out(a, s.from + s.width, a.radius)])
                let bow = line(stride(from: 0.0, through: s.width, by: 2.5).map { Self.out(a, s.from + $0, 360) })
                corner.title = "corner"; bow.title = "bow"
                return [corner, bow]
            }
            put("shade", base + " \(p.shade?.key ?? "")", on: map) {
                guard let s = p.shade else { return [] }
                let far = 1.5, k = far / max(cos(a.lat * .pi / 180), 0.05)
                let all = [(-far, -k), (-far, k), (far, k), (far, -k)].map { CLLocationCoordinate2D(latitude: max(-85, min(85, a.lat + $0.0)), longitude: max(-179.9, min(179.9, a.lon + $0.1))) }
                let clear = s.clear.map { MKPolygon(coordinates: $0, count: $0.count) }, o = MKPolygon(coordinates: all, count: 4, interiorPolygons: clear)
                o.title = s.kind == .night ? "night" : "mist"
                return [o]
            }
            put("round", base + " \(p.round.count) \(p.round.dropFirst(p.round.count / 3).first.map { "\($0)" } ?? "") \(p.round.dropFirst(p.round.count * 2 / 3).first.map { "\($0)" } ?? "")", on: map) {
                guard p.round.count > 1 else { return [] }
                return ["roundEdge", "round"].map { let l = line(p.round); l.title = $0; return l }
            }
            mark("home", CLLocationCoordinate2D(latitude: a.lat, longitude: a.lon), nil, on: map)
            mark("spot", p.spot, nil, on: map)
            let word = p.side.map { s in Self.out(a, s.from + s.width / 2, 950) }
            mark("words", word.map { CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1) }, p.side.map { "\(Int($0.width))°" }, on: map)
        }

        private func mark(_ name: String, _ at: CLLocationCoordinate2D?, _ words: String?, on map: MKMapView) {
            let key = at.map { "\($0.latitude) \($0.longitude) \(words ?? "") \(parent.scheme == .dark)" } ?? ""
            guard drawn["mark " + name] != key else { return }
            drawn["mark " + name] = key
            if let old = marks.removeValue(forKey: name) { map.removeAnnotation(old) }
            guard let at else { return }
            let m = Mark(); m.coordinate = at; m.words = words; m.home = name == "home"
            marks[name] = m
            map.addAnnotation(m)
        }

        private static func out(_ a: Around, _ degrees: Double, _ metres: Double) -> (lat: Double, lon: Double) {
            let r = degrees * .pi / 180
            return Geo.offset(lat: a.lat, lon: a.lon, north: cos(r) * metres, east: sin(r) * metres)
        }

        func fit(_ map: MKMapView) {
            guard framed != parent.frame.key, map.bounds.width > 0, map.bounds.height > 300, !parent.frame.rect.isNull else { return }
            let first = framed.isEmpty
            framed = parent.frame.key
            map.setVisibleMapRect(parent.frame.rect, edgePadding: UIEdgeInsets(top: map.safeAreaInsets.top + 64, left: 28, bottom: parent.below + 24, right: 28), animated: !first && !UIAccessibility.isReduceMotionEnabled)
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            func colour(_ h: Hex, _ alpha: CGFloat = 1) -> UIColor { UIColor(h).resolvedColor(with: map.traitCollection).withAlphaComponent(alpha) }
            if let m = overlay as? MKMultiPolyline {
                let r = MKMultiPolylineRenderer(multiPolyline: m)
                r.strokeColor = colour(Palette.line, m.title == "pale" ? 0.35 : 0.9); r.lineWidth = 2.5; r.lineCap = .round; r.lineJoin = .round
                return r
            }
            if let p = overlay as? MKPolygon {
                let r = MKPolygonRenderer(polygon: p)
                switch p.title {
                case "night": r.fillColor = colour(Hex(light: 0x1B2540, dark: 0x05070D), 0.72); r.strokeColor = colour(Palette.mustard); r.lineWidth = 2
                case "mist": r.fillColor = colour(Palette.fog, 0.62)
                default: r.fillColor = colour(Palette.satsuma, 0.16)
                }
                r.lineJoin = .round
                return r
            }
            guard let l = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let r = MKPolylineRenderer(polyline: l)
            r.lineCap = .round; r.lineJoin = .round
            r.strokeColor = colour(l.title == "roundEdge" ? Palette.page : Palette.satsuma)
            r.lineWidth = switch l.title { case "roundEdge": 11; case "round": 6.5; case "bow": 5; default: 2.5 }
            return r
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let m = annotation as? Mark else { return nil }
            let v = MKAnnotationView(annotation: m, reuseIdentifier: nil)
            v.displayPriority = .required; v.isEnabled = false; v.zPriority = .max
            func colour(_ h: Hex) -> UIColor { UIColor(h).resolvedColor(with: map.traitCollection) }
            if let words = m.words {
                let l = UILabel(), font = UIFont(name: "BricolageGrotesque-96ptExtraBold", size: 46) ?? .systemFont(ofSize: 46, weight: .heavy)
                l.attributedText = NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: colour(Palette.satsuma), .strokeColor: colour(Palette.page), .strokeWidth: -7])
                l.sizeToFit()
                v.frame = l.bounds; v.addSubview(l)
                return v
            }
            let size: CGFloat = m.home ? 20 : 22
            v.frame = CGRect(x: 0, y: 0, width: size, height: size)
            v.backgroundColor = colour(m.home ? Palette.text : Palette.satsuma)
            v.layer.cornerRadius = m.home ? 5 : size / 2
            v.layer.borderWidth = 4; v.layer.borderColor = colour(Palette.page).cgColor
            return v
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let map = g.view as? MKMapView, let tap = parent.tap else { return }
            tap(map.convert(g.location(in: map), toCoordinateFrom: map))
        }
    }
}

/// A strip of minutes you pull under a fixed mark.
struct MinuteRuler: View {
    @Binding var minutes: Int
    let range: ClosedRange<Int>
    let step: Int
    @State private var from: Double?           // where it stood when the finger came down
    @State private var at: Double?             // where it stands under the finger
    private static let gap = 13.0

    var body: some View {
        let now = (at ?? Double(minutes)) / Double(step), low = Double(range.lowerBound / step), high = Double(range.upperBound / step)
        Canvas { g, size in
            let mid = Double(size.width) / 2, tall = Double(size.height), half = Int(mid / Self.gap) + 1
            for k in Int(now) - half...Int(now) + half + 1 where Double(k) >= low && Double(k) <= high {
                let off = (Double(k) - now) * Self.gap, x = mid + off, long = k % (step == 1 ? 5 : 3) == 0
                let fade = max(0.12, 1 - abs(off) / mid), h: Double = long ? 20 : 10
                g.fill(Path(roundedRect: CGRect(x: x - 1, y: (tall - h) / 2, width: 2, height: h), cornerRadius: 1), with: .color(.ink.opacity(0.75 * fade)))
            }
            g.fill(Path(roundedRect: CGRect(x: mid - 2, y: 5, width: 4, height: tall - 10), cornerRadius: 2), with: .color(.satsuma))
        }
        .frame(height: 44)
        .background(Color.card, in: .rect(cornerRadius: 14, style: .continuous))
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 2).onChanged { d in
            let start = from ?? Double(minutes)
            from = start
            let moved = Double(d.translation.width) / Self.gap * Double(step)
            let v = min(max(start - moved, Double(range.lowerBound)), Double(range.upperBound))
            at = v
            let m = Int((v / Double(step)).rounded()) * step
            if m != minutes { minutes = m }
        }.onEnded { _ in from = nil; withAnimation(.snappy(duration: 0.2)) { at = nil } })
        .sensoryFeedback(.selection, trigger: minutes)
        .accessibilityElement().accessibilityLabel("Minutes").accessibilityValue("\(minutes)")
        .accessibilityAdjustableAction { d in minutes = min(max(minutes + (d == .increment ? step : -step), range.lowerBound), range.upperBound) }
    }
}

/// The card that floats over the map, the same on every Explore page.
struct FloatingCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.page, in: .rect(cornerRadius: 28, style: .continuous))
            .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
            .padding(.horizontal, 12).padding(.bottom, 10)
    }
}
