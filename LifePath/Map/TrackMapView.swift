import Core
import MapKit
import SwiftUI

/// A learned place's pin; the marker size follows the time spent there.
final class PlaceAnnotation: MKPointAnnotation {
    var placeId: Int64 = 0
    var totalSeconds = 0.0
}

struct TrackMapView: UIViewRepresentable {
    let data: MapData?
    let mode: MapMode
    let colour: LineColour
    let lineWidth: Double
    let dark: Bool
    let satellite: Bool
    let labels: MapLabels
    let visible: Bool
    let onRegion: @MainActor (MKCoordinateRegion, Double, Bool) -> Void   // region, view width in points, whether the map stands still
    let onPlace: @MainActor (Int64) -> Void
    var target: MKMapRect? = nil                 // set to fly the map there once
    var onLayers: @MainActor () -> Void = {}
    var bottomInset: CGFloat = 0                 // the floating panel: Apple's logo and Legal link sit just above it

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Muted, so LifePath's own layers carry the colour. A satellite photo with few labels has none.
    private var style: MKMapConfiguration {
        if satellite {
            guard labels != .few else { return MKImageryMapConfiguration() }
            let c = MKHybridMapConfiguration()
            c.pointOfInterestFilter = labels.filter
            return c
        }
        let c = MKStandardMapConfiguration(emphasisStyle: .muted)
        c.pointOfInterestFilter = labels.filter
        return c
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        // The three layers live as long as the map; only their content changes.
        let c = context.coordinator
        map.addOverlay(c.heat, level: .aboveRoads)
        map.addOverlay(c.fog, level: .aboveLabels)
        map.addOverlay(c.lines, level: .aboveLabels)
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
        if c.inset != bottomInset { c.inset = bottomInset; map.directionalLayoutMargins.bottom = bottomInset }
        if map.showsUserLocation != visible { map.showsUserLocation = visible }   // location only while on screen
        if let target, !(c.flown.map { MKMapRectEqualToRect($0, target) } ?? false) {
            c.flown = target
            map.setVisibleMapRect(target, edgePadding: UIEdgeInsets(top: 60, left: 20, bottom: 160, right: 20), animated: true)
        }
        if c.style?.satellite != satellite || c.style?.labels != labels {
            c.style = (satellite, labels)
            map.preferredConfiguration = style
        }
        guard let data, data.generation != c.shownGeneration || colour != c.shownColour || lineWidth != c.shownWidth || dark != c.shownDark else { return }
        c.shownGeneration = data.generation
        c.shownColour = colour
        c.shownWidth = lineWidth
        c.shownDark = dark
        c.fogRenderer.set(mode == .fog ? FogContent(data.fog, fills: data.fogFills, dark: dark) : nil, area: data.rect, changed: data.changed)
        c.heatRenderer.set(mode == .heat ? HeatContent(data.heatLines, places: data.heatPlaces, max: data.heatMax, dark: dark) : nil, area: data.rect, changed: data.changed)
        c.linesRenderer.set(mode == .streets ? LinesContent(data.lines, colour: colour, width: lineWidth, shadowed: true, dark: dark) : nil, area: data.rect, changed: data.changed)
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

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: TrackMapView
        var shownGeneration = -1
        var shownColour = LineColour.plain
        var shownWidth = 0.0
        var shownDark = false
        var style: (satellite: Bool, labels: MapLabels)?   // the map style last set
        var flown: MKMapRect?
        var inset: CGFloat = -1   // the bottom margin last set
        let fog = LayerOverlay(), lines = LayerOverlay(), heat = LayerOverlay()
        lazy var heatRenderer = LayerRenderer(overlay: heat)
        lazy var fogRenderer = LayerRenderer(overlay: fog)
        lazy var linesRenderer = LayerRenderer(overlay: lines)
        var shown: [String: MKOverlay] = [:]   // overlays on the map by key
        private var centered = false

        init(_ parent: TrackMapView) { self.parent = parent }

        func mapView(_ map: MKMapView, regionDidChangeAnimated animated: Bool) {
            let named = map.region.span.latitudeDelta < 0.15   // names from city zoom inward
            for a in map.annotations { (map.view(for: a) as? PlaceMarkerView)?.label.isHidden = !named }
            parent.onRegion(map.region, Double(map.bounds.width), true)
        }

        /// Many times a second while the map moves: only checks whether the next part must be loaded.
        func mapViewDidChangeVisibleRegion(_ map: MKMapView) { parent.onRegion(map.region, Double(map.bounds.width), false) }

        /// The first fix centres the map once; after that the owner pans freely.
        func mapView(_ map: MKMapView, didUpdate userLocation: MKUserLocation) {
            guard !centered, let loc = userLocation.location else { return }
            centered = true
            map.setRegion(MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 1500, longitudinalMeters: 1500), animated: false)
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let a = annotation as? PlaceAnnotation else { return nil }   // nil keeps the system's own location dot
            let v = map.dequeueReusableAnnotationView(withIdentifier: "place") as? PlaceMarkerView
                ?? PlaceMarkerView(annotation: a, reuseIdentifier: "place")
            v.annotation = a
            v.show(name: a.title, size: a.totalSeconds < 10 * 3600 ? 9 : a.totalSeconds < 100 * 3600 ? 11 : 13,
                   named: map.region.span.latitudeDelta < 0.15)
            v.accessibilityLabel = a.title
            v.accessibilityHint = "Shows this place's details"
            return v
        }

        func mapView(_ map: MKMapView, didSelect annotation: MKAnnotation) {
            guard let a = annotation as? PlaceAnnotation else { return }
            map.deselectAnnotation(a, animated: false)
            parent.onPlace(a.placeId)
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if overlay === fog { return fogRenderer }
            if overlay === lines { return linesRenderer }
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

/// A saved place: a small ink square on a paper edge, its name below from city zoom inward.
final class PlaceMarkerView: MKAnnotationView {
    let square = UIView(), label = UILabel()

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
