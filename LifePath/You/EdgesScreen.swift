import Core
import Diary
import SwiftUI

/// An outline with, inside it, your own lines. Fits itself into its frame, north up.
struct WorldShape: View {
    let outline: [EdgeCorner]
    var within: [EdgeCorner]? = nil      // fit this instead, so pictures side by side share a scale
    var lines: [[(lat: Double, lon: Double)]]
    var inner: [EdgeCorner] = []         // a smaller world inside it
    var margin: CGFloat = 8

    /// Where a place lands in a frame of this size.
    static func project(_ fit: [EdgeCorner], _ size: CGSize, margin: CGFloat) -> (Double, Double) -> CGPoint {
        let lats = fit.map(\.lat), lons = fit.map(\.lon)
        let a = lats.min() ?? 0, b = lats.max() ?? 1, c = lons.min() ?? 0, d = lons.max() ?? 1
        let k = cos((a + b) / 2 * .pi / 180)
        let s = min((size.width - 2 * margin) / max((d - c) * k, 1e-6), (size.height - 2 * margin) / max(b - a, 1e-6))
        return { lat, lon in CGPoint(x: size.width / 2 + (lon - (c + d) / 2) * k * s, y: size.height / 2 - (lat - (a + b) / 2) * s) }
    }

    var body: some View {
        Canvas { g, size in
            let at = Self.project(within ?? outline, size, margin: margin)
            func closed(_ o: [EdgeCorner]) -> Path { Path { p in p.addLines(o.map { at($0.lat, $0.lon) }); p.closeSubpath() } }
            guard outline.count > 2 else {
                if let c = outline.first { let p = at(c.lat, c.lon); g.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(.satsuma)) }
                return
            }
            g.fill(closed(outline), with: .color(.satsuma.opacity(0.14)))
            var trail = Path()
            for l in lines where l.count > 1 { trail.addLines(l.map { at($0.lat, $0.lon) }) }
            g.stroke(trail, with: .color(.muted.opacity(0.6)), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
            if inner.count > 2 { g.fill(closed(inner), with: .color(.satsuma)) }
            g.stroke(closed(outline), with: .color(.satsuma), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
        }
    }
}

/// The furthest you have been, all around. The everyday world keeps its size; a journey far away is a tap further.
struct EdgesScreen: View {
    /// Read once per change of the diary: it goes through every trip.
    struct World: Sendable { var edges: WorldEdges; var lines: [[(lat: Double, lon: Double)]]; var home: (lat: Double, lon: Double, name: String?) }
    @MainActor private static var cache: (points: Int, world: World)?

    static func load() async -> World? {
        guard let diary = Recorder.shared.readDiary else { return nil }
        let points = (try? diary.lifeStats().points) ?? 0
        if let c = cache, c.points == points { return c.world }
        let world = await Task.detached(priority: .userInitiated) { try? read(diary) }.value
        if let world { cache = (points, world) }
        return world
    }

    private nonisolated static func read(_ diary: Diary) throws -> World? {
        var time: [Int64: TimeInterval] = [:]
        for v in try diary.stayVisits() { if let id = v.placeId { time[id, default: 0] += v.end.timeIntervalSince(v.start) } }
        let lines = try diary.tripLines(from: .distantPast, to: .distantFuture)
        // Home: where most of your time went.
        let home = try diary.places().max { time[$0.id] ?? 0 < time[$1.id] ?? 0 }
        guard let at = home?.pin ?? lines.first?.coords.first.map({ (lat: $0.lat, lon: $0.lon) }) else { return nil }
        let zones = try diary.zones()
        let trips = lines.map { l -> (day: Date, coords: [(lat: Double, lon: Double)]) in
            var c = Calendar(identifier: .gregorian); c.timeZone = zones.zone(at: l.start)
            let k = l.coords.map { (lat: $0.lat, lon: $0.lon) }
            return (Format.date(Days.key(l.start, c)) ?? l.start, Simplify.douglasPeucker(k, tolerance: 60).map { k[$0] })
        }
        guard let edges = Edges.find(trips, home: at) else { return nil }
        return World(edges: edges, lines: trips.map(\.coords), home: (at.lat, at.lon, home?.name))
    }

