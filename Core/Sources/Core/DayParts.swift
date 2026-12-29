import Foundation

/// One day cut into staying, on the way and not recorded, for the bar under its map. In hours on the clock of that day.
public struct DayParts: Sendable {
    public enum Kind: Sendable, Equatable { case stay(Int), moving, unknown }   // which of the stays given
    public struct Piece: Sendable, Equatable { public var kind: Kind; public var from, to: Double }
    public let pieces: [Piece]
    public let end: Double   // 24, or what the clock says now
    private var turns: [(finger: Double, hour: Double)] = []

    /// A thumb needs this much of the bar, however short the stop.
    static let room = 28.0 / 60

    public init(stays: [(hours: ClosedRange<Double>, place: Int64?)], recorded: [ClosedRange<Double>], end: Double = 24) {
        self.end = end
        let n = max(0, Int((end * 60).rounded(.up)))
        var minute = [Kind](repeating: .unknown, count: n)
        func fill(_ r: ClosedRange<Double>, _ k: Kind) {
            let a = max(0, Int((r.lowerBound * 60).rounded())), b = min(n, Int((r.upperBound * 60).rounded()))
            if a < b { for m in a..<b { minute[m] = k } }
        }
        for r in recorded { fill(r, .moving) }
        for (i, s) in stays.enumerated() { fill(s.hours, .stay(i)) }
        func same(_ a: Kind, _ b: Kind) -> Bool {
            if case let .stay(i) = a, case let .stay(j) = b { return i == j || stays[i].place != nil && stays[i].place == stays[j].place }
            return a == b
        }
        func joined(_ all: [Piece]) -> [Piece] {
            all.reduce(into: []) { out, p in
                if let l = out.last, same(l.kind, p.kind) { out[out.count - 1].to = p.to } else { out.append(p) }
            }
        }
        let last = min(end, 24)
        var all = joined(minute.indices.map { Piece(kind: minute[$0], from: Double($0) / 60, to: min(last, Double($0 + 1) / 60)) })
        for i in all.indices where all[i].kind == .unknown && i > 0 && i < all.count - 1 && all[i].to - all[i].from <= Spans.silence / 3600 + 1e-6 { all[i].kind = .moving }
        all = joined(all)
        // Two minutes round the corner is still being there.
        for i in all.indices.dropFirst().dropLast() where all[i].kind == .moving && all[i].to - all[i].from < 2.99 / 60 && same(all[i - 1].kind, all[i + 1].kind) { all[i].kind = all[i - 1].kind }
        pieces = joined(all)

        // The drawing stays exact; only the finger gets more space round a short stop.
        var zones: [(p: Piece, a: Double, b: Double)] = pieces.filter { if case .stay = $0.kind { true } else { false } }.map { p in
            let c = (p.from + p.to) / 2, w = max(Self.room, p.to - p.from) / 2
            return (p, max(0, c - w), min(last, c + w))
        }
        for i in zones.indices.dropFirst() where zones[i - 1].b > zones[i].a {
            let m = (max(zones[i - 1].a, zones[i - 1].p.to) + min(zones[i].b, zones[i].p.from)) / 2
            zones[i - 1].b = m; zones[i].a = m
        }
        turns = [(0, 0)]
        for z in zones { for t in [(z.a, z.p.from), (z.b, z.p.to)] where t.0 > turns.last!.finger && t.1 >= turns.last!.hour { turns.append(t) } }
        if turns.last!.finger < last { turns.append((last, last)) }
    }

    /// The hour a finger at this place on the bar means.
    public func hour(finger x: Double) -> Double {
        guard let i = turns.firstIndex(where: { $0.finger >= x }) else { return turns.last?.hour ?? 0 }
        guard i > 0 else { return 0 }
        let a = turns[i - 1], b = turns[i]
        return a.hour + (b.hour - a.hour) * (x - a.finger) / (b.finger - a.finger)
    }

    public func index(at h: Double) -> Int? { pieces.firstIndex { h < $0.to } ?? pieces.indices.last }

    /// Where along `line` each point of `track` was: the best places for all at once, never going back. A line keeps no times of its own.
    public static func follow(_ line: [(lat: Double, lon: Double)], _ track: [(lat: Double, lon: Double)]) -> [Int] {
        guard !line.isEmpty, !track.isEmpty else { return [] }
        var best = [Double](repeating: 0, count: line.count), back: [[Int32]] = []
        for p in track {
            var least = Double.infinity, at = 0, from = [Int32](repeating: 0, count: line.count)
            let k = cos(p.lat * .pi / 180)
            for i in line.indices {
                if best[i] < least { least = best[i]; at = i }
                from[i] = Int32(at)
                let y = line[i].lat - p.lat, x = (line[i].lon - p.lon) * k
                best[i] = least + (y * y + x * x).squareRoot()
            }
            back.append(from)
        }
        var i = best.indices.min { best[$0] < best[$1] }!, out: [Int] = []
        for from in back.reversed() { out.append(i); i = Int(from[i]) }
        return out.reversed()
    }
}
