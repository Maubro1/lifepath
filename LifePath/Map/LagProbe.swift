import MapKit

/// Test only: five squares on one meridian, each moved in another way, while the map swings; filmed to see which ones keep up.
@MainActor final class LagProbe {
    final class Mark: MapCover {
        let box = CALayer(); var at = MKMapPoint(), unit = 1.0
        func set(_ c: UIColor, _ p: MKMapPoint, _ u: Double, on map: MKMapView) {
            at = p; unit = u; box.anchorPoint = .zero; box.bounds = CGRect(x: 0, y: 0, width: 24, height: 24); box.backgroundColor = c.cgColor
            attach(to: map); layer.addSublayer(box); moved(map)
        }
        func moved(_ map: MKMapView) { guard let pose = Pose(map, in: self) else { return }; Self.still { pose.place(box, origin: at, unit: unit) } }
    }
    final class HookLayer: CALayer {
        var hook: (() -> Void)?
        override var position: CGPoint { didSet { hook?() } }
    }
    final class HookView: MKAnnotationView { override class var layerClass: AnyClass { HookLayer.self } }
    final class Spot: MKPointAnnotation {}

    static var shared: LagProbe?
    let byDelegate = Mark(), byLink = Mark(), byHook = Mark(), spot = Spot()
    var overlay: MKPolygon?, shade: MKPolygon?, link: CADisplayLink?, hooks = 0, calls = 0
    weak var map: MKMapView?
    let c0: CLLocationCoordinate2D, unit: Double, middle: MKMapPoint
    var swing: CFTimeInterval?

    init(_ map: MKMapView) {
        self.map = map; c0 = map.centerCoordinate; middle = MKMapPoint(c0); unit = map.visibleMapRect.width / map.bounds.width
        func p(_ y: Double) -> MKMapPoint { MKMapPoint(x: middle.x - 12 * unit, y: middle.y + y * unit) }
        let o = p(-150), s = 24 * unit
        let ring = [MKMapPoint(x: o.x, y: o.y), MKMapPoint(x: o.x + s, y: o.y), MKMapPoint(x: o.x + s, y: o.y + s), MKMapPoint(x: o.x, y: o.y + s)]
        overlay = MKPolygon(points: ring, count: 4)
        byDelegate.set(.green, p(-100), unit, on: map); byLink.set(.blue, p(-50), unit, on: map); byHook.set(.magenta, p(0), unit, on: map)
        let q = p(62); spot.coordinate = MKMapPoint(x: q.x + 12 * unit, y: q.y).coordinate
        Self.shared = self
        map.addOverlay(overlay!, level: .aboveLabels); map.addAnnotation(spot)
        link = CADisplayLink(target: self, selector: #selector(tick)); link!.add(to: .main, forMode: .common)
        Task { await run() }
    }
    @objc func tick() {
        guard let map else { return }
        if let t = swing {   // by hand, as a finger does
            let x = 130 * sin((CACurrentMediaTime() - t) * 2 * .pi / 1.6)
            map.setCenter(MKMapPoint(x: middle.x + x * unit, y: middle.y).coordinate, animated: false)
        }
        byLink.moved(map)
    }
    func run() async {
        guard let map else { return }
        try? await Task.sleep(for: .seconds(6))
        swing = CACurrentMediaTime(); try? await Task.sleep(for: .seconds(8)); swing = nil
        map.setCenter(c0, animated: false); try? await Task.sleep(for: .seconds(1))
        for x in [130.0, -130, 130, -130, 0] {   // by the map's own animation
            map.setCenter(MKMapPoint(x: middle.x + x * unit, y: middle.y).coordinate, animated: true); try? await Task.sleep(for: .seconds(1.2))
        }
        // The dark around a lit place as the map's own shape: does it come at once?
        let v = map.visibleMapRect, b = v.insetBy(dx: -1.5 * v.width, dy: -1.5 * v.height), h = v.insetBy(dx: 0.3 * v.width, dy: 0.35 * v.height)
        func poly(_ r: MKMapRect, _ i: [MKPolygon]? = nil) -> MKPolygon {
            MKPolygon(points: [MKMapPoint(x: r.minX, y: r.minY), MKMapPoint(x: r.maxX, y: r.minY), MKMapPoint(x: r.maxX, y: r.maxY), MKMapPoint(x: r.minX, y: r.maxY)], count: 4, interiorPolygons: i)
        }
        shade = poly(b, [poly(h)]); map.addOverlay(shade!, level: .aboveLabels)
        try? await Task.sleep(for: .seconds(2))
        swing = CACurrentMediaTime(); try? await Task.sleep(for: .seconds(3.2)); swing = nil
        print("hooks", hooks, "calls", calls)
    }
}
