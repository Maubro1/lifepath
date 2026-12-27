/// The outline of a soft grey picture as closed rings, so a map can draw it sharp at any size.
public enum Contours {
    public typealias Point = (x: Double, y: Double)
    public typealias Shape = (outer: [Point], holes: [[Point]])

    /// The shapes brighter than `cut` in `field`, `width` x `height` pixels; positions are pixel middles, between which brightness runs on evenly.
    /// `within`: how far a straight piece may lie from the outline. Shapes and holes under `least` square pixels are left out.
    public static func shapes(_ field: UnsafeBufferPointer<UInt8>, width w: Int, height h: Int, cut: Double, within: Double, least: Double) -> [Shape] {
        // Every pixel border the outline crosses is one point with one next: 2 * pixel for the border to the right of it, + 1 for the one below.
        var next: [Int: (to: Int, at: Point)] = [:]
        let level = UInt8(max(0, min(254, cut.rounded(.down)))), cut = max(cut, Double(level) + 0.01)
        func at(_ x: Int, _ y: Int) -> UInt8 { x == 0 || y == 0 || x == w - 1 || y == h - 1 ? 0 : field[y * w + x] }   // closed at the picture's edge
        for y in 0..<max(0, h - 1) {
            var a = at(0, y), d = at(0, y + 1)
            for x in 0..<max(0, w - 1) {
                let b = at(x + 1, y), c = at(x + 1, y + 1)
                defer { a = b; d = c }
                let kind = (a > level ? 1 : 0) | (b > level ? 2 : 0) | (c > level ? 4 : 0) | (d > level ? 8 : 0)
                if kind == 0 || kind == 15 { continue }
                func part(_ p: UInt8, _ q: UInt8) -> Double { (cut - Double(p)) / (Double(q) - Double(p)) }
                let i = y * w + x
                func add(_ from: Int, _ to: Int) {   // 0 top, 1 right, 2 bottom, 3 left
                    func key(_ s: Int) -> Int { s == 0 ? 2 * i : s == 1 ? 2 * (i + 1) + 1 : s == 2 ? 2 * (i + w) : 2 * i + 1 }
                    let p: Point = switch from {
                    case 0: (Double(x) + part(a, b), Double(y))
                    case 1: (Double(x + 1), Double(y) + part(b, c))
                    case 2: (Double(x) + part(d, c), Double(y + 1))
                    default: (Double(x), Double(y) + part(a, d))
                    }
                    next[key(from)] = (key(to), p)
                }
                switch kind {
                case 1: add(0, 3)
                case 2: add(1, 0)
                case 3: add(1, 3)
                case 4: add(2, 1)
                case 5: add(0, 3); add(2, 1)
                case 6: add(2, 0)
                case 7: add(2, 3)
                case 8: add(3, 2)
                case 9: add(0, 2)
                case 10: add(1, 0); add(3, 2)
                case 11: add(1, 2)
                case 12: add(3, 1)
                case 13: add(0, 1)
                default: add(3, 0)
                }
            }
        }
        var outers: [(ring: [Point], area: Double, box: (Double, Double, Double, Double), holes: [[Point]])] = [], holes: [[Point]] = []
        for start in Array(next.keys) where next[start] != nil {
            var ring: [Point] = [], k = start
            while let n = next.removeValue(forKey: k) { ring.append(n.at); k = n.to }
            let size = area(ring)
            guard abs(size) >= least else { continue }
            let s = simplified(ring, within: within)
            guard s.count > 2 else { continue }
            if size > 0 {
                let xs = s.map(\.x), ys = s.map(\.y)
                outers.append((s, size, (xs.min()!, ys.min()!, xs.max()!, ys.max()!), []))
            } else { holes.append(s) }
        }
        outers.sort { $0.area < $1.area }
        for hole in holes {   // in the smallest shape around it
            let p = hole[0]
            if let i = outers.firstIndex(where: { p.x > $0.box.0 && p.y > $0.box.1 && p.x < $0.box.2 && p.y < $0.box.3 && contains($0.ring, p) }) { outers[i].holes.append(hole) }
        }
        return outers.map { ($0.ring, $0.holes) }
    }

    /// Everything around what is brighter than `cut`, for a cover with openings: the last shape's ring is the picture's own edge, kept
    /// closed all round, so whoever draws it can put it as far out as they like.
    public static func around(_ field: [UInt8], width w: Int, height h: Int, cut: Double, within: Double, least: Double) -> [Shape] {
        var rest = field
        for i in rest.indices { let x = i % w, y = i / w; rest[i] = x < 3 || y < 3 || x > w - 4 || y > h - 4 ? 255 : 255 - rest[i] }
        return rest.withUnsafeBufferPointer { shapes($0, width: w, height: h, cut: 255 - cut, within: within, least: least) }
    }

    /// Positive for the outside of a shape, negative for a hole, as `shapes` walks them.
    private static func area(_ r: [Point]) -> Double {
        var sum = 0.0
        for i in r.indices { let a = r[i], b = r[i + 1 == r.count ? 0 : i + 1]; sum += a.x * b.y - b.x * a.y }
        return sum / 2
    }

    private static func contains(_ r: [Point], _ p: Point) -> Bool {
        var inside = false
        for i in r.indices {
            let a = r[i], b = r[i + 1 == r.count ? 0 : i + 1]
            if (a.y > p.y) != (b.y > p.y), p.x < a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x) { inside.toggle() }
        }
        return inside
    }

    /// Douglas-Peucker on a ring, held at its first point and the one farthest from it.
    private static func simplified(_ r: [Point], within: Double) -> [Point] {
        guard r.count > 4 else { return r }
        func away(_ i: Int) -> Double { let dx = r[i].x - r[0].x, dy = r[i].y - r[0].y; return dx * dx + dy * dy }
        var far = 0, most = 0.0
        for i in r.indices { let d = away(i); if d > most { most = d; far = i } }
        var keep = [Bool](repeating: false, count: r.count), todo = [(0, far), (far, r.count)]
        keep[0] = true; keep[far] = true
        while let (a, b) = todo.popLast() {
            let p = r[a], q = r[b == r.count ? 0 : b], dx = q.x - p.x, dy = q.y - p.y, l = (dx * dx + dy * dy).squareRoot()
            var worst = within, at = -1
            for i in a + 1..<max(a + 1, b) {
                let ex = r[i].x - p.x, ey = r[i].y - p.y, d = l > 0 ? abs(dx * ey - dy * ex) / l : (ex * ex + ey * ey).squareRoot()
                if d > worst { worst = d; at = i }
            }
            if at > 0 { keep[at] = true; todo.append((a, at)); todo.append((at, b)) }
        }
        return r.indices.filter { keep[$0] }.map { r[$0] }
    }
}
