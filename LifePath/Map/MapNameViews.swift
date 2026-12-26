import Core
import MapKit

/// How LifePath's own names look: one calm style with a soft edge that keeps them readable on a photo, a paper map and your lines.
enum NameLook {
    enum Ground { case photo, paper, night }

    static let dot = 4.0             // from the edge of a sight's name to the middle of its dot
    private static let halo = 5.0    // room around the letters for the soft edge
    nonisolated(unsafe) private static let sizes = NSCache<NSString, NSValue>()   // thread-safe by itself
    @MainActor private static let images = NSCache<NSString, UIImage>()

    private static func font(_ k: MapName.Kind) -> UIFont {
        let f: UIFont = switch k {
        case .area: .systemFont(ofSize: 10.5, weight: .semibold)
        case .street: .systemFont(ofSize: 10.5, weight: .medium)
        case .sight: .systemFont(ofSize: 12, weight: .semibold)
        }
        return UIFontMetrics(forTextStyle: .caption1).scaledFont(for: f, maximumPointSize: f.pointSize * 1.6)
    }

    private static func words(_ text: String, _ k: MapName.Kind, left: Bool = false, colour: UIColor = .white) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.alignment = k == .sight ? (left ? .right : .left) : .center
        p.lineHeightMultiple = 0.95
        let shown = switch k {
        case .area: MapNames.wrapped(text, most: 17).joined(separator: "\n").localizedUppercase
        case .street: text
        case .sight: MapNames.wrapped(text, most: 18).joined(separator: "\n")
        }
        return NSAttributedString(string: shown, attributes: [.font: font(k), .foregroundColor: colour, .paragraphStyle: p, .kern: k == .area ? 1.1 : 0])
    }

    /// The name with its dot, without the soft edge.
    static func size(_ text: String, _ k: MapName.Kind) -> CGSize {
        let key = "\(k) \(UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 100)) \(text)" as NSString
        if let s = sizes.object(forKey: key) { return s.cgSizeValue }
        let s = words(text, k).size(), out = CGSize(width: ceil(s.width) + (k == .sight ? 2 * dot + 4 : 0), height: ceil(s.height))
        sizes.setObject(NSValue(cgSize: out), forKey: key)
        return out
    }

    @MainActor static func image(_ text: String, _ k: MapName.Kind, left: Bool = false, on ground: Ground) -> UIImage {
        let size = size(text, k), key = "\(k) \(left) \(ground) \(size.height) \(text)" as NSString
        if let i = images.object(forKey: key) { return i }
        let ink = ground == .paper ? UIColor(rgb: Palette.text.light) : ground == .night ? UIColor(rgb: Palette.text.dark) : .white
        let edge = ground == .paper ? UIColor(rgb: Palette.page.light) : UIColor(rgb: Palette.page.dark)
        let whole = CGSize(width: size.width + 2 * halo, height: size.height + 2 * halo)
        let image = UIGraphicsImageRenderer(size: whole).image { c in
            let g = c.cgContext, text = words(text, k, left: left, colour: k == .area ? ink.withAlphaComponent(0.92) : ink)
            let room = k == .sight ? 2 * dot + 4 : 0
            let box = CGRect(x: halo + (left ? 0 : room), y: halo, width: size.width - room, height: size.height)
            func draw() {
                text.draw(with: box, options: .usesLineFragmentOrigin, context: nil)
                guard k == .sight else { return }
                g.setFillColor(ink.cgColor)
                g.fillEllipse(in: CGRect(x: (left ? whole.width - halo - dot : halo + dot) - 3, y: whole.height / 2 - 3, width: 6, height: 6))
            }
            // The edge is a shadow laid down a few times: close to the letters, soft further out, without the spikes of an outline.
            g.setShadow(offset: .zero, blur: 2.5, color: edge.cgColor)
            for _ in 0..<4 { draw() }
            g.setShadow(offset: .zero, blur: 0, color: nil)
            draw()
        }
        images.setObject(image, forKey: key)
        return image
    }
}

/// A name on the map. It moves with its spot instead of blinking when the map finds a better one.
final class NameAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var name: MapName
    init(_ n: MapName) { name = n; coordinate = MKMapPoint(x: n.x, y: n.y).coordinate }
}

final class NameMarkerView: MKAnnotationView {
    private let picture = UIImageView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        displayPriority = .required   // `MapNames` already kept them apart
        zPriority = .min              // under your places and the location dot
        isEnabled = false
        isUserInteractionEnabled = false
        addSubview(picture)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ n: MapName, on ground: NameLook.Ground, heading: Double) {
        let image = NameLook.image(n.text, n.kind, left: n.left, on: ground)
        picture.transform = .identity
        picture.image = image
        bounds = CGRect(origin: .zero, size: image.size)
        picture.frame = bounds
        let side = NameLook.size(n.text, n.kind).width / 2 - NameLook.dot
        centerOffset = n.kind == .sight ? CGPoint(x: n.left ? -side : side, y: 0) : .zero   // the dot sits on the sight
        isAccessibilityElement = n.kind != .street   // hundreds of streets would bury the rest
        accessibilityLabel = n.text
        turn(n, heading: heading)
    }

    func turn(_ n: MapName, heading: Double) {
        guard n.kind == .street else { return }
        picture.transform = CGAffineTransform(rotationAngle: MapNames.upright(n.angle - heading))
    }
}
