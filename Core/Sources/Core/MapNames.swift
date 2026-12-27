import Foundation

/// Where LifePath's own names go on the map: never over each other, streets along their street. In screen points, y down.
public enum MapNames {
    public typealias Point = (x: Double, y: Double)

    public struct Spot: Sendable, Equatable {
        public var x, y: Double          // the middle of the name
        public var angle: Double         // radians, clockwise on screen, never upside down
        public var variant: Int          // which way round the name is drawn there, up to the caller
        public init(x: Double, y: Double, angle: Double = 0, variant: Int = 0) { self.x = x; self.y = y; self.angle = angle; self.variant = variant }
    }

    public struct Name: Sendable {
        public var width, height, gap: Double   // gap: kept free around it
        public var spots: [Spot]                // best first
        public var again: Double                // how far apart the same name may stand twice; infinity: once
        public var held: [Spot]                 // where it stands now: it stays there until something touches it
        public var main: Bool                   // a main road: may stand closer to others, and another name steps aside for it
        public init(width: Double, height: Double, gap: Double, spots: [Spot], again: Double = .infinity, held: [Spot] = [], main: Bool = false) {
            self.width = width; self.height = height; self.gap = gap; self.spots = spots; self.again = again; self.held = held; self.main = main
        }
    }

    /// The names that fit, the most important first in `names`; `taken`: what already stands on the map. At most `most` in all.
    /// Names already on the map come first and never move aside for a new one; then every name gets its first spot before any stands twice.
    /// `onlyHeld`: nothing new, for a map that is being zoomed.
    public static func placed(_ names: [Name], taken: [Name] = [], most: Int = 250, onlyHeld: Bool = false) -> [(name: Int, spot: Spot)] {
        var boxes = taken.flatMap { n in n.spots.map { Box($0, n.width, n.height) } }, out: [(name: Int, spot: Spot)] = []
        var own = [[Spot]](repeating: [], count: names.count)
        for (i, n) in names.enumerated() {
            for s in n.held where out.count < most {
                // Closer to its double and to others than a new name may come, so a small zoom takes nothing away.
                if own[i].contains(where: { hypot($0.x - s.x, $0.y - s.y) < n.again / 2 }) { continue }
                let b = Box(s, n.width, n.height)
                if boxes.contains(where: { $0.touches(b) }) { continue }
                boxes.append(b); own[i].append(s); out.append((i, s))
            }
        }
        if onlyHeld { return out }
        let first = boxes.count - out.count   // box `first + k` belongs to `out[k]`
        /// Room for a main road that found none: the one name in its way goes to another of its own spots.
        func aside(_ i: Int) -> Spot? {
            let n = names[i]
            for s in n.spots.prefix(40) {
                let grown = Box(s, n.width + 2 * n.gap, n.height + 2 * n.gap), hit = boxes.indices.filter { boxes[$0].touches(grown) }
                guard hit.count == 1, hit[0] >= first else { continue }
                let k = hit[0] - first, j = out[k].name, m = names[j]
                guard let t = m.spots.prefix(40).first(where: { t in
                    let b = Box(t, m.width + 2 * m.gap, m.height + 2 * m.gap)
                    return !b.touches(Box(s, n.width, n.height)) && !boxes.indices.contains { $0 != hit[0] && boxes[$0].touches(b) }
                }) else { continue }
                boxes[hit[0]] = Box(t, m.width, m.height)
                own[j] = own[j].map { $0 == out[k].spot ? t : $0 }
                out[k].spot = t
                return s
            }
            return nil
        }
        for twice in [false, true] {
            for (i, n) in names.enumerated() where twice ? n.again < .infinity && !own[i].isEmpty : own[i].isEmpty {
                for (s, gap) in n.spots.map({ ($0, n.gap) }) + (n.main && !twice ? n.spots.map { ($0, 1) } : []) {
                    if out.count >= most { return out }
                    if own[i].contains(where: { hypot($0.x - s.x, $0.y - s.y) < n.again }) { continue }
                    let grown = Box(s, n.width + 2 * gap, n.height + 2 * gap)
                    if boxes.contains(where: { $0.touches(grown) }) { continue }
                    boxes.append(Box(s, n.width, n.height)); own[i].append(s); out.append((i, s))
                    if !twice { break }
                }
                if !twice, n.main, own[i].isEmpty, out.count < most, let s = aside(i) {
                    boxes.append(Box(s, n.width, n.height)); own[i].append(s); out.append((i, s))
                }
            }
        }
        return out
    }

