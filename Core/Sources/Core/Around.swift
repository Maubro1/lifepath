import Foundation

/// The streets around one spot and which of them you have been in: what the Explore page is made of.
/// Streets are cut at their corners into blocks; a block counts as been in when 60% of it lies within 18 m of your trail, so crossing a
/// street at its corner is not having been in it.
public struct Around: Sendable {
    public struct Block: Sendable {
        public var coords: [(lat: Double, lon: Double)]
        public var name: String?
        public var length: Double
        public var been: Bool
        /// Walking distance from the door to its nearer end, in m; nil when it can't be reached on foot.
        public var away: Double?
        var a, b: Int                       // corners
        var counts: Bool, busy: Bool
        var middle: (x: Double, y: Double)
        var cells: [Int64]                  // 30 m squares it runs through, in order
    }
    public struct Side: Sendable, Equatable {
        public var from, width: Double      // degrees, clockwise from north
        public var streets: Double          // m of streets there that are new to you
        public var middle: Double { (from + width / 2).truncatingRemainder(dividingBy: 360) }
    }
    public struct Spot: Sendable {
        public var ring: [(lat: Double, lon: Double)]
        public var lat, lon: Double         // a corner inside
        public var streets: Double
        public var names: [String]
    }
    public struct Walk: Sendable {
        public var coords: [(lat: Double, lon: Double)]
        public var length, new: Double      // m
        public var streets: [(name: String?, length: Double)]   // in walking order
        public var fresh: [(from: Double, to: Double, name: String?)] = []   // the stretches that are new to you, m along the line

        public init(coords: [(lat: Double, lon: Double)], length: Double, new: Double, streets: [(name: String?, length: Double)]) {
            self.coords = coords; self.length = length; self.new = new; self.streets = streets
        }

        /// Blocks in walking order, each with the corner it is entered at.
        init(_ path: [(block: Block, from: Int)], new: Double) {
            coords = []; streets = []; length = 0; self.new = new
            var seen: Set<[Int]> = []
            for (b, from) in path {
                coords += (b.a == from ? b.coords : b.coords.reversed()).dropFirst(coords.isEmpty ? 0 : 1)
                if let l = streets.last, l.name == b.name { streets[streets.count - 1].length += b.length } else { streets.append((b.name, b.length)) }
                if b.counts, !b.been, seen.insert([b.a, b.b, Int(b.length)]).inserted { fresh.append((length, length + b.length, b.name)) }
                length += b.length
            }
        }

        /// The same walk from the other end.
        public var reversed: Walk {
            var w = self
            w.coords.reverse(); w.streets.reverse()
            w.fresh = fresh.reversed().map { (length - $0.to, length - $0.from, $0.name) }
            return w
        }

        /// How much was new up to `done` m, and in how many streets.
        public func found(at done: Double) -> (metres: Double, streets: Int) {
            let done = fresh.map { ($0.name, max(0, min($0.to, done) - $0.from)) }.filter { $0.1 > 0 }
            var each: [String: Double] = [:]
            for (n, m) in done { if let n { each[n, default: 0] += m } }
            return (done.reduce(0) { $0 + $1.1 }, each.values.filter { $0 > 60 }.count)
        }

        /// What you do where the next street begins: degrees to the right, below zero to the left.
        public func turn(at done: Double) -> Double {
            let at = done + street(at: done).distance
            func spot(_ m: Double) -> (lat: Double, lon: Double) {
                var left = m
                for (p, q) in zip(coords, coords.dropFirst()) {
                    let d = hypot((q.lon - p.lon) * PlaceGrid.mPerLat * cos(p.lat * .pi / 180), (q.lat - p.lat) * PlaceGrid.mPerLat)   // the blocks' own measure
                    if left <= d, d > 0 { let f = max(0, left) / d; return (p.lat + (q.lat - p.lat) * f, p.lon + (q.lon - p.lon) * f) }
                    left -= d
                }
                return coords[coords.count - 1]
            }
            let a = spot(at - 15), b = spot(at), c = spot(at + 15), k = cos(b.lat * .pi / 180)
            let into = atan2((b.lon - a.lon) * k, b.lat - a.lat), out = atan2((c.lon - b.lon) * k, c.lat - b.lat)
            return ((out - into) * 180 / .pi + 540).truncatingRemainder(dividingBy: 360) - 180
        }

