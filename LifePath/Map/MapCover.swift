import Core
import MapKit

/// A view over the map and under its pins and names, for what covers all of it. The map draws its own shapes per square, and a see-through
/// one as wide as the world came slowly on the phone (owner, 27 Dec); a view only has to be moved along.
class MapCover: UIView {
    /// How the map lies on the screen: turns and sizes a layer that is drawn in map points from `origin`, `unit` of them per point.
    struct Pose {
        let scale: Double   // map points per screen point
        private let dx, dy: Double, middle: CGPoint, at: MKMapPoint

        @MainActor init?(_ map: MKMapView, in view: UIView) {
            let c = CGPoint(x: map.bounds.midX, y: map.bounds.midY)
            let p = MKMapPoint(map.convert(c, toCoordinateFrom: map)), q = MKMapPoint(map.convert(CGPoint(x: c.x + 100, y: c.y), toCoordinateFrom: map))
            dx = (q.x - p.x) / 100; dy = (q.y - p.y) / 100
            scale = hypot(dx, dy); at = p; middle = map.convert(c, to: view)
            guard scale > 0, scale.isFinite else { return nil }
        }

        func place(_ layer: CALayer, origin o: MKMapPoint, unit: Double) {
            let k = 1 / (scale * scale), x = o.x - at.x, y = o.y - at.y
            layer.setAffineTransform(CGAffineTransform(a: k * dx * unit, b: -k * dy * unit, c: k * dy * unit, d: k * dx * unit, tx: 0, ty: 0))
            layer.position = CGPoint(x: middle.x + k * (dx * x + dy * y), y: middle.y + k * (dx * y - dy * x))
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false; accessibilityElementsHidden = true; clipsToBounds = true
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Test only.
    static func note(_ s: String) {
        let u = URL.documentsDirectory.appending(path: "cover.txt"), old = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
        try? (old + "\(Int(CACurrentMediaTime() * 1000)) \(s)\n").write(to: u, atomically: true, encoding: .utf8)
    }
    private var under = false   // under the pins; a map that has just been made has no place for those yet

    func attach(to map: MKMapView) {
        guard !under || superview == nil else { return }
        func pins(_ v: UIView) -> UIView? {   // found by name, as MapKit has no way to ask
            for s in v.subviews { if String(describing: type(of: s)).contains("AnnotationContainer") { return s }; if let f = pins(s) { return f } }
            return nil
        }
        let p = pins(map)
        guard p != nil || superview == nil else { return }
        under = p != nil
        func tree(_ v: UIView, _ d: Int) -> String { d > 5 ? "" : String(repeating: " ", count: d) + "\(type(of: v)) \(v.frame)\n" + v.subviews.map { tree($0, d + 1) }.joined() }
        Self.note("under pins: \(under)\n" + tree(map, 0))
        if let p, let around = p.superview { around.insertSubview(self, belowSubview: p) } else { map.insertSubview(self, at: min(1, map.subviews.count)) }
        frame = map.convert(map.bounds, to: superview)
    }

    /// Without the little animation a layer adds to every change by itself.
    static func still(_ change: () -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true); change(); CATransaction.commit()
    }
}

/// The fog: one picture of the screen and well around it, with plain fog beyond, made anew before the map gets to its edge.
final class FogCover: MapCover {
    private struct Picture { let layer: CALayer, box: MKMapRect, pixel: Double, round: Int, known: Int }

    private weak var map: MKMapView?
    private var near: (content: Task<FogContent, Never>, box: MKMapRect)?, far: Task<FogContent, Never>?
    private var pictures: [Picture] = [], making: Task<Void, Never>?, round = 0   // the last picture counts; those before it are leaving

    /// `changed`: other trips or another look; the old picture stays until the new one is there.
    func set(_ data: MapData, dark: Bool, changed: Bool, on map: MKMapView) {
        self.map = map
        let fog = data.fog, fills = data.fogFills, all = data.far?.fog
        near = (Task.detached(priority: .userInitiated) { FogContent(fog, fills: fills, dark: dark) }, data.rect)
        far = all.map { all in Task.detached(priority: .userInitiated) { FogContent(all, dark: dark) } }
        if changed { round += 1; making?.cancel(); making = nil }
        moved()
    }