    /// Spots for a name `width` long where the line is straight enough to carry it: near `kept` first (where it stood before), then from the middle out.
    public static func along(_ line: [Point], width: Double, kept: [Point] = [], bend: Double = 3, step: Double? = nil) -> [Spot] {
        guard line.count > 1, width > 0 else { return [] }
        var at = [0.0]
        for (a, b) in zip(line, line.dropFirst()) { at.append(at[at.count - 1] + hypot(b.x - a.x, b.y - a.y)) }
        let length = at[at.count - 1], room = length - width
        guard room >= 0 else { return [] }
        func point(_ s: Double) -> Point {
            let i = min(max(1, at.firstIndex { $0 >= s } ?? line.count - 1), line.count - 1), d = at[i] - at[i - 1]
            let f = d > 0 ? (s - at[i - 1]) / d : 0
            return (line[i - 1].x + (line[i].x - line[i - 1].x) * f, line[i - 1].y + (line[i].y - line[i - 1].y) * f)
        }
        func spot(_ s: Double) -> Spot? {
            let a = point(s), b = point(s + width), chord = hypot(b.x - a.x, b.y - a.y)
            guard chord > width * 0.95 else { return nil }
            for i in line.indices where at[i] > s && at[i] < s + width {
                if abs((b.x - a.x) * (line[i].y - a.y) - (b.y - a.y) * (line[i].x - a.x)) / chord > bend { return nil }
            }
            return Spot(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, angle: upright(atan2(b.y - a.y, b.x - a.x)))
        }
        var starts: [Double] = []
        for k in kept {
            var best = (d: 30.0, s: -1.0)   // farther than 30 points off it is another street of the same name
            for i in 1..<line.count {
                let a = line[i - 1], b = line[i], dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
                let f = l > 0 ? max(0, min(1, ((k.x - a.x) * dx + (k.y - a.y) * dy) / l)) : 0
                let d = hypot(a.x + dx * f - k.x, a.y + dy * f - k.y)
                if d < best.d { best = (d, at[i - 1] + (at[i] - at[i - 1]) * f) }
            }
            if best.s >= 0 { starts.append(max(0, min(room, best.s - width / 2))) }
        }
        let step = step ?? max(20, width / 2), middle = room / 2, n = min(100, Int(middle / step))   // 100: a motorway through the whole view
        starts.append(middle)
        if n > 0 { for i in 1...n { starts += [middle - Double(i) * step, middle + Double(i) * step] } }
        return starts.compactMap(spot)
    }

    /// The same direction, readable from left to right.
    public static func upright(_ angle: Double) -> Double {
        var a = angle.truncatingRemainder(dividingBy: .pi)
        if a > .pi / 2 { a -= .pi } else if a <= -.pi / 2 { a += .pi }
        return a
    }

    /// Pieces of one street joined where they share an end and go on about straight, so a name fits on more than one block.
    public static func joined(_ pieces: [(first: Int64, last: Int64, line: [Point])]) -> [[Point]] {
        var ends: [Int64: [Int]] = [:]
        for (i, p) in pieces.enumerated() { ends[p.first, default: []].append(i); ends[p.last, default: []].append(i) }
        var used = Set<Int>(), out: [[Point]] = []
        for i in pieces.indices where used.insert(i).inserted {
            var line = pieces[i].line, tail = pieces[i].last
            func grow() {
                while let end = line.last, let before = line.last(where: { $0.x != end.x || $0.y != end.y }) {
                    // Of the ways on from here the straightest: a street with two carriageways or side arms never turns back on itself.
                    let on = (ends[tail] ?? []).filter { !used.contains($0) }.map { (j: Int) -> (j: Int, turn: Double) in
                        let l = pieces[j].first == tail ? pieces[j].line : pieces[j].line.reversed()
                        guard let next = l.first(where: { $0.x != end.x || $0.y != end.y }) else { return (j, 0) }
                        return (j, abs(remainder(atan2(next.y - end.y, next.x - end.x) - atan2(end.y - before.y, end.x - before.x), 2 * .pi)))
                    }
                    guard let best = on.min(by: { $0.turn < $1.turn }), best.turn < .pi / 4 else { break }
                    let j = best.j
                    used.insert(j)
                    let p = pieces[j], forward = p.first == tail
                    line += (forward ? p.line : p.line.reversed()).dropFirst()
                    tail = forward ? p.last : p.first
                }
            }
            grow()
            line.reverse(); tail = pieces[i].first
            grow()
            out.append(line)
        }
        return out
    }

    /// Lines of at most `most` letters where the words allow.
    public static func wrapped(_ text: String, most: Int) -> [String] {
        var out: [String] = []
        for w in text.split(separator: " ") {
            if let l = out.last, l.count + 1 + w.count <= most { out[out.count - 1] = l + " " + w } else { out.append(String(w)) }
        }
        return out
    }