        /// How far along you are at a spot, never jumping ahead to where the round passes the same street later on. `off`: m from the line.
        public func progress(lat: Double, lon: Double, after done: Double) -> (done: Double, off: Double) {
            let k = PlaceGrid.mPerLat * cos(lat * .pi / 180)
            var best = (done: done, off: Double.infinity), any = best, m = 0.0
            for (p, q) in zip(coords, coords.dropFirst()) {
                let px = (p.lon - lon) * k, py = (p.lat - lat) * PlaceGrid.mPerLat, dx = (q.lon - p.lon) * k, dy = (q.lat - p.lat) * PlaceGrid.mPerLat
                let l = dx * dx + dy * dy, f = l > 0 ? min(max(-(px * dx + py * dy) / l, 0), 1) : 0
                let off = hypot(px + dx * f, py + dy * f), at = m + l.squareRoot() * f
                if at >= done - 30, at <= done + 250, off < best.off { best = (at, off) }
                if off < any.off { any = (at, off) }
                m += l.squareRoot()
            }
            return best.off > 60 && any.off < 25 ? any : best   // cut a corner: on from where you came back
        }

        /// The street at `done` m, and the next one with how far it is.
        public func street(at done: Double) -> (now: String?, next: String?, distance: Double) {
            var m = 0.0
            for (i, s) in streets.enumerated() {
                m += s.length
                if done < m || i == streets.count - 1 {
                    let next = streets[(i + 1)...].first { $0.name != nil }
                    return (s.name, next?.name, max(0, m - done))
                }
            }
            return (nil, nil, 0)
        }
    }

    public static let pace = 3.8 / 3.6      // m/s on foot, corners and crossings included
    static let near = 18.0, step = 10.0
    /// Nearer than this says nothing about a side (owner, 28 Dec).
    public static let close = 500.0

    public let lat, lon, radius: Double
    public private(set) var blocks: [Block] = []
    public private(set) var reach = [Double](repeating: 0, count: 72)   // m, per 5 degrees, any way of travelling
    private var days = [Set<Int>](repeating: [], count: 72)             // the days you were beyond `close` that way
    private var rings: [Int: Set<Int>] = [:]                            // per 100 m out: the half degrees you were in
    private var spots: [(x: Double, y: Double)] = []                    // corners
    private var links: [[Int]] = []                                     // corner -> blocks
    private var door = 0
    private var trail = Grid(25)
    private let perLon: Double

    private struct Grid: Sendable {
        let size: Double
        var cells: [Int64: [(x: Double, y: Double)]] = [:]
        init(_ size: Double) { self.size = size }
        func key(_ x: Double, _ y: Double) -> (Int64, Int64) { (Int64((x / size).rounded(.down)), Int64((y / size).rounded(.down))) }
        mutating func add(_ x: Double, _ y: Double) { let k = key(x, y); cells[k.0 << 32 ^ (k.1 & 0xFFFF_FFFF), default: []].append((x, y)) }
        func holds(_ x: Double, _ y: Double, _ r: Double) -> Bool {   // r at most one cell
            let k = key(x, y)
            for i in k.0 - 1...k.0 + 1 { for j in k.1 - 1...k.1 + 1 {
                if cells[i << 32 ^ (j & 0xFFFF_FFFF)]?.contains(where: { ($0.x - x) * ($0.x - x) + ($0.y - y) * ($0.y - y) < r * r }) == true { return true }
            } }
            return false
        }
    }

