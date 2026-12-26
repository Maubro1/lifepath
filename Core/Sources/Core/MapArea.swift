import Foundation

/// The part of the map kept loaded around the screen, so lines are there before you reach them. In Web Mercator map points
/// (the world is 2^28 wide). The edges lie on a fixed grid per zoom step, so the same place always loads the same area.
public struct MapArea: Equatable, Sendable {
    public struct Box: Equatable, Sendable {
        public var minX, minY, maxX, maxY: Double
        public init(minX: Double, minY: Double, maxX: Double, maxY: Double) { self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY }

        func grown(by d: Double) -> Box {   // never past the world's edge
            Box(minX: max(0, minX - d), minY: max(0, minY - d), maxX: min(MapArea.world, maxX + d), maxY: min(MapArea.world, maxY + d))
        }
        func holds(_ b: Box) -> Bool { minX <= b.minX && minY <= b.minY && maxX >= b.maxX && maxY >= b.maxY }
        var side: Double { max(maxX - minX, maxY - minY) }
        var size: Double { (maxX - minX) * (maxY - minY) }
        func union(_ b: Box) -> Box { Box(minX: min(minX, b.minX), minY: min(minY, b.minY), maxX: max(maxX, b.maxX), maxY: max(maxY, b.maxY)) }
    }

    public static let world = 268_435_456.0
    public let step: Int   // the screen's zoom: a screen point is 2^(step - 1) to 2^step map points
    public let box: Box

    /// `closest`: the step whose lines closer ones show enlarged; there is nothing more to load for those.
    public static func step(_ view: Box, width: Double, closest: Int = .min) -> Int {
        max(closest, Int((log2((view.maxX - view.minX) / width) - 0.01).rounded(.up)))   // a hair of slack: the same zoom never flips between two steps
    }

    /// The area to load for a view `width` screen points wide: the view's longer side more on every side (as long as it is at step `closest`).
    public init(around view: Box, width: Double, closest: Int = .min) {
        step = Self.step(view, width: width, closest: closest)
        let side = view.side * pow(2, Double(step - Self.step(view, width: width)))
        let g = pow(2, Double(step + 8)), b = view.grown(by: side)   // a grid of 256 to 512 screen points
        box = Box(minX: (b.minX / g).rounded(.down) * g, minY: (b.minY / g).rounded(.down) * g,
                  maxX: min(Self.world, (b.maxX / g).rounded(.up) * g), maxY: min(Self.world, (b.maxY / g).rounded(.up) * g))
    }

    /// Whether at least `margin` times the view's longer side is left on every side, whatever the zoom: enough while the map moves.
    public func holds(_ view: Box, margin: Double = 0.5) -> Bool { box.holds(view.grown(by: view.side * margin)) }

    /// Whether nothing needs loading once the map stands still: also the same zoom step, which sets the thickness and detail.
    public func covers(_ view: Box, width: Double, closest: Int = .min) -> Bool { step == Self.step(view, width: width, closest: closest) && holds(view) }

    /// Changed rects joined where that hardly redraws more than they do apart; at most `most`, so the map gets a few calls, not hundreds.
    public static func joined(_ rects: [Box], most: Int = 12) -> [Box] {
        var out = rects, slack = 1.3
        if out.count > 64, let first = out.first {   // thousands after a zoom: by the part of the whole they are in first, so this stays quick
            let all = out.reduce(first) { $0.union($1) }, w = max(1, all.maxX - all.minX) / 8, h = max(1, all.maxY - all.minY) / 8
            var parts: [Int: Box] = [:]
            for r in out {
                let k = Int(((r.minX + r.maxX) / 2 - all.minX) / w) * 16 + Int(((r.minY + r.maxY) / 2 - all.minY) / h)
                parts[k] = parts[k]?.union(r) ?? r
            }
            out = Array(parts.values)
        }
        while true {
            var next: [Box] = []
            for r in out {
                var r = r
                while let i = next.firstIndex(where: { $0.union(r).size <= slack * ($0.size + r.size) }) { r = next.remove(at: i).union(r) }
                next.append(r)
            }
            if next.count <= most { return next }
            out = next; slack *= 2
        }
    }
}