    @State private var world: World?
    @State private var loaded = false
    @State private var all = DemoData.argument("-all") != nil
    @State private var chosen: EdgeCorner?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ScrollView {
            if let w = world {
                VStack(alignment: .leading, spacing: 16) {
                    Text(all ? "Everywhere you have been" : "A band around everywhere you have been").font(.subheadline).foregroundStyle(Color.muted)
                    picture(w)
                    let ways = Self.directions(all ? w.edges.all : w.edges.everyday)
                    VStack(spacing: 0) { ForEach(ways, id: \.name) { way in corner(way.name, way.corner, w) } }
                        .padding(.vertical, 6)
                        .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
                    if w.edges.stages.count > 1 { growth(w.edges) }
                }
                .padding(16)
            } else if loaded { Text("Your first trips draw this.").foregroundStyle(Color.muted).padding(.top, 80) } else { ProgressView().padding(.top, 80) }
        }
        .background(Color.page)
        .navigationTitle("The edges of your world")
        .navigationBarTitleDisplayMode(.inline)
        .task { world = await Self.load(); loaded = true }
    }

    static func directions(_ o: [EdgeCorner]) -> [(name: String, corner: EdgeCorner)] {
        guard let n = o.max(by: { $0.lat < $1.lat }), let e = o.max(by: { $0.lon < $1.lon }),
              let s = o.min(by: { $0.lat < $1.lat }), let w = o.min(by: { $0.lon < $1.lon }) else { return [] }
        return [("North", n), ("East", e), ("South", s), ("West", w)]
    }

    /// Directions that end at the same spot share one label.
    private static func labels(_ ways: [(name: String, corner: EdgeCorner)], _ at: (Double, Double) -> CGPoint) -> [(name: String, at: CGPoint)] {
        var out: [(name: String, at: CGPoint)] = []
        for w in ways {
            let p = at(w.corner.lat, w.corner.lon)
            if let i = out.firstIndex(where: { hypot($0.at.x - p.x, $0.at.y - p.y) < 40 }) { out[i].name += " and " + w.name.lowercased() } else { out.append((w.name, p)) }
        }
        return out
    }