    /// `trail`: pieces walked or cycled. `gone`: every spot you were at with the number of its day, however you travelled.
    public init(ways: [Way], trail pieces: [[(lat: Double, lon: Double)]], gone: [(lat: Double, lon: Double, day: Int)], lat: Double, lon: Double, radius: Double) {
        self.lat = lat; self.lon = lon; self.radius = radius
        perLon = PlaceGrid.mPerLat * cos(lat * .pi / 180)
        func went(_ p: (x: Double, y: Double), _ day: Int?) {
            let r = hypot(p.x, p.y), k = Self.bin(p)
            guard r < radius else { return }
            reach[k] = max(reach[k], r)
            guard r >= Self.close else { return }
            rings[Int(r / 100), default: []].insert(Int((Self.degrees(p) * 2).rounded()) % 720)
            if let day { days[k].insert(day) }
        }
        for g in gone { went(xy((g.lat, g.lon)), g.day) }
        for piece in pieces {
            for (a, b) in zip(piece, piece.dropFirst()) { let p = xy(a), q = xy(b); if min(abs(p.x), abs(q.x)) < radius + 100, min(abs(p.y), abs(q.y)) < radius + 100 { Self.walk(p, q) { trail.add($0, $1); went(($0, $1), nil) } } }
        }
        // Roads that don't count are motorways, driveways and private ones: never walked over. A path that doesn't count may be a pavement: only beside a street.
        var streets = Grid(25), cycle = Grid(25)
        for w in ways where w.countable || w.kind == .cycle {
            for (a, b) in zip(w.coords, w.coords.dropFirst()) {
                Self.walk(xy(a), xy(b)) { x, y in if w.kind == .road { streets.add(x, y) } else if w.kind == .cycle { cycle.add(x, y) } }
            }
        }
        let walkable = ways.filter { w in
            guard [.foot, .road, .cycle].contains(w.kind), w.nodes.count == w.coords.count, w.nodes.count > 1 else { return false }
            if w.countable { return true }
            guard w.kind != .road else { return false }
            let m = xy(w.coords[w.coords.count / 2])
            return streets.holds(m.x, m.y, 20)
        }
        var ends: [Int64: Int] = [:]
        for w in walkable { for (i, n) in w.nodes.enumerated() { ends[n, default: 0] += i == 0 || i == w.nodes.count - 1 ? 1 : 2 } }
        var corner: [Int64: Int] = [:]
        func at(_ n: Int64, _ p: (x: Double, y: Double)) -> Int {
            if let c = corner[n] { return c }
            corner[n] = spots.count; spots.append(p); links.append([])
            return spots.count - 1
        }
        for w in walkable {
            var i = 0
            for j in 1..<w.nodes.count where j == w.nodes.count - 1 || ends[w.nodes[j]]! > 2 {
                let coords = Array(w.coords[i...j]), ps = coords.map(xy)
                defer { i = j }
                guard ps.contains(where: { $0.x * $0.x + $0.y * $0.y < radius * radius }) else { continue }
                var length = 0.0, all = 0, been = 0, beside = 0, cells: [Int64] = []
                for (p, q) in zip(ps, ps.dropFirst()) {
                    length += ((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y)).squareRoot()
                    Self.walk(p, q) { x, y in
                        all += 1
                        let c = Self.square(x, y)
                        if cells.last != c { cells.append(c) }
                        if trail.holds(x, y, Self.near) { been += 1 }
                        if w.kind == .road, cycle.holds(x, y, Self.near) { beside += 1 }
                    }
                }
                let a = at(w.nodes[i], ps[0]), b = at(w.nodes[j], ps[ps.count - 1]), k = blocks.count
                blocks.append(Block(coords: coords, name: w.name, length: length, been: Double(been) >= 0.6 * Double(all), away: nil, a: a, b: b, counts: w.countable,
                                    busy: beside * 2 > all, middle: ps[ps.count / 2], cells: cells))
                links[a].append(k); if a != b { links[b].append(k) }
            }
        }
        // The door: the nearest corner that isn't cut off from the rest.
        for c in spots.indices.sorted(by: { hypot(spots[$0].x, spots[$0].y) < hypot(spots[$1].x, spots[$1].y) }).prefix(30) {
            let far = distances(from: c) { blocks[$0].length }.cost
            guard far.reduce(0, { $0 + ($1 < .infinity ? 1 : 0) }) * 4 > spots.count else { continue }
            door = c
            for k in blocks.indices { let d = min(far[blocks[k].a], far[blocks[k].b]); blocks[k].away = d < .infinity ? d : nil }
            break
        }
    }

    // MARK: Ten minutes