    private struct Box {
        let x, y, c, s, w, h, reach: Double
        init(_ p: Spot, _ width: Double, _ height: Double) {
            x = p.x; y = p.y; c = cos(p.angle); s = sin(p.angle); w = width / 2; h = height / 2; reach = hypot(w, h)
        }

        /// Turned boxes overlap unless one of their four directions separates them.
        func touches(_ b: Box) -> Bool {
            let dx = b.x - x, dy = b.y - y
            if hypot(dx, dy) >= reach + b.reach { return false }
            for (ux, uy) in [(c, s), (-s, c), (b.c, b.s), (-b.s, b.c)] {
                func half(_ q: Box) -> Double { q.w * abs(q.c * ux + q.s * uy) + q.h * abs(q.c * uy - q.s * ux) }
                if abs(dx * ux + dy * uy) >= half(self) + half(b) { return false }
            }
            return true
        }
    }
}

/// How many trips ran along each bit of the map, whatever street they were matched to. In map points.
public struct MapPasses: Sendable {
    private let cell: Double
    private var counts: [Int64: Int] = [:]
    private var coarse = Set<Int64>()
    /// `cell`: about 9 m in the Netherlands, 14 m at the equator.
    public init(cell: Double = 96) { self.cell = cell }

    private func key(_ i: Int, _ j: Int, _ way: Int) -> Int64 { (Int64(i) << 33 | Int64(j)) << 2 | Int64(way) }
    private func index(_ v: Double) -> Int { Int((v / cell).rounded(.down)) + 1 << 24 }
    /// One of four directions, both ways the same.
    private func way(_ angle: Double) -> Int { ((Int((angle / (.pi / 4)).rounded()) % 4) + 4) % 4 }

    /// One trip in one or more parts: it counts once wherever it goes up and down, and also one cell to the side, so trips a few metres apart add up.
    public mutating func add(_ parts: [[MapNames.Point]], where inside: (MapNames.Point) -> Bool = { _ in true }) {
        var seen = Set<Int64>(), own = Set<Int64>()
        for (a, b) in parts.flatMap({ zip($0, $0.dropFirst()) }) {
            let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / cell * 1.5)), w = way(atan2(b.y - a.y, b.x - a.x))
            for k in 0...n {
                let f = Double(k) / Double(n), p = (x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
                guard inside(p) else { continue }
                let i = index(p.x), j = index(p.y)
                if !own.insert(key(i, j, w)).inserted { continue }
                for u in -1...1 { for v in -1...1 { seen.insert(key(i + u, j + v, w)) } }
            }
        }
        for s in seen { counts[s, default: 0] += 1; coarse.insert(big(Int(s >> 35), Int(s >> 2 & 0x1_FFFF_FFFF))) }
    }
    private func big(_ i: Int, _ j: Int) -> Int64 { Int64(i >> 4) << 32 | Int64(j >> 4) }

    /// Whether any trip came near: a quick no for most streets.
    public func near(_ line: [MapNames.Point]) -> Bool {
        !coarse.isEmpty && line.contains { p in
            let i = index(p.x), j = index(p.y)
            return (-1...1).contains { u in (-1...1).contains { coarse.contains(big(i + u * 8, j + $0 * 8)) } }
        }
    }

    /// Trips along the stretch from `a` to `b`: what at least 70% of it has, so a crossing trip does not count.
    public func along(_ a: MapNames.Point, _ b: MapNames.Point) -> Int {
        let angle = atan2(b.y - a.y, b.x - a.x) / (.pi / 4), n = min(24, max(3, Int(hypot(b.x - a.x, b.y - a.y) / cell)))
        let ways = [way(angle * .pi / 4), way((angle.rounded() + (angle > angle.rounded() ? 1 : -1)) * .pi / 4)]
        let found = (0..<n).map { k -> Int in
            let f = (Double(k) + 0.5) / Double(n), i = index(a.x + (b.x - a.x) * f), j = index(a.y + (b.y - a.y) * f)
            return ways.map { counts[key(i, j, $0)] ?? 0 }.max()!
        }.sorted()
        return found[n * 3 / 10]
    }
}

/// A named area without its shape.
public struct AreaName: Sendable {
    public var id: Int64, level: Int, name: String
    public var minLat, maxLat, minLon, maxLon: Double
    public init(id: Int64, level: Int, name: String, minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) {
        self.id = id; self.level = level; self.name = name; self.minLat = minLat; self.maxLat = maxLat; self.minLon = minLon; self.maxLon = maxLon
    }
}
