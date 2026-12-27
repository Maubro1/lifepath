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
    let lineWidth: Double, lineOften: Double   // see `LineLook`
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

    /// Muted, so LifePath's own layers carry the colour. Shops, sights and all names on a photo are left to `MapNamer`; `names`: except
    /// on a photo far out or where no streets are stored.
    private static func style(satellite: Bool, names: Bool) -> MKMapConfiguration {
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
        // The three layers live as long as the map; only their content changes.
        let c = context.coordinator
        map.addOverlay(c.heat, level: .aboveRoads)
        map.addOverlay(c.fog, level: .aboveLabels)
        map.addOverlay(c.lines, level: .aboveLabels)
        c.namer.show = { [weak c, weak map] names, apple in if let c, let map { c.show(names, apple: apple, on: map) } }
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
        if let target, !(c.flown.map { MKMapRectEqualToRect($0, target) } ?? false) {
            c.flown = target
            map.setVisibleMapRect(target, edgePadding: UIEdgeInsets(top: 60, left: 20, bottom: 160, right: 20), animated: true)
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
        c.shownColour = colour
        c.shownWidth = lineWidth
        c.shownOften = lineOften
        c.shownDark = dark
        c.shownSatellite = satellite
        c.fogRenderer.set(mode == .fog ? FogContent(data.fog, fills: data.fogFills, dark: dark) : nil, area: data.rect, changed: data.changed)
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

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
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
        var flown: MKMapRect?
        var inset: CGFloat = -1   // the bottom margin last set
        let fog = LayerOverlay(), lines = LayerOverlay(), heat = LayerOverlay()
        lazy var heatRenderer = LayerRenderer(overlay: heat)
        lazy var fogRenderer = LayerRenderer(overlay: fog)
        lazy var linesRenderer = LayerRenderer(overlay: lines)
        var shown: [String: MKOverlay] = [:]   // overlays on the map by key
        lazy var shapes = LineShapes(below: lines)
        private var centered = false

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
            let far = data.far.map { f in (lines: LinesContent(f.lines, colour: .plain, width: lines.width, often: lines.often, shadow: lines.shadow, dark: lines.dark), whole: f.whole) }
            shapes.set(near: lines, box: area, far: far, changed: data.changed || restyled, on: map)
        }

        func mapView(_ map: MKMapView, regionDidChangeAnimated animated: Bool) {
            let named = map.region.span.latitudeDelta < 0.15   // names from city zoom inward
            for a in map.annotations { (map.view(for: a) as? PlaceMarkerView)?.label.isHidden = !named }
            parent.onRegion(map.region, Double(map.bounds.width), true)
            findNames(map, still: true)
        }

        func findNames(_ map: MKMapView, still: Bool) {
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
            namer.update(v, labels: parent.labels, satellite: parent.satellite, places: parent.data?.places ?? [], still: still)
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
            shapes.moved()
            findNames(map, still: false)
        }

        /// The first fix centres the map once; after that the owner pans freely.
        func mapView(_ map: MKMapView, didUpdate userLocation: MKUserLocation) {
            guard !centered, let loc = userLocation.location else { return }
            centered = true
            map.setRegion(MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 1500, longitudinalMeters: 1500), animated: false)
            LabelProbe.run(map)
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let a = annotation as? NameAnnotation {
                let v = map.dequeueReusableAnnotationView(withIdentifier: "name") as? NameMarkerView ?? NameMarkerView(annotation: a, reuseIdentifier: "name")
                v.annotation = a
                v.show(a.name, on: ground, heading: heading)
                return v
            }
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

        func mapView(_ map: MKMapView, didSelect annotation: MKAnnotation) {
            guard let a = annotation as? PlaceAnnotation else { return }
            map.deselectAnnotation(a, animated: false)
            parent.onPlace(a.placeId)
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if overlay === fog { return fogRenderer }
            if overlay === lines { return linesRenderer }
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

    override func layoutSubviews() {
        // Found by name, as MapKit has no way to size them: under another name they stay as Apple draws them.
        let credits = subviews.filter { v in ["Logo", "Attribution"].contains { String(describing: type(of: v)).contains($0) } }
        for v in credits { v.transform = .identity }   // MapKit places them unscaled
        super.layoutSubviews()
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


/// Test only: which switches the map has for its names, and what each does.
@MainActor enum LabelProbe {
    static var log = ""
    static func write(_ s: String) {
        log += s + "\n"
        let n = UserDefaults.standard.integer(forKey: "probeRun")
        try? log.write(to: URL.documentsDirectory.appending(path: "labels\(n).txt"), atomically: true, encoding: .utf8)
    }
    static func methods(_ c: AnyClass) -> [(name: String, types: String, method: Method)] {
        var n: UInt32 = 0
        guard let list = class_copyMethodList(c, &n) else { return [] }
        defer { free(list) }
        return (0..<Int(n)).map { (NSStringFromSelector(method_getName(list[$0])), method_getTypeEncoding(list[$0]).map { String(cString: $0) } ?? "", list[$0]) }
    }
    static func run(_ map: MKMapView) {
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: "probeRun") + 1, forKey: "probeRun")
        var objects: [NSObject] = [], seen = Set<ObjectIdentifier>()
        func take(_ o: NSObject?) { if let o, seen.insert(ObjectIdentifier(o)).inserted { objects.append(o) } }
        func layers(_ l: CALayer) { take(l); for s in l.sublayers ?? [] { layers(s) } }
        func views(_ v: UIView) { take(v); for s in v.subviews { views(s) } }
        views(map); layers(map.layer)
        take(map.preferredConfiguration)
        for name in ["_mapLayer", "mapLayer", "_basicMapView", "vkMapView"] {
            for o in objects where o.responds(to: Selector((name))) { take(o.perform(Selector((name)))?.takeUnretainedValue() as? NSObject) }
        }
        var tries: [(object: NSObject, name: String, imp: IMP)] = [], had = Set<String>()
        for o in objects {
            var c: AnyClass? = object_getClass(o)
            while let k = c, k != NSObject.self, k != UIView.self, k != CALayer.self {
                for m in methods(k) where m.name.lowercased().contains("label") {
                    let line = "\(NSStringFromClass(k)) \(m.name) \(m.types)"
                    guard had.insert(line).inserted else { continue }
                    write("ON THE MAP \(line)")
                    let low = m.name.lowercased()
                    if low.hasPrefix("set") || low.hasPrefix("_set"), m.name.filter({ $0 == ":" }).count == 1, m.types.hasSuffix("B16") || m.types.hasSuffix("c16") {
                        tries.append((o, m.name, method_getImplementation(m.method)))
                    }
                }
                c = class_getSuperclass(k)
            }
        }
        var images: UInt32 = 0
        let list = objc_copyImageNames(&images)
        for i in 0..<Int(images) {
            let path = String(cString: list[i])
            guard path.hasSuffix("/VectorKit") || path.hasSuffix("/MapKit") else { continue }
            var n: UInt32 = 0
            guard let names = objc_copyClassNamesForImage(list[i], &n) else { continue }
            for j in 0..<Int(n) {
                guard let c = objc_getClass(names[j]) as? AnyClass else { continue }
                for m in methods(c) where m.name.lowercased().contains("label") && m.name.lowercased().contains("set") { write("EXISTS \(String(cString: names[j])) \(m.name) \(m.types)") }
            }
        }
        let sign = UILabel(frame: CGRect(x: 10, y: 300, width: 380, height: 60))
        sign.backgroundColor = .yellow; sign.textColor = .black; sign.numberOfLines = 0; sign.font = .boldSystemFont(ofSize: 14)
        map.addSubview(sign)
        sign.text = "as it is"
        let all = tries
        write("TRIES \(all.count)")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(20))
            typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
            typealias Get = @convention(c) (AnyObject, Selector) -> Bool
            while true {
                let i = UserDefaults.standard.integer(forKey: "probeNext")
                guard i < all.count else { sign.text = "done"; write("DONE"); return }
                UserDefaults.standard.set(i + 1, forKey: "probeNext")
                let t = all[i]
                let bare = String(t.name.drop { $0 == "_" }.dropFirst(3).dropLast())
                let small = bare.prefix(1).lowercased() + String(bare.dropFirst())
                let getters: [String] = [small, "is" + bare, "_" + small]
                var old = false
                for g in getters where t.object.responds(to: Selector((g))) {
                    let s = Selector((g))
                    old = unsafeBitCast(t.object.method(for: s), to: Get.self)(t.object, s)
                    break
                }
                write("TRY \(i) \(type(of: t.object)) \(t.name) was \(old)")
                sign.text = "\(i) \(t.name) \(!old)"
                unsafeBitCast(t.imp, to: Set.self)(t.object, Selector((t.name)), !old)
                try? await Task.sleep(for: .seconds(9))
                unsafeBitCast(t.imp, to: Set.self)(t.object, Selector((t.name)), old)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