    /// Named streets that begin within `minutes` on foot: how many there are, and the ones you were never in, nearest first.
    public func streets(minutes: Double) -> (all: Int, unseen: [(name: String, away: Double)]) {
        var all: [String: (length: Double, been: Bool, away: Double)] = [:]
        for b in blocks where b.counts {
            guard let name = b.name, let away = b.away, away <= minutes * 60 * Self.pace else { continue }
            let s = all[name] ?? (0, false, .infinity)
            all[name] = (s.length + b.length, s.been || b.been, min(s.away, away))
        }
        let named = all.filter { $0.value.length > 60 }
        return (named.count, named.filter { !$0.value.been }.map { ($0.key, $0.value.away) }.sorted { ($0.away, $0.name) < ($1.away, $1.name) })
    }

    /// The nearest block of a street with this name.
    public func block(named name: String) -> Int? {
        blocks.indices.filter { blocks[$0].name == name && blocks[$0].counts && blocks[$0].away != nil }.min { blocks[$0].away! < blocks[$1].away! }
    }

    /// The street under a tap, at most `within` m off.
    public func block(near p: (lat: Double, lon: Double), within: Double) -> Int? {
        let o = xy(p)
        var best: (k: Int, d: Double)?
        for k in blocks.indices where blocks[k].counts && blocks[k].name != nil && blocks[k].away != nil {
            let c = blocks[k].coords.map(xy)
            for (a, b) in zip(c, c.dropFirst()) {
                let x = b.x - a.x, y = b.y - a.y, l = x * x + y * y, t = l > 0 ? min(max(((o.x - a.x) * x + (o.y - a.y) * y) / l, 0), 1) : 0
                let d = hypot(a.x + x * t - o.x, a.y + y * t - o.y)
                if d < best?.d ?? within { best = (k, d) }
            }
        }
        return best?.k
    }

    /// Out to a street, through it, and home another way where there is one.
    public func there(_ k: Int) -> Walk? {
        guard blocks.indices.contains(k), blocks[k].away != nil else { return nil }
        var used: Set<Int> = [k]
        func leg(_ from: Int, _ to: Int) -> [(block: Block, from: Int)]? {
            if from == to { return [] }
            let r = distances(from: from, to: to) { blocks[$0].length * (used.contains($0) ? 4 : 1) * (blocks[$0].been ? 1.15 : 1) }
            guard r.cost[to] < .infinity else { return nil }
            var c = to, out: [(block: Block, from: Int)] = []
            while c != from { let v = r.via[c]; used.insert(v); c = blocks[v].a == c ? blocks[v].b : blocks[v].a; out.append((blocks[v], c)) }
            return out.reversed()
        }
        let b = blocks[k], plain = distances(from: door) { blocks[$0].length }.cost, first = plain[b.a] <= plain[b.b] ? b.a : b.b, other = first == b.a ? b.b : b.a
        guard let out = leg(door, first), let back = leg(other, door) else { return nil }
        let path = out + [(b, first)] + back
        return Walk(path, new: path.reduce(0) { $0 + ($1.block.counts && !$1.block.been ? $1.block.length : 0) })
    }

    // MARK: The side you never go

    /// The widest side, 45 degrees or more, where you never go though there are streets; nil when there is none. One way out through it
    /// doesn't make you know that side (owner, 28 Dec): in every ring of 100 m all you did there fits one strip of 200 m. It begins and ends where you never were.
    public func side() -> Side? {
        let used = days.indices.map { k in rings.values.contains { $0.contains { Int(Double($0) / 2 / 5) % 72 == k } } }
        guard used.contains(true) else { return nil }   // never away from here at all: no side
        func free(_ from: Int, _ bins: Int) -> Bool {
            rings.allSatisfy { ring, marks in
                let strip = 200 / (Double(ring) * 100 + 50) * 180 / .pi
                let inside = marks.map { (Double($0) / 2 - Double(from * 5) + 720).truncatingRemainder(dividingBy: 360) }.filter { $0 < Double(bins * 5) }
                return (inside.max() ?? 0) - (inside.min() ?? 0) <= strip
            }
        }
        var streets = [Double](repeating: 0, count: 72)
        for b in blocks where b.counts && b.away != nil && !b.been {
            let r = hypot(b.middle.x, b.middle.y)
            if r > Self.close, r < radius { streets[Self.bin(b.middle)] += b.length }
        }
        var best: Side?
        for from in 0..<72 where !used[from] {
            var low = 0, high = 72
            while low < high { let m = (low + high + 1) / 2; if free(from, m) { low = m } else { high = m - 1 } }
            while low > 0, used[(from + low - 1) % 72] { low -= 1 }
            guard low >= 9, Double(low * 5) > best?.width ?? 0 else { continue }
            let bins = (0..<low).map { (from + $0) % 72 }, km = bins.reduce(0) { $0 + streets[$1] }
            if km > 2000 { best = Side(from: Double(from * 5), width: Double(low * 5), streets: km) }
        }
        return best
    }

