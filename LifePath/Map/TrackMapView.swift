import Core
import MapKit
import SwiftUI

/// A learned place's pin; the marker size follows the time spent there.
final class PlaceAnnotation: MKPointAnnotation {
    var placeId: Int64 = 0
    var totalSeconds = 0.0
}

/// MapKit's own switch for every name it draws, one that Apple does not document. On an iOS without it the names stay, as before.
@MainActor @objc private protocol NameSwitch {
    @objc(_showsLabels) var showsAppleNames: Bool { get }
    @objc(_setShowsLabels:) func setShowsAppleNames(_ on: Bool)
}

extension MKMapView {
    static let canHideNames = instancesRespond(to: Selector(("_setShowsLabels:"))) && instancesRespond(to: Selector(("_showsLabels")))
}

/// Somewhere to fly the map, once each time one is made; `area` is lit there.
struct MapTarget {
    let id = UUID(), rect: MKMapRect
    var area: Area?
}

struct TrackMapView: UIViewRepresentable {
    let data: MapData?
    let mode: MapMode
    let colour: LineColour
    let lineWidth: Double, lineOften: Double   // see `LineLook`
    let dark: Bool
    let satellite: Bool
    let labels: MapLabels
    let visible: Bool
    let onRegion: @MainActor (MKCoordinateRegion, Double, Bool) -> Void   // region, view width in points, whether the map stands still
    let onPlace: @MainActor (Int64) -> Void
    var target: MapTarget? = nil                 // set to fly the map there once
    var onLayers: @MainActor () -> Void = {}
    var bottomInset: CGFloat = 0                 // the floating panel: Apple's logo and Legal link sit just above it
    var whiteSpots = WhiteSpots()
    var onSpot: @MainActor (WhiteSpot) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Muted, so LifePath's own layers carry the colour. Shops, sights and all names on a photo are left to `MapNamer`; `names`: except
    /// on a photo far out or where no streets are stored.
    static func style(satellite: Bool, names: Bool) -> MKMapConfiguration {
        if satellite {
            guard names else { return MKImageryMapConfiguration() }
            let c = MKHybridMapConfiguration()
            c.pointOfInterestFilter = .excludingAll
            return c
        }
        let c = MKStandardMapConfiguration(emphasisStyle: .muted)
        c.pointOfInterestFilter = .excludingAll
        return c
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = CreditedMapView()
        map.delegate = context.coordinator
        // The two pictures live as long as the map; only their content changes.
        let c = context.coordinator
        map.addOverlay(c.heat, level: .aboveRoads)
        map.addOverlay(c.lines, level: .aboveLabels)
        c.namer.show = { [weak c, weak map] names, apple in if let c, let map { c.show(names, apple: apple, on: map) } }
        let twice = UITapGestureRecognizer(), once = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tapped))
        twice.numberOfTapsRequired = 2; once.require(toFail: twice)   // twice zooms in
        for g in [twice, once] { g.cancelsTouchesInView = false; g.delegate = c; map.addGestureRecognizer(g) }
        map.showsCompass = false   // the column below owns the compass, so it never overlaps the locate button
        // One column, top right: layers, locate, compass (only when rotated); fixed 8 pt gaps.
        let layers = UIButton(type: .system, primaryAction: UIAction { [weak c] _ in c?.parent.onLayers() })
        layers.setImage(UIImage(systemName: "square.3.layers.3d"), for: .normal)
        layers.accessibilityLabel = "Map layers"
        let locate = MKUserTrackingButton(mapView: map)
        locate.accessibilityLabel = "Locate me"
        let compass = MKCompassButton(mapView: map)
        compass.compassVisibility = .adaptive
        for v in [layers, locate] as [UIView] {
            v.tintColor = UIColor(Palette.satsuma)
            v.widthAnchor.constraint(equalToConstant: 44).isActive = true
            v.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }
        // Layers and locate share one glass capsule (system Liquid Glass); the compass sits below it when the map is rotated.
        let pair = UIStackView(arrangedSubviews: [layers, locate])
        pair.axis = .vertical
        let glass = UIVisualEffectView(effect: UIGlassEffect())
        glass.layer.cornerRadius = 22; glass.layer.cornerCurve = .continuous; glass.clipsToBounds = true
        pair.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(pair)
        NSLayoutConstraint.activate([
            pair.topAnchor.constraint(equalTo: glass.contentView.topAnchor), pair.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            pair.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor), pair.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
        ])
        let column = UIStackView(arrangedSubviews: [glass, compass])
        column.axis = .vertical; column.spacing = 8; column.alignment = .center
        column.translatesAutoresizingMaskIntoConstraints = false
        map.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: map.safeAreaLayoutGuide.topAnchor, constant: 8),
            column.trailingAnchor.constraint(equalTo: map.safeAreaLayoutGuide.trailingAnchor, constant: -8),
        ])
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let c = context.coordinator
        c.parent = self
        // Compared with what we last set, never with the map's own margins: iOS reports them with the safe area added, so that
        // comparison never matched, and re-setting margins on every update re-laid out the map, which reloaded and redrew the lines.
        if c.inset != bottomInset { c.inset = bottomInset; map.directionalLayoutMargins.bottom = bottomInset + 8; (map as? CreditedMapView)?.panel = bottomInset }
        if map.showsUserLocation != visible { map.showsUserLocation = visible }   // location only while on screen
        if let target, c.flown != target.id, map.bounds.width > 0 {
            c.flown = target.id
            c.centered = true
            // Straight there: a flight zooms out on the way, and a panel that changed meanwhile left the map far out (owner, 27 Dec). A tall
            // panel (the opened list of steps) takes no more than a third of the screen. The map adds margins of its own, not quite the
            // panel's height: so look where the place landed, and lift it when it is under the panel.
            let third = map.bounds.height / 3, floor = map.bounds.height - min(third, map.safeAreaInsets.bottom + bottomInset) - 16
            var pad = UIEdgeInsets(top: 60, left: 16, bottom: 16 - max(0, map.layoutMargins.bottom - third), right: 16)
            for _ in 0..<3 {
                map.setVisibleMapRect(target.rect, edgePadding: pad, animated: false)
                let low = map.convert(MKMapPoint(x: target.rect.midX, y: target.rect.maxY).coordinate, toPointTo: map).y
                guard low > floor + 1 else { break }
                pad.bottom += low - floor
            }
            if let a = target.area { c.spotlight.show(a, on: map) } else { c.spotlight.leave() }
        }
        if c.shownSpots != whiteSpots.round, map.bounds.width > 0 { 
            c.shownSpots = whiteSpots.round
            if let old = c.spots { map.removeOverlay(old) }
            c.spots = SpotShapes.of(whiteSpots.all)
            if let new = c.spots { map.addOverlay(new, level: .aboveRoads) }
            c.fog.mark(c.spots?.polygons ?? [])
        }
        if c.style?.satellite != satellite || c.style?.names != (satellite && c.appleNames) {
            c.style = (satellite, satellite && c.appleNames)
            map.preferredConfiguration = Self.style(satellite: satellite, names: c.appleNames)
        }
        let ground: NameLook.Ground = satellite ? .photo : dark ? .night : .paper
        if ground != c.ground || mode != c.shownMode { c.ground = ground; c.shownMode = mode; c.repaint(map) }
        c.findNames(map, still: true)
        guard let data, data.generation != c.shownGeneration || colour != c.shownColour || lineWidth != c.shownWidth || lineOften != c.shownOften || dark != c.shownDark || satellite != c.shownSatellite else { return }
        let restyled = lineWidth != c.shownWidth || lineOften != c.shownOften || dark != c.shownDark || satellite != c.shownSatellite
        c.shownGeneration = data.generation
        if data.changed { c.namer.forget() }
        c.shownColour = colour
        c.shownWidth = lineWidth
        c.shownOften = lineOften
        c.shownDark = dark
        c.shownSatellite = satellite
        if mode == .fog {
            let pockets = data.fogFills.reduce(into: Hasher()) { h, f in for r in f.rects { h.combine(r.minLat); h.combine(r.minLon); h.combine(r.maxLat); h.combine(r.maxLon) } }.finalize()
            c.fog.set(data, dark: dark, changed: data.changed || restyled || pockets != c.shownPockets, on: map)
            c.shownPockets = pockets
        } else { c.fog.clear() }
        c.heatRenderer.set(mode == .heat ? HeatContent(data.heatLines, places: data.heatPlaces, max: data.heatMax, dark: dark) : nil, area: data.rect, changed: data.changed)
        // A dark map or a photo hides a light shadow.
        c.showLines(mode == .streets ? LinesContent(data.lines, colour: colour, width: lineWidth, often: lineOften, shadow: dark || satellite ? 0.7 : 0.45, dark: dark) : nil, data, restyled: restyled, on: map)
        // Overlays are keyed: unchanged ones stay on the map, new ones are added before stale ones go, so nothing blinks.
        var wanted: [(key: String, level: MKOverlayLevel, make: () -> MKOverlay)] = []
        for (id, cells) in data.outlines {
            wanted.append(("o\(id)-\(cells.hashValue)-\(dark)", .aboveRoads, {
                MKMultiPolygon(cells.map { c in   // one square per 5 m cell; one shape, so the fill has no seams
                    let a = PlaceGrid.center(of: c), b = PlaceGrid.center(of: PlaceCell(x: c.x + 1, y: c.y + 1))
                    let h = ((b.lat - a.lat) / 2, (b.lon - a.lon) / 2)
                    var corners = [(-1.0, -1.0), (-1, 1), (1, 1), (1, -1)].map {
                        CLLocationCoordinate2D(latitude: a.lat + $0.0 * h.0, longitude: a.lon + $0.1 * h.1)
                    }
                    return MKPolygon(coordinates: &corners, count: 4)
                })
            }))
        }
        for w in wanted where c.shown[w.key] == nil {
            let o = w.make()
            c.shown[w.key] = o
            map.addOverlay(o, level: w.level)
        }
        let keys = Set(wanted.map(\.key))
        let stale = c.shown.filter { !keys.contains($0.key) }
        map.removeOverlays(Array(stale.values))
        for k in stale.keys { c.shown[k] = nil }
        let pins = data.places.map { p -> PlaceAnnotation in
            let a = PlaceAnnotation()
            let pin = p.pin!   // the loader keeps only places with a pin
            a.coordinate = CLLocationCoordinate2D(latitude: pin.lat, longitude: pin.lon)
            a.title = p.name ?? String(format: "Place near %.4f, %.4f", pin.lat, pin.lon)
            a.placeId = p.id
            a.totalSeconds = p.totalSeconds
            return a
        }
        func same(_ a: PlaceAnnotation, _ b: PlaceAnnotation) -> Bool {
            a.placeId == b.placeId && a.title == b.title && a.totalSeconds == b.totalSeconds
                && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
        }
        // Unchanged pins stay on the map, so they never blink.
        let old = Dictionary(map.annotations.compactMap { $0 as? PlaceAnnotation }.map { ($0.placeId, $0) }, uniquingKeysWith: { a, _ in a })
        let fresh = pins.filter { p in !(old[p.placeId].map { same($0, p) } ?? false) }
        let ids = Set(pins.map(\.placeId)), replaced = Set(fresh.map(\.placeId))
        map.removeAnnotations(old.values.filter { !ids.contains($0.placeId) || replaced.contains($0.placeId) })
        map.addAnnotations(fresh)
    }

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: TrackMapView
        var shownGeneration = -1
        var shownColour = LineColour.plain
        var shownWidth = 0.0, shownOften = 0.0
        var shownDark = false
        var shownSatellite = false
        var style: (satellite: Bool, names: Bool)?   // the map style last set
        let namer = MapNamer()
        var appleNames = false
        var ground = NameLook.Ground.paper
        var shownMode = MapMode.streets
        private var heading = 0.0
        var flown: UUID?
        let spotlight = AreaSpotlight()
        var spots: SpotShapes?
        var shownSpots = -1   // the round of white spots last drawn
        var shownPockets = 0   // the closed pockets in the fog last set
        var inset: CGFloat = -1   // the bottom margin last set
        let lines = LayerOverlay(), heat = LayerOverlay()
        lazy var heatRenderer = LayerRenderer(overlay: heat)
        lazy var linesRenderer = LayerRenderer(overlay: lines)
        var shown: [String: MKOverlay] = [:]   // overlays on the map by key
        lazy var shapes = MapShapes(below: lines)
        let fog = FogCover()
        let anchor = MapAnchor()
        var centered = false

        init(_ parent: TrackMapView) { self.parent = parent }

        /// The lines as shapes; the picture only has the dashed rough stretches, or all of them when shapes can't be made.
        /// One colour only: a shape can't change colour along the way.
        func showLines(_ lines: LinesContent?, _ data: MapData, restyled: Bool, on map: MKMapView) {
            guard let lines, lines.colour == .plain else {
                shapes.clear()
                linesRenderer.set(lines, area: data.rect, changed: data.changed)
                return
            }
            var rough = lines
            rough.lines.removeAll { !$0.line.rough }
            let area = data.rect
            shapes.onFailed = { [weak self] in self?.linesRenderer.set(lines, area: area, changed: false) }
            linesRenderer.set(rough, area: area, changed: data.changed)
            let far = data.far.map { f in (content: LinesContent(f.lines, colour: .plain, width: lines.width, often: lines.often, shadow: lines.shadow, dark: lines.dark) as any ShapeContent, whole: f.whole) }
            shapes.set(near: lines, box: area, far: far, changed: data.changed || restyled, on: map)
        }

        func mapView(_ map: MKMapView, regionDidChangeAnimated animated: Bool) {
            let named = map.region.span.latitudeDelta < 0.15   // names from city zoom inward
            for a in map.annotations { (map.view(for: a) as? PlaceMarkerView)?.label.isHidden = !named }
            parent.onRegion(map.region, Double(map.bounds.width), true)
            findNames(map, still: true)
        }

        /// Checked at every update and move, and against the map itself: under None they once came and went by themselves (owner, 27 Dec).
        private func switchNames(_ map: MKMapView) {
            guard MKMapView.canHideNames else { return }
            let on = parent.satellite || parent.labels != .off && appleNames   // on a photo the map style decides
            if (map as AnyObject).showsAppleNames != on { (map as AnyObject).setShowsAppleNames?(on) }
        }

        func findNames(_ map: MKMapView, still: Bool) {
            switchNames(map)
            guard parent.visible, map.bounds.width > 0 else { return }
            let c = CGPoint(x: map.bounds.midX, y: map.bounds.midY)
            let p = MKMapPoint(map.convert(c, toCoordinateFrom: map)), q = MKMapPoint(map.convert(CGPoint(x: c.x + 100, y: c.y), toCoordinateFrom: map))
            let v = NameView(x: p.x, y: p.y, scale: hypot(q.x - p.x, q.y - p.y) / 100, heading: atan2(q.y - p.y, q.x - p.x),
                             width: map.bounds.width, height: map.bounds.height)
            guard v.scale > 0, v.scale.isFinite else { return }
            if abs(v.heading - heading) > 0.001 {   // street names turn along with their street
                heading = v.heading
                for a in map.annotations { if let a = a as? NameAnnotation { (map.view(for: a) as? NameMarkerView)?.turn(a.name, heading: heading) } }
            }
            // On the standard map All keeps Apple's names, which also have the water and road numbers.
            let own = parent.satellite || MKMapView.canHideNames && parent.labels != .all
            namer.update(v, labels: parent.labels, own: own, places: parent.data?.places ?? [], still: still)
        }

        /// Names that stay are left alone; the others fade in and out, and none ever slides.
        func show(_ names: [MapName], apple: Bool, on map: MKMapView) {
            var old = Dictionary(grouping: map.annotations.compactMap { $0 as? NameAnnotation }.filter { !$0.leaving }, by: \.name.id), fresh: [NameAnnotation] = []
            for n in names {
                if let i = old[n.id]?.firstIndex(where: { $0.name.left == n.left && $0.name.x == n.x && $0.name.y == n.y }) { old[n.id]?.remove(at: i) }
                else { fresh.append(NameAnnotation(n)) }
            }
            let gone = old.values.flatMap { $0 }
            for a in gone { a.leaving = true }
            UIView.animate(withDuration: 0.2) { for a in gone { map.view(for: a)?.alpha = 0 } } completion: { _ in map.removeAnnotations(gone) }
            map.addAnnotations(fresh)
            if apple != appleNames {
                appleNames = apple
                switchNames(map)
                if parent.satellite { style = (true, apple); map.preferredConfiguration = TrackMapView.style(satellite: true, names: apple) }
            }
        }

        func repaint(_ map: MKMapView) {
            for a in map.annotations { if let a = a as? NameAnnotation { (map.view(for: a) as? NameMarkerView)?.show(a.name, on: ground, heading: heading) } }
            for a in map.annotations { (map.view(for: a) as? PlaceMarkerView)?.set(onPhoto: ground == .photo, heat: shownMode == .heat) }
        }

        func mapView(_ map: MKMapView, didAdd views: [MKAnnotationView]) {
            for v in views where v is NameMarkerView {
                v.alpha = 0
                UIView.animate(withDuration: 0.2) { v.alpha = 1 }
            }
        }

        /// Many times a second while the map moves: only checks whether the next part must be loaded.
        func mapViewDidChangeVisibleRegion(_ map: MKMapView) {
            parent.onRegion(map.region, Double(map.bounds.width), false)
            anchor.keep(on: map)
            shapes.moved(); fog.moved(); spotlight.moved(map)
            findNames(map, still: false)
        }

        /// The first fix centres the map once; after that the owner pans freely.
        func mapView(_ map: MKMapView, didUpdate userLocation: MKUserLocation) {
            guard !centered, let loc = userLocation.location else { return }
            centered = true
            map.setRegion(MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 1500, longitudinalMeters: 1500), animated: false)
            if DemoData.argument("-lag") != nil { Task { try? await Task.sleep(for: .seconds(4)); _ = LagProbe(map) } }
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is LagProbe.Spot {
                let v = LagProbe.HookView(annotation: annotation, reuseIdentifier: nil)
                v.frame = CGRect(x: 0, y: 0, width: 24, height: 24); v.backgroundColor = .cyan; v.displayPriority = .required
                (v.layer as? LagProbe.HookLayer)?.hook = { [weak map] in if let map, let l = LagProbe.shared { l.byHook.moved(map) } }
                return v
            }
            if let a = annotation as? NameAnnotation {
                let v = map.dequeueReusableAnnotationView(withIdentifier: "name") as? NameMarkerView ?? NameMarkerView(annotation: a, reuseIdentifier: "name")
                v.annotation = a
                v.show(a.name, on: ground, heading: heading)
                return v
            }
            if let a = annotation as? MapAnchor { return MapAnchorView(a) { [weak self, weak map] in if let self, let map { fog.moved(); spotlight.moved(map); if let l = LagProbe.shared { l.byDelegate.moved(map) } } } }
            guard let a = annotation as? PlaceAnnotation else { return nil }   // nil keeps the system's own location dot
            let v = map.dequeueReusableAnnotationView(withIdentifier: "place") as? PlaceMarkerView
                ?? PlaceMarkerView(annotation: a, reuseIdentifier: "place")
            v.annotation = a
            v.show(name: a.title, size: a.totalSeconds < 10 * 3600 ? 9 : a.totalSeconds < 100 * 3600 ? 11 : 13,
                   named: map.region.span.latitudeDelta < 0.15)
            v.set(onPhoto: ground == .photo, heat: shownMode == .heat)
            v.accessibilityLabel = a.title
            v.accessibilityHint = "Shows this place's details"
            return v
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
        /// Pins and buttons keep their own taps.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var v = touch.view
            while let w = v, !(w is MKMapView) { if w is MKAnnotationView || w is UIControl { return false }; v = w.superview }
            return true
        }

        /// A white spot under the finger, the smallest one when they lie over each other.
        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let map = g.view as? MKMapView, let spots else { return }
            let p = MKMapPoint(map.convert(g.location(in: map), toCoordinateFrom: map))
            let all = zip(spots.polygons, spots.shown).filter { shape, _ in
                let r = MKPolygonRenderer(polygon: shape)
                return r.path?.contains(r.point(for: p)) ?? false
            }
            if let hit = all.min(by: { $0.0.boundingMapRect.width < $1.0.boundingMapRect.width }) { parent.onSpot(hit.1) }
        }

        func mapView(_ map: MKMapView, didSelect annotation: MKAnnotation) {
            guard let a = annotation as? PlaceAnnotation else { return }
            map.deselectAnnotation(a, animated: false)
            parent.onPlace(a.placeId)
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let l = LagProbe.shared, overlay === l.overlay || overlay === l.shade {
                let r = MKPolygonRenderer(polygon: overlay as! MKPolygon); r.fillColor = overlay === l.shade ? UIColor(white: 0, alpha: 0.5) : .red; return r
            }
            if overlay === lines { return linesRenderer }
            if let s = overlay as? SpotShapes { return s.renderer }
            if let r = shapes.renderer(for: overlay) { return r }
            if let shape = overlay as? MKMultiPolygon {
                let r = MKMultiPolygonRenderer(multiPolygon: shape)
                r.fillColor = UIColor(Palette.text).withAlphaComponent(0.12)
                return r
            }
            if overlay === heat { return heatRenderer }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

/// The map with Apple's logo and its Legal link small, as far from the side of the screen as from the panel below (owner, 26 Dec).
final class CreditedMapView: MKMapView {
    var panel: CGFloat = 0 { didSet { setNeedsLayout() } }   // the floating panel's height above the safe area
    var onLayout: () -> Void = {}

    override func layoutSubviews() {
        // Found by name, as MapKit has no way to size them: under another name they stay as Apple draws them.
        let credits = subviews.filter { v in ["Logo", "Attribution"].contains { String(describing: type(of: v)).contains($0) } }
        for v in credits { v.transform = .identity }   // MapKit places them unscaled
        super.layoutSubviews()
        onLayout()
        // Shrunk as one piece, so the logo and "Legal" stay on one line the way Apple lines them up.
        let shown = credits.filter { $0.frame.width > 0 }
        guard let left = shown.map(\.frame.minX).min(),
              let bottom = (shown.first { String(describing: type(of: $0)).contains("Attribution") } ?? shown.first)?.frame.maxY else { return }
        let small: CGFloat = 0.7, floor = bounds.height - safeAreaInsets.bottom - panel - MapCredit.below, x = safeAreaInsets.left + MapCredit.gap
        for v in shown {
            let f = v.frame
            v.transform = CGAffineTransform(translationX: x + (f.midX - left) * small - f.midX, y: floor + (f.midY - bottom) * small - f.midY).scaledBy(x: small, y: small)
        }
    }
}

/// A saved place: a small ink square on a paper edge, its name below from city zoom inward.
final class PlaceMarkerView: MKAnnotationView {
    let square = UIView(), label = UILabel()

    /// On a photo the name is white with a dark edge, like the others there. In Heat the glow marks the place: the square would cover its
    /// hottest part (owner, 26 Dec); it can still be tapped.
    func set(onPhoto: Bool, heat: Bool) {
        label.textColor = onPhoto ? .white : UIColor(Palette.text)
        label.layer.shadowOpacity = onPhoto ? 0.9 : 0
        square.isHidden = heat
    }

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        displayPriority = .required   // every place at every zoom
        square.backgroundColor = UIColor(Palette.text)
        square.layer.borderColor = UIColor(Palette.card).cgColor
        square.layer.borderWidth = 2
        label.font = .preferredFont(forTextStyle: .caption2)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = UIColor(Palette.text)
        label.textAlignment = .center
        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowRadius = 2
        label.layer.shadowOffset = .zero
        addSubview(square); addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    func show(name: String?, size: CGFloat, named: Bool) {
        label.text = name
        label.isHidden = !named
        label.sizeToFit()
        let w = max(size, label.bounds.width)
        frame = CGRect(x: 0, y: 0, width: w, height: size + 2 + label.bounds.height)
        square.frame = CGRect(x: (w - size) / 2, y: 0, width: size, height: size)
        label.frame = CGRect(x: 0, y: size + 2, width: w, height: label.bounds.height)
        centerOffset = CGPoint(x: 0, y: (label.bounds.height + 2) / 2)   // the square sits on the place
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        square.layer.borderColor = UIColor(Palette.card).cgColor   // a CGColor does not follow the appearance by itself
    }
}