    private func picture(_ w: World) -> some View {
        let outline = all ? w.edges.all : w.edges.everyday
        return GeometryReader { g in
            let at = WorldShape.project(outline, g.size, margin: 44), ways = Self.directions(outline), labels = Self.labels(ways, at)
            ZStack(alignment: .topLeading) {
                WorldShape(outline: outline, lines: all ? [] : w.lines, inner: all ? w.edges.everyday : [], margin: 44)
                let home = at(w.home.lat, w.home.lon)
                if !all { Circle().fill(Color.ink).frame(width: 8, height: 8).position(home).accessibilityHidden(true) }
                ForEach(Array(dots(outline, ways.map(\.corner), at).enumerated()), id: \.offset) { _, c in
                    let p = at(c.lat, c.lon)
                    Button { chosen = c == chosen ? nil : c } label: {
                        let d: CGFloat = c == chosen ? 16 : 12
                        Circle().fill(c == chosen ? Color.ink : Color.satsuma).stroke(Color.card, lineWidth: 2).frame(width: d, height: d)
                            .frame(width: 44, height: 44).contentShape(.circle)
                    }
                    .buttonStyle(.plain).position(p)
                    .accessibilityLabel("\(c.day.formatted(.dateTime.day().month(.wide).year())), \(distance(c, w))")
                }
                ForEach(labels, id: \.name) { way in
                    let p = way.at, half: CGFloat = way.name.contains(" ") ? 56 : 24
                    let aside: CGFloat = way.name == "East" ? 8 : way.name == "West" ? -8 : 0
                    let x: CGFloat = min(max(p.x + aside, half), g.size.width - half)
                    let y: CGFloat = way.name.hasPrefix("South") ? p.y + 20 : p.y - 20
                    Text(way.name).font(.footnote.weight(.semibold)).foregroundStyle(Color.ink)
                        .position(x: x, y: y)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
        .padding(.bottom, w.edges.furthest == nil ? 0 : 44)   // the button's own strip
        .frame(height: 340)
        .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
        .overlay(alignment: .bottom) {
            if let f = w.edges.furthest {
                Button { withAnimation(still ? nil : .smooth) { all.toggle(); chosen = nil } } label: {
                    HStack(spacing: 8) {
                        if !all { Image(systemName: "arrow.up").rotationEffect(.radians(bearing(w.home, f))) }
                        Text(all ? "Everyday world" : "Furthest: \(distance(f, w))")
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                    .padding(.horizontal, 14).frame(minHeight: 36).background(Color.page, in: .capsule)
                }
                .buttonStyle(.plain).padding(12)
            }
        }
        .overlay(alignment: .topLeading) {
            if let c = chosen {
                NavigationLink(value: c.day) {
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(Format.dayTitle(c.day)).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                            Text(distance(c, w)).font(.caption).foregroundStyle(Color.muted)
                        }
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.muted)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8).background(Color.page, in: .rect(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain).padding(12)
            }
        }
    }

    /// The four directions, and every other corner with room of its own.
    private func dots(_ o: [EdgeCorner], _ main: [EdgeCorner], _ at: (Double, Double) -> CGPoint) -> [EdgeCorner] {
        var out: [EdgeCorner] = []
        for c in main + o {
            let p = at(c.lat, c.lon)
            if out.allSatisfy({ let q = at($0.lat, $0.lon); return hypot(p.x - q.x, p.y - q.y) > 34 }) { out.append(c) }
        }
        return out
    }

    private func bearing(_ a: (lat: Double, lon: Double, name: String?), _ b: EdgeCorner) -> Double {
        let p = a.lat * .pi / 180, q = b.lat * .pi / 180, d = (b.lon - a.lon) * .pi / 180
        return atan2(sin(d) * cos(q), cos(p) * sin(q) - sin(p) * cos(q) * cos(d))
    }

    private func distance(_ c: EdgeCorner, _ w: World) -> String {
        let km = Geo.distance(c.lat, c.lon, w.home.lat, w.home.lon) / 1000
        return "\(km.formatted(.number.precision(.fractionLength(km < 10 ? 1 : 0)))) km"
    }

    private func corner(_ name: String, _ c: EdgeCorner, _ w: World) -> some View {
        NavigationLink(value: c.day) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.headline).foregroundStyle(Color.ink)
                    Text(c.day.formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.subheadline).foregroundStyle(Color.muted)
                }
                Spacer()
                Text(distance(c, w)).font(.subheadline.monospacedDigit()).foregroundStyle(Color.ink)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens this day")
    }

    private func growth(_ e: WorldEdges) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How it grew").font(.display(22, relativeTo: .title2)).foregroundStyle(Color.ink)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(Array(e.stages.enumerated()), id: \.offset) { _, s in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(label(s.label)).font(.footnote.weight(.semibold)).foregroundStyle(Color.ink)
                        WorldShape(outline: s.outline, within: e.everyday, lines: []).frame(height: 110)
                    }
                    .padding(12)
                    .background(Color.card, in: .rect(cornerRadius: 18, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func label(_ s: WorldEdges.Stage) -> String {
        switch s {
        case .day: "Day 1"
        case .week: "After a week"
        case let .month(n): n == 1 ? "After a month" : "After \(n) months"
        case let .year(n): n == 1 ? "After a year" : "After \(n) years"
        case .now: "Now"
        }
    }
}