    /// Per 5 degrees: on how many days you were further out that way.
    public var daysOut: [Int] { days.map(\.count) }
    /// All days you went further than close by.
    public var outings: Int { days.reduce(into: Set<Int>()) { $0.formUnion($1) }.count }

    /// What lies 18 degrees either side of a direction: days you went there, streets still new to you, and whether you were there at all.
    public func beam(_ to: Double) -> (days: Int, new: Double, been: Bool) {
        let degrees = (to.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        func off(_ d: Double) -> Double { abs((d - degrees + 900).truncatingRemainder(dividingBy: 360) - 180) }
        var all = Set<Int>(), new = 0.0
        for k in 0..<72 where off(Double(k) * 5 + 2.5) <= 18 { all.formUnion(days[k]) }
        for b in blocks where b.counts && b.away != nil && !b.been {
            let r = hypot(b.middle.x, b.middle.y)
            if r > Self.close, r < radius, off(Self.degrees(b.middle)) <= 18 { new += b.length }
        }
        return (all.count, new, rings.values.contains { $0.contains { off(Double($0) / 2) <= 18 } })
    }

    // MARK: White spots

    /// Bits you went all the way around and never into, nearest first.
    public func whiteSpots() -> [Spot] {
        let size = 25.0, r = Int(radius / size), w = 2 * r + 1
        var own = [Bool](repeating: false, count: w * w)
        for cell in trail.cells.values { for p in cell {
            let x = Int((p.x / size).rounded()) + r, y = Int((p.y / size).rounded()) + r
            for i in x - 1...x + 1 { for j in y - 1...y + 1 where (0..<w).contains(i) && (0..<w).contains(j) {
                if hypot(Double(i - r) * size - p.x, Double(j - r) * size - p.y) < 24 { own[j * w + i] = true }
            } }
        } }
        var part = own.map { $0 ? -1 : 0 }, parts = 0, open: Set<Int> = [], sizes = [0: 0]
        for s in part.indices where part[s] == 0 {
            parts += 1; part[s] = parts
            var todo = [s], n = 0
            while let c = todo.popLast() {
                n += 1
                let x = c % w, y = c / w
                if x == 0 || y == 0 || x == w - 1 || y == w - 1 { open.insert(parts) }
                for (i, j) in [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)] where (0..<w).contains(i) && (0..<w).contains(j) && part[j * w + i] == 0 { part[j * w + i] = parts; todo.append(j * w + i) }
            }
            sizes[parts] = n
        }
        func inside(_ x: Double, _ y: Double) -> Int {
            let i = Int((x / size).rounded()) + r, j = Int((y / size).rounded()) + r
            guard (0..<w).contains(i), (0..<w).contains(j) else { return 0 }
            let p = part[j * w + i]
            return p > 0 && !open.contains(p) && (8...960).contains(sizes[p]!) ? p : 0   // up to 60 hectares
        }
        var found: [Int: (streets: Double, names: [String: Double], ways: Int, spot: (x: Double, y: Double)?)] = [:]
        for b in blocks where b.counts {
            let ps = b.coords.map(xy)
            var last: Int?
            for (p, q) in zip(ps, ps.dropFirst()) {
                Self.walk(p, q) { x, y in
                    let k = inside(x, y)
                    if let last, last != k { found[max(last, k), default: (0, [:], 0, nil)].ways += 1 }
                    last = k
                    guard k > 0, !b.been, !trail.holds(x, y, 25) else { return }
                    found[k, default: (0, [:], 0, nil)].streets += Self.step
                    if let n = b.name { found[k]!.names[n, default: 0] += Self.step }
                }
            }
            for c in [b.a, b.b] { let p = spots[c], k = inside(p.x, p.y); if k > 0, b.away != nil { found[k, default: (0, [:], 0, nil)].spot = p } }
        }
        return found.compactMap { k, f in
            guard f.streets >= 400, f.ways >= 2, let spot = f.spot else { return nil }
            let field = part.map { UInt8($0 == k ? 255 : 0) }
            let rings = field.withUnsafeBufferPointer { Contours.shapes($0, width: w, height: w, cut: 128, within: 0.6, least: 8) }
            guard let ring = rings.max(by: { $0.outer.count < $1.outer.count })?.outer else { return nil }
            let p = place(spot.x, spot.y)
            return Spot(ring: ring.map { place((Double($0.x) - Double(r)) * size, (Double($0.y) - Double(r)) * size) }, lat: p.lat, lon: p.lon, streets: f.streets,
                        names: f.names.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(3).map(\.key))
        }.sorted { Geo.distance($0.lat, $0.lon, lat, lon) < Geo.distance($1.lat, $1.lon, lat, lon) }
    }