    func clear() {
        guard superview != nil else { return }
        making?.cancel(); making = nil; near = nil; far = nil; round += 1
        for p in pictures { p.layer.removeFromSuperlayer() }
        pictures = []; removeFromSuperview()
    }

    /// For every step of a moving map.
    func moved() {
        guard let map, near != nil, map.bounds.width > 0 else { return }
        attach(to: map)
        guard let pose = Pose(map, in: self) else { return }
        Self.still { for p in pictures { pose.place(p.layer, origin: p.box.origin, unit: p.pixel) } }
        make(map.visibleMapRect, pose.scale)
    }

    private func make(_ view: MKMapRect, _ scale: Double) {
        guard making == nil, let near else { return }
        func around(_ part: Double) -> MKMapRect { view.insetBy(dx: -part * view.width, dy: -part * view.height).intersection(.world) }
        let pixel = Swift.max(FogContent.finest, scale / 1.5), box = around(0.5), mine = round
        let known = near.box.contains(box) ? 2 : far != nil ? 1 : 0   // all trips in the box in detail, all of them, or those near the screen
        if let p = pictures.last, p.round == round, p.known >= known, p.box.contains(around(0.2)), (0.6...1.7).contains(p.pixel / pixel) { return }
        let sources = [near.content] + (known == 1 ? [far].compactMap { $0 } : [])
        making = Task {
            var ready: [FogContent] = []
            for s in sources { ready.append(await s.value) }
            let contents = ready
            let t0 = CACurrentMediaTime()
            let work = Task.detached(priority: .userInitiated) { FogContent.picture(contents, box, pixel: pixel) }
            let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, mine == round else { return }
            making = nil
            Self.note("picture \(Int((CACurrentMediaTime() - t0) * 1000)) ms, \(found?.width ?? 0) x \(found?.height ?? 0), pixel \(Int(pixel)), known \(known)")
            guard let found, let image = found.image else { return }
            show(image, found.colour, box, pixel, known)
            moved()
        }
    }

    private func show(_ image: CGImage, _ colour: CGColor, _ box: MKMapRect, _ pixel: Double, _ known: Int) {
        let layer = CALayer(), w = CGFloat(image.width), h = CGFloat(image.height), out = 64 * Swift.max(w, h)
        layer.anchorPoint = .zero; layer.bounds = CGRect(x: 0, y: 0, width: box.width / pixel, height: box.height / pixel)
        layer.contents = image
        // Plain fog beyond the picture, laid a pixel over its edge so that no line shows between them.
        for r in [CGRect(x: -out, y: -out, width: w + 2 * out, height: out + 1), CGRect(x: -out, y: h - 1, width: w + 2 * out, height: out),
                  CGRect(x: -out, y: 0, width: out + 1, height: h), CGRect(x: w - 1, y: 0, width: out, height: h)] {
            let side = CALayer()
            side.frame = r; side.backgroundColor = colour
            layer.addSublayer(side)
        }
        let old = pictures, fade = old.last.map { $0.round != round } ?? false   // only other fog fades in; the same fog around another spot is just there
        Self.still {
            self.layer.addSublayer(layer)
            if fade { for p in old { p.layer.opacity = 0 } } else { for p in old { p.layer.removeFromSuperlayer() } }
        }
        pictures = (fade ? old : []) + [Picture(layer: layer, box: box, pixel: pixel, round: round, known: known)]
        if old.isEmpty { alpha = 0; UIView.animate(withDuration: 0.2) { self.alpha = FogContent.opacity } }
        guard fade else { return }
        // The view as a whole is see-through, its layers are not: with the new one in first and the old one out after, no spot ever thins.
        let come = CABasicAnimation(keyPath: "opacity"), go = CABasicAnimation(keyPath: "opacity")
        come.fromValue = 0; come.duration = 0.2
        go.fromValue = 1; go.toValue = 0; go.duration = 0.2; go.beginTime = CACurrentMediaTime() + 0.2; go.fillMode = .backwards
        layer.add(come, forKey: "come")
        for p in old where p.layer.animation(forKey: "go") == nil { p.layer.add(go, forKey: "go") }
        Task {
            try? await Task.sleep(for: .seconds(0.45))
            for p in old { p.layer.removeFromSuperlayer() }
            pictures.removeAll { p in old.contains { $0.layer === p.layer } }
        }
    }
}