    // MARK: A walk

    /// A round of about `minutes` from the door past as much new as it can: `bearing` keeps it to one side, `through` leads it past that spot. Nil: nothing decent here.
    public func walk(minutes: Double, bearing: Double? = nil, through: (lat: Double, lon: Double)? = nil) -> Walk? {
        rounds(minutes: minutes, bearing: bearing, through: through, most: 1).first
    }

    /// Good rounds in clearly different directions, the best first.
    public func rounds(minutes: Double, bearing: Double? = nil, through: (lat: Double, lon: Double)? = nil, most: Int) -> [Walk] {
        let goal = minutes * 60 * Self.pace, home = spots.isEmpty ? (x: 0, y: 0) : spots[door]
        let near = spots.indices.filter { !links[$0].isEmpty && hypot(spots[$0].x - home.x, spots[$0].y - home.y) < goal * 0.45 }
        guard !near.isEmpty else { return [] }
        func snap(_ x: Double, _ y: Double) -> Int { near.min { hypot(spots[$0].x - x, spots[$0].y - y) < hypot(spots[$1].x - x, spots[$1].y - y) }! }
        var turns: [[Int]] = []
        for f in [0.18, 0.22, 0.27] {
            for spread in [55.0, 85] {
                for a in stride(from: 0.0, to: 360, by: 24) {
                    let two = [a, a + spread].map { snap(home.x + f * goal * sin($0 * .pi / 180), home.y + f * goal * cos($0 * .pi / 180)) }
                    if let bearing { let off = abs((a + spread / 2 - bearing + 540).truncatingRemainder(dividingBy: 360) - 180); if off > 50 { continue } }
                    if let through { let p = xy(through), t = snap(p.x, p.y); turns.append([t, two[1]]); turns.append([two[0], t]) } else { turns.append(two) }
                }
            }
        }
        var found: [(score: Double, path: [(block: Int, from: Int)], new: Double, way: Double)] = [], tried: Set<[Int]> = []
        for t in turns where tried.insert(t).inserted {
            var used: Set<Int64> = [], path: [(block: Int, from: Int)] = []   // squares on and beside what is already in the round
            for (u, v) in zip([door] + t, t + [door]) where u != v {
                let r = distances(from: u, to: v) { k in
                    let b = blocks[k]
                    return b.length * (b.counts && !b.been ? 0.55 : 1) * (b.busy ? 2.5 : 1) * (b.cells.reduce(0) { $0 + (used.contains($1) ? 1 : 0) } * 2 > b.cells.count ? 5 : 1)
                }
                guard r.cost[v] < .infinity else { path = []; break }
                var c = v, leg: [(block: Int, from: Int)] = []
                while c != u { let k = r.via[c], o = blocks[k].a == c ? blocks[k].b : blocks[k].a; leg.append((k, o)); c = o }
                path += leg.reversed()
                for l in leg { for c in blocks[l.block].cells { used.formUnion(Self.beside(c)) } }
            }
            // There and back into the same street right after each other is no way to go.
            var i = 1
            while i < path.count { if path[i].block == path[i - 1].block { path.removeSubrange(i - 1...i); i = max(1, i - 1) } else { i += 1 } }
            let length = path.reduce(0) { $0 + blocks[$1.block].length }
            guard length > 0.75 * goal, length < 1.15 * goal else { continue }
            let once = Set(path.map(\.block))
            // Ground gone over again: a square beside one passed at least five squares (some 100 m) earlier, away from the door.
            var passed: [Int64: Int] = [:], again = 0, squares: [Int64] = []
            for p in path { let b = blocks[p.block]; squares += b.a == p.from ? b.cells : b.cells.reversed() }
            for (i, c) in squares.enumerated() {
                if i > 3, i < squares.count - 4, Self.beside(c).contains(where: { (passed[$0] ?? i) < i - 5 }) { again += 1 }
                if passed[c] == nil { passed[c] = i }
            }
            let twice = Double(again) / Double(squares.count)
            let new = once.reduce(0) { $0 + (blocks[$1].counts && !blocks[$1].been ? blocks[$1].length : 0) }
            let busy = once.reduce(0) { $0 + (blocks[$1].busy ? blocks[$1].length : 0) }
            let score = ((new / length - 2 * twice - 1.2 * busy / length) * 1e6).rounded()   // the last digits differ from run to run
            guard score > -500_000 else { continue }
            let far = path.map { spots[$0.from] }.max { hypot($0.x - home.x, $0.y - home.y) < hypot($1.x - home.x, $1.y - home.y) }!
            found.append((score, path, new, Self.degrees((far.x - home.x, far.y - home.y))))
        }
        var out: [(walk: Walk, way: Double)] = []
        for f in found.enumerated().sorted(by: { ($0.element.score, $1.offset) > ($1.element.score, $0.offset) }).map(\.element) where out.count < most {
            guard out.allSatisfy({ abs(($0.way - f.way + 540).truncatingRemainder(dividingBy: 360) - 180) > 86 }) else { continue }
            out.append((Walk(f.path.map { (blocks[$0.block], $0.from) }, new: f.new), f.way))
        }
        return out.map(\.walk)
    }

    /// The round that goes past a spot under your finger: out along one side, back along the other. Quick enough to follow the finger.
    public func pulled(to p: (lat: Double, lon: Double)) -> Walk? {
        guard let turn = corner(near: p), turn != door else { return nil }
        var used: Set<Int64> = []
        func leg(_ from: Int, _ to: Int) -> [(block: Block, from: Int)]? {
            let r = distances(from: from, to: to) { k in
                let b = blocks[k]
                return b.length * (b.counts && !b.been ? 0.7 : 1) * (b.busy ? 2.5 : 1) * (b.cells.reduce(0) { $0 + (used.contains($1) ? 1 : 0) } * 2 > b.cells.count ? 5 : 1)
            }
            guard r.cost[to] < .infinity else { return nil }
            var c = to, out: [(block: Block, from: Int)] = []
            while c != from { let k = r.via[c]; c = blocks[k].a == c ? blocks[k].b : blocks[k].a; out.append((blocks[k], c)) }
            for l in out { for c in l.block.cells { used.formUnion(Self.beside(c)) } }
            return out.reversed()
        }
        guard let out = leg(door, turn), let back = leg(turn, door) else { return nil }
        let path = out + back
        return Walk(path, new: path.reduce(0) { $0 + ($1.block.counts && !$1.block.been ? $1.block.length : 0) })
    }

    // MARK: From one spot to another

    /// The shortest way on foot.
    public func way(from a: (lat: Double, lon: Double), to b: (lat: Double, lon: Double)) -> Walk? { way(from: a, to: b) { blocks[$0].length } }

    /// A way past a spot under your finger.
    public func way(from a: (lat: Double, lon: Double), to b: (lat: Double, lon: Double), through p: (lat: Double, lon: Double)) -> Walk? {
        guard let one = way(from: a, to: p), let two = way(from: p, to: b) else { return nil }
        var w = one
        w.coords += two.coords.dropFirst(); w.streets += two.streets
        w.fresh += two.fresh.map { (one.length + $0.from, one.length + $0.to, $0.name) }
        w.length += two.length; w.new += two.new
        return w
    }

    /// A way that keeps off the `taken` ones, for at most a quarter more than the shortest; nil when there is none that differs for half of it.
    public func untaken(from a: (lat: Double, lon: Double), to b: (lat: Double, lon: Double), taken: [[(lat: Double, lon: Double)]]) -> Walk? {
        guard let short = way(from: a, to: b) else { return nil }
        var old = Grid(40)
        for l in taken { for (p, q) in zip(l, l.dropFirst()) { Self.walk(xy(p), xy(q)) { old.add($0, $1) } } }
        let near = blocks.map { old.holds($0.middle.x, $0.middle.y, 35) }
        guard let other = way(from: a, to: b, { k in blocks[k].length * (near[k] ? 3 : 1) * (blocks[k].busy ? 1.8 : 1) * (blocks[k].been ? 1 : 0.85) }),
              other.length <= 1.25 * short.length else { return nil }
        var all = 0, same = 0
        for (p, q) in zip(other.coords, other.coords.dropFirst()) { Self.walk(xy(p), xy(q)) { x, y in all += 1; if old.holds(x, y, 35) { same += 1 } } }
        return same * 2 < all ? other : nil
    }

    private func way(from a: (lat: Double, lon: Double), to b: (lat: Double, lon: Double), _ cost: (Int) -> Double) -> Walk? {
        guard let u = corner(near: a), let v = corner(near: b), u != v else { return nil }
        let r = distances(from: u, to: v, cost)
        guard r.cost[v] < .infinity else { return nil }
        var c = v, path: [(Block, Int)] = []
        while c != u { let k = r.via[c]; c = blocks[k].a == c ? blocks[k].b : blocks[k].a; path.append((blocks[k], c)) }
        return Walk(path.reversed(), new: path.reduce(0) { $0 + ($1.0.counts && !$1.0.been ? $1.0.length : 0) })
    }

    private func corner(near p: (lat: Double, lon: Double)) -> Int? {
        let o = xy(p)
        var best: (d: Double, c: Int)?
        for b in blocks where b.away != nil { for c in [b.a, b.b] { let d = hypot(spots[c].x - o.x, spots[c].y - o.y); if d < best?.d ?? .infinity { best = (d, c) } } }
        return best?.c
    }

    // MARK: Helpers

    private func xy(_ p: (lat: Double, lon: Double)) -> (x: Double, y: Double) { ((p.lon - lon) * perLon, (p.lat - lat) * PlaceGrid.mPerLat) }
    private func place(_ x: Double, _ y: Double) -> (lat: Double, lon: Double) { (lat + y / PlaceGrid.mPerLat, lon + x / perLon) }
    private static func square(_ x: Double, _ y: Double) -> Int64 { Int64((x / 30).rounded(.down)) << 32 ^ (Int64((y / 30).rounded(.down)) & 0xFFFF_FFFF) }
    private static func beside(_ c: Int64) -> [Int64] {
        let x = c >> 32, y = Int64(Int32(truncatingIfNeeded: c))
        return (-1...1).flatMap { i in (-1...1).map { j in (x + i) << 32 ^ ((y + j) & 0xFFFF_FFFF) } }
    }
    private static func degrees(_ p: (x: Double, y: Double)) -> Double { (atan2(p.x, p.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) }
    private static func bin(_ p: (x: Double, y: Double)) -> Int { Int(degrees(p) / 5) % 72 }

    private static func walk(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double), _ each: (Double, Double) -> Void) {
        let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / step))
        for i in 0..<n { let f = (Double(i) + 0.5) / Double(n); each(a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f) }
    }

    private func distances(from: Int, to: Int? = nil, _ cost: (Int) -> Double) -> (cost: [Double], via: [Int]) {
        var best = [Double](repeating: .infinity, count: spots.count), via = [Int](repeating: -1, count: spots.count), heap = MinHeap()
        best[from] = 0; heap.push(0, Int64(from))
        while let (d, n) = heap.pop() {
            let c = Int(n)
            if d > best[c] { continue }
            if c == to { break }
            for k in links[c] {
                let o = blocks[k].a == c ? blocks[k].b : blocks[k].a, e = d + cost(k)
                if e < best[o] { best[o] = e; via[o] = k; heap.push(e, Int64(o)) }
            }
        }
        return (best, via)
    }
}
