import Core
import Diary
import MapKit
import SwiftUI

/// The outline on its own, for a small picture. Fits itself into its frame, north up.
struct WorldShape: View {
    let outline: [EdgeCorner]

    /// The piece of the map a frame of this size shows, as Apple's maps are drawn, so one fits right under it.
    static func frame(_ fit: [EdgeCorner], _ size: CGSize, margin: CGFloat) -> MKMapRect {
        let p = fit.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
        let a = p.map(\.x).min() ?? 0, b = p.map(\.x).max() ?? 1, c = p.map(\.y).min() ?? 0, d = p.map(\.y).max() ?? 1
        let s = max((b - a) / max(size.width - 2 * margin, 1), (d - c) / max(size.height - 2 * margin, 1), 1e-3)   // map points in a point on the screen
        return MKMapRect(x: (a + b - size.width * s) / 2, y: (c + d - size.height * s) / 2, width: size.width * s, height: size.height * s)
    }

    /// Where a place lands in a frame of this size.
    static func project(_ fit: [EdgeCorner], _ size: CGSize, margin: CGFloat) -> (Double, Double) -> CGPoint {
        let r = frame(fit, size, margin: margin), s = size.width / max(r.width, 1e-6)
        return { lat, lon in
            let p = MKMapPoint(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            return CGPoint(x: (p.x - r.minX) * s, y: (p.y - r.minY) * s)
        }
    }

    var body: some View {
        Canvas { g, size in
            let at = Self.project(outline, size, margin: 8)
            guard outline.count > 2 else {
                if let c = outline.first { let p = at(c.lat, c.lon); g.stroke(Path(ellipseIn: CGRect(x: p.x - 14, y: p.y - 14, width: 28, height: 28)), with: .color(.satsuma), lineWidth: 2.5) }
                return
            }
            let shape = Path { p in p.addLines(outline.map { at($0.lat, $0.lon) }); p.closeSubpath() }
            g.fill(shape, with: .color(.satsuma.opacity(0.14)))
            g.stroke(shape, with: .color(.satsuma), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
        }
    }
}

/// The furthest you have been, all around. The everyday world keeps its size; a journey far away is a tap further.
struct EdgesScreen: View {
    /// Read once per change of the diary: it goes through every trip.
    struct World: Sendable { var edges: WorldEdges; var lines: [(day: Date, coords: [(lat: Double, lon: Double)])]; var home: (lat: Double, lon: Double, name: String?) }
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
        return World(edges: edges, lines: trips, home: (at.lat, at.lon, home?.name))
    }

    @State private var world: World?
    @State private var loaded = false
    @State private var all = DemoData.argument("-all") != nil
    @State private var day = Date.distantPast          // the staircase stands here
    @State private var chosen: Date?                   // the day whose corner you tapped
    @State private var pull: EdgeCorner?
    @State private var from: [EdgeCorner] = []         // the band springs from this shape
    @State private var moves = 0.0
    @State private var ground: (id: String, image: UIImage)?   // the map under it
    @Environment(\.colorScheme) private var scheme
    @State private var opening: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var textSize
    private static let radius: CGFloat = 9             // room between a corner and the band

    var body: some View {
        Group {
            if let w = world {
                let page = VStack(alignment: .leading, spacing: 16) {
                    head(w)
                    picture(w).frame(minHeight: 280, maxHeight: 460)
                    if w.edges.steps.count > 1, !all { stairs(w) }
                    Spacer(minLength: 0)
                }.padding(16)
                if textSize.isAccessibilitySize { ScrollView { page } } else { page }
            } else if loaded { Text("Your first trips draw this.").foregroundStyle(Color.muted).padding(.top, 80).frame(maxHeight: .infinity, alignment: .top) } else { ProgressView().padding(.top, 80).frame(maxHeight: .infinity, alignment: .top) }
        }
        .frame(maxWidth: .infinity)
        .background(Color.page)
        .navigationTitle("The edges of your world")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: chosen)
        .task {
            guard world == nil else { return }
            let w = await Self.load()
            world = w; loaded = true
            guard let w else { return }
            day = w.edges.last
            if let n = DemoData.argument("-corner").flatMap(Int.init), w.edges.steps.indices.contains(n) { chosen = w.edges.steps[n].day; return }
            if DemoData.argument("-pull") != nil { pull = EdgeCorner(lat: w.home.lat - 0.4, lon: w.home.lon + 0.5, day: day); return }
            if let n = DemoData.argument("-back").flatMap(Int.init), w.edges.steps.indices.contains(n) { day = w.edges.steps[n].day; return }
            if !still, !all, w.edges.steps.count > 1 { grow(w) }
        }
        .onDisappear { if let w = world { stop(w) } }
    }

    /// The band grows through the days that stretched it, once.
    private func grow(_ w: World) {
        let steps = w.edges.steps
        day = steps[0].day
        opening = Task {
            for s in steps.dropFirst() {
                try? await Task.sleep(for: .seconds(1.7 / Double(steps.count)))
                if Task.isCancelled { return }
                go(to: s.day, w)
            }
            day = w.edges.last
            opening = nil
        }
    }

    private func go(to new: Date, _ w: World) {
        let a = outline(w)
        day = new
        if a != outline(w) { spring(from: a) }
    }

    private func spring(from a: [EdgeCorner]) {
        from = a
        guard !still else { return }
        withAnimation(.spring(duration: 0.45, bounce: 0.45)) { moves += 1 }
    }

    /// The band as it stands: every journey, or your everyday world on the chosen day.
    private func outline(_ w: World) -> [EdgeCorner] { all ? w.edges.all : w.edges.at(day)?.outline ?? [] }

    // MARK: - The words at the top

    @ViewBuilder private func head(_ w: World) -> some View {
        let t = words(w), row = HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(t.small).font(.callout).foregroundStyle(Color.muted)
                Text(t.large).font(.display(26, relativeTo: .title)).foregroundStyle(Color.ink).lineLimit(1).minimumScaleFactor(0.6)
            }
            Spacer()
            if t.day != nil { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted) }
        }.contentShape(.rect)
        if let d = t.day { NavigationLink(value: d) { row }.buttonStyle(.plain).accessibilityHint("Opens this day") } else { row.accessibilityElement(children: .combine) }
    }

    private func words(_ w: World) -> (small: String, large: String, day: Date?) {
        if let p = pull {
            let gap = Edges.gap(outline(w), p)
            return (gap > 0 ? "\(Self.km(gap)) past your edge" : "Inside your world", "\(distance(p, w)) from home", nil)
        }
        if let d = chosen, let c = outline(w).filter({ $0.day == d }).max(by: { away($0, w) < away($1, w) }) { return (Format.dayTitle(d), "\(distance(c, w)) \(Self.way(w.home, c))", d) }
        if all, let f = w.edges.furthest { return ("Your farthest trip", "\(distance(f, w)) from home", f.day) }
        let across = w.edges.at(day)?.across ?? 0, past = day < w.edges.last && opening == nil
        return (past ? Format.dayTitle(day) : w.edges.furthest == nil ? "Everywhere you have been" : "Your everyday world",
                across < 100 ? "One place" : "\(Self.km(across)) across", past && w.lines.contains { $0.day == day } ? day : nil)
    }

    private func away(_ c: EdgeCorner, _ w: World) -> Double { Geo.distance(c.lat, c.lon, w.home.lat, w.home.lon) }
    private func distance(_ c: EdgeCorner, _ w: World) -> String { Self.km(away(c, w)) }
    private static func km(_ m: Double) -> String {
        if m < 950 { return "\(Int((m / 10).rounded()) * 10) m" }
        return "\((m / 1000).formatted(.number.precision(.fractionLength(m < 9950 ? 1 : 0)))) km"
    }
    private static func way(_ a: (lat: Double, lon: Double, name: String?), _ b: EdgeCorner) -> String {
        let p = a.lat * .pi / 180, q = b.lat * .pi / 180, d = (b.lon - a.lon) * .pi / 180
        let r = atan2(sin(d) * cos(q), cos(p) * sin(q) - sin(p) * cos(q) * cos(d))
        return ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"][(Int((r / .pi * 4).rounded()) + 8) % 8]
    }

    // MARK: - The picture

    private func picture(_ w: World) -> some View {
        let now = outline(w), home = EdgeCorner(lat: w.home.lat, lon: w.home.lon, day: w.edges.first)
        let whole = (all ? w.edges.all : w.edges.everyday) + [home]   // the frame stays while the band moves
        return GeometryReader { g in
            let size = g.size, fit = Self.roomy(whole), at = WorldShape.project(fit, size, margin: 60), rect = WorldShape.frame(fit, size, margin: 60)
            let id = "\(Int(rect.minX)) \(Int(rect.minY)) \(Int(rect.width)) \(size.width) \(size.height) \(scheme)", map = ground?.id == id ? ground?.image : nil
            let shape = pull.map { Edges.pulled(now, to: $0) } ?? now
            ZStack {
                if let map { Image(uiImage: map).resizable().transition(.opacity).accessibilityHidden(true) }
                Rings(home: at(home.lat, home.lon), metre: Self.scale(home, at), band: now.map { at($0.lat, $0.lon) })
                Band(from: (from.isEmpty ? shape : from).map { at($0.lat, $0.lon) }, to: shape.map { at($0.lat, $0.lon) }, start: moves - 1, now: moves, radius: Self.radius)
                if !all { trails(w, at) }
                marks(w, now, home, at, size)
            }
            .task(id: id) {
                guard size.width > 50, size.height > 50, let image = await DaySnapshot.map(rect, dark: scheme == .dark, size: size), !Task.isCancelled else { return }
                withAnimation(still ? nil : .smooth) { ground = (id, image) }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 8).onChanged { v in
                guard !all, !now.isEmpty else { return }
                stop(w); chosen = nil
                let p = CGPoint(x: min(max(v.location.x, 14), size.width - 14), y: min(max(v.location.y, 14), size.height - 14))
                let c = MKMapPoint(x: rect.minX + p.x / size.width * rect.width, y: rect.minY + p.y / size.height * rect.height).coordinate
                pull = EdgeCorner(lat: c.latitude, lon: c.longitude, day: day)
            }.onEnded { _ in
                guard let p = pull else { return }
                pull = nil
                spring(from: Edges.pulled(now, to: p))
            })
            .onTapGesture { p in
                guard !all else { return }
                stop(w)
                let near = now.map { c in (c: c, off: hypot(at(c.lat, c.lon).x - p.x, at(c.lat, c.lon).y - p.y)) }.min { $0.off < $1.off }
                withAnimation(still ? nil : .snappy) { chosen = near.flatMap { $0.off < 34 && $0.c.day != chosen ? $0.c.day : nil } }
            }
        }
        .background(Color.card, in: .rect(cornerRadius: 28, style: .continuous))
        .clipShape(.rect(cornerRadius: 28, style: .continuous))
        .overlay(alignment: .bottom) {
            if w.edges.furthest != nil {
                Button(all ? "Everyday world" : "Farther trips") { stop(w); withAnimation(still ? nil : .smooth) { all.toggle(); chosen = nil; from = [] } }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                    .buttonStyle(.plain).padding(.horizontal, 16).frame(minHeight: 44).background(Color.page, in: .capsule).padding(12)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Stops the opening where it would have ended.
    private func stop(_ w: World) { if let o = opening { o.cancel(); opening = nil; from = []; day = w.edges.last } }

    /// One place still gets a map around it, 3 km wide.
    private static func roomy(_ o: [EdgeCorner]) -> [EdgeCorner] {
        guard let c = o.last, !o.contains(where: { Geo.distance($0.lat, $0.lon, c.lat, c.lon) > 1500 }) else { return o }
        return o + [(-1500.0, 0.0), (1500, 0), (0, -1500), (0, 1500)].map { let q = Geo.offset(lat: c.lat, lon: c.lon, north: $0.0, east: $0.1); return EdgeCorner(lat: q.lat, lon: q.lon, day: c.day) }
    }

    /// Points on the screen per metre around home.
    private static func scale(_ h: EdgeCorner, _ at: (Double, Double) -> CGPoint) -> Double { abs(at(h.lat + 0.1, h.lon).y - at(h.lat, h.lon).y) / 11_119.5 }

    private func trails(_ w: World, _ at: @escaping (Double, Double) -> CGPoint) -> some View {
        let hot = chosen ?? (day < w.edges.last && opening == nil ? day : nil), before = chosen.flatMap { c in w.edges.steps.last { $0.day < c }?.outline }
        return Canvas { g, _ in
            var trail = Path(), orange = Path()
            for l in w.lines where l.day <= day && l.coords.count > 1 {
                let p = l.coords.map { at($0.lat, $0.lon) }
                if l.day == hot { orange.addLines(p) } else { trail.addLines(p) }
            }
            g.stroke(trail, with: .color(.ink.opacity(0.5)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            if let before { g.stroke(Path { p in p.addLines(before.map { at($0.lat, $0.lon) }); p.closeSubpath() }, with: .color(.ink.opacity(0.55)), style: StrokeStyle(lineWidth: 1.6, dash: [4, 5])) }
            g.stroke(orange, with: .color(.satsuma), style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder private func marks(_ w: World, _ now: [EdgeCorner], _ home: EdgeCorner, _ at: @escaping (Double, Double) -> CGPoint, _ size: CGSize) -> some View {
        let o = at(home.lat, home.lon)
        if let p = pull {
            let q = at(p.lat, p.lon)
            Path { $0.move(to: o); $0.addLine(to: q) }.stroke(Color.ink.opacity(0.5), lineWidth: 1.2).accessibilityHidden(true)
            Circle().fill(Color.ink).frame(width: 14, height: 14).position(q).accessibilityHidden(true)
        }
        ForEach(Array(dots(now, at).enumerated()), id: \.offset) { _, c in
            let on = c.day == chosen
            Circle().fill(Color.satsuma).frame(width: on ? 15 : 9, height: on ? 15 : 9).position(at(c.lat, c.lon))
                .accessibilityElement().accessibilityLabel("\(Format.dayTitle(c.day)), \(distance(c, w)) \(Self.way(w.home, c))").accessibilityAddTraits(.isButton)
                .accessibilityAction { chosen = on ? nil : c.day }
        }
        Circle().fill(Color.ink).frame(width: 11, height: 11).position(o).accessibilityHidden(true)
        Text(w.home.name ?? "Home").font(.footnote.weight(.semibold)).foregroundStyle(Color.ink).lineLimit(1).frame(maxWidth: 170)
            .shadow(color: .card, radius: 2).shadow(color: .card, radius: 2)
            .position(x: min(max(o.x, 60), size.width - 60), y: o.y + (o.y > size.height - 90 ? -20 : 20)).accessibilityHidden(true)
    }

    /// Corners with room of their own, the furthest first.
    private func dots(_ o: [EdgeCorner], _ at: (Double, Double) -> CGPoint) -> [EdgeCorner] {
        guard let w = world, o.count > 1 else { return [] }
        var out: [EdgeCorner] = []
        for c in o.sorted(by: { ($0.day == chosen ? 1 : 0, away($0, w)) > ($1.day == chosen ? 1 : 0, away($1, w)) }) {
            let p = at(c.lat, c.lon)
            if out.allSatisfy({ let q = at($0.lat, $0.lon); return hypot(p.x - q.x, p.y - q.y) > 26 }) { out.append(c) }
        }
        return out
    }

    // MARK: - The staircase

    /// How wide your world was, day by day. Slide along it to go back in time.
    private func stairs(_ w: World) -> some View {
        let e = w.edges, days = max(1, (e.last.timeIntervalSince(e.first) / 86_400).rounded()), top = max(e.steps.last?.across ?? 1, 1)
        return VStack(spacing: 6) {
            GeometryReader { g in
                let wide = g.size.width - 24, base = g.size.height
                let x = { (d: Date) in 12 + wide * min(max(d.timeIntervalSince(e.first) / 86_400 / days, 0), 1) }, y = { (a: Double) in base - 4 - (base - 18) * a / top }
                let line = { (to: Date) in Path { p in
                    p.move(to: CGPoint(x: x(e.steps[0].day), y: base))
                    var last = 0.0
                    for s in e.steps where s.day <= to { p.addLine(to: CGPoint(x: x(s.day), y: y(last))); p.addLine(to: CGPoint(x: x(s.day), y: y(s.across))); last = s.across }
                    p.addLine(to: CGPoint(x: x(max(to, e.steps[0].day)), y: y(last)))
                } }
                let shut = { (to: Date) in var p = line(to); p.addLine(to: CGPoint(x: x(max(to, e.steps[0].day)), y: base)); p.closeSubpath(); return p }
                let knob = CGPoint(x: x(day), y: y(e.at(day)?.across ?? 0))
                shut(e.last).fill(Color.inset)
                shut(day).fill(Color.page.mix(with: .satsuma, by: 0.3))
                line(day).stroke(Color.satsuma, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                if let c = chosen { Circle().fill(Color.satsuma).frame(width: 10, height: 10).position(x: x(c), y: y(e.at(c)?.across ?? 0)) }
                Circle().fill(Color.satsuma).stroke(Color.page, lineWidth: 3).frame(width: 18, height: 18).position(knob)
                Color.clear.contentShape(.rect).gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    stop(w); chosen = nil; all = false
                    let n = (min(max((v.location.x - 12) / wide, 0), 1) * days).rounded()
                    let new = n == days ? e.last : Calendar.current.date(byAdding: .day, value: Int(n), to: e.first) ?? e.last
                    if new != day { go(to: new, w) }
                })
            }
            .frame(height: 84)
            HStack { Text(e.first.formatted(Calendar.current.isDate(e.first, equalTo: Date(), toGranularity: .year) ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())); Spacer(); Text("Today") }
                .font(.caption).foregroundStyle(Color.muted).padding(.horizontal, 12)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: e.at(day)?.day)
        .accessibilityElement()
        .accessibilityLabel("Your world on a day")
        .accessibilityValue("\(Format.dayTitle(day)), \(Self.km(e.at(day)?.across ?? 0)) across")
        .accessibilityAdjustableAction { d in   // from stretch to stretch
            stop(w); chosen = nil
            if d == .increment { go(to: e.steps.first { $0.day > day }?.day ?? e.last, w) } else { go(to: e.steps.last { $0.day < day }?.day ?? day, w) }
        }
    }
}

/// An elastic band around its corners, springing from one shape to the next.
private struct Band: View, Animatable {
    let from, to: [CGPoint]
    let start: Double     // the count before this move
    var now: Double       // runs from start to start + 1, and a little past it on the rebound
    let radius: CGFloat
    nonisolated var animatableData: Double { get { now } set { now = newValue } }

    var body: some View {
        Canvas { g, _ in
            let k = max(0, now - start), shape = Path { p in
                let c = k == 1 || from == to ? to : Self.between(from, to, k)
                guard let f = c.first else { return }
                p.addLines(c)
                if c.count == 1 { p.addLine(to: CGPoint(x: f.x + 0.01, y: f.y)) } else { p.closeSubpath() }
            }
            guard !shape.isEmpty else { return }
            let inner = StrokeStyle(lineWidth: 2 * radius - 3.6, lineCap: .round, lineJoin: .round)
            // Only a ring and a thin wash of orange: the map stays readable inside.
            g.drawLayer { l in
                l.stroke(shape, with: .color(.satsuma), style: StrokeStyle(lineWidth: 2 * radius + 3.6, lineCap: .round, lineJoin: .round))
                l.blendMode = .destinationOut
                l.stroke(shape, with: .color(.black), style: inner)
                l.fill(shape, with: .color(.black))
            }
            g.opacity = 0.13
            g.drawLayer { l in l.stroke(shape, with: .color(.satsuma), style: inner); l.fill(shape, with: .color(.satsuma)) }
        }
        .accessibilityHidden(true)
    }

    /// Both shapes seen from a spot inside the smaller one, blended along each direction.
    static func between(_ a: [CGPoint], _ b: [CGPoint], _ k: Double) -> [CGPoint] {
        func whole(_ p: [CGPoint]) -> [CGPoint] { p.count > 2 ? p : p.flatMap { [CGPoint(x: $0.x - 2, y: $0.y - 2), CGPoint(x: $0.x + 2, y: $0.y - 2), CGPoint(x: $0.x + 2, y: $0.y + 2), CGPoint(x: $0.x - 2, y: $0.y + 2)] } }
        guard !a.isEmpty, !b.isEmpty else { return b }
        let a = whole(a), b = whole(b)
        func area(_ p: [CGPoint]) -> Double { abs(p.indices.reduce(0.0) { let q = p[$1], r = p[($1 + 1) % p.count]; return $0 + q.x * r.y - r.x * q.y }) }
        let small = area(a) < area(b) ? a : b, n = Double(small.count)
        let c = CGPoint(x: small.reduce(0) { $0 + $1.x } / n, y: small.reduce(0) { $0 + $1.y } / n)
        func reach(_ p: [CGPoint], _ x: Double, _ y: Double) -> Double {
            var most = 0.0
            for i in p.indices {
                let q = p[i], r = p[(i + 1) % p.count], ex = r.x - q.x, ey = r.y - q.y, z = x * ey - y * ex
                guard abs(z) > 1e-9 else { continue }
                let t = ((q.x - c.x) * ey - (q.y - c.y) * ex) / z, u = ((q.x - c.x) * y - (q.y - c.y) * x) / z
                if t > 0, u >= -1e-6, u <= 1 + 1e-6 { most = max(most, t) }
            }
            return most
        }
        var angles: [Double] = (0..<72).map { Double($0) * .pi / 36 - .pi }
        for p in a + b { angles.append(Double(atan2(p.y - c.y, p.x - c.x))) }
        angles.sort()
        return angles.map { z in
            let x = cos(z), y = sin(z), from = reach(a, x, y), r = max(0, from + (reach(b, x, y) - from) * k)
            return CGPoint(x: c.x + x * r, y: c.y + y * r)
        }
    }
}

/// Circles around home that give the scale, their distance written where the band is not.
private struct Rings: View {
    let home: CGPoint
    let metre: Double          // points per metre
    let band: [CGPoint]

    var body: some View {
        Canvas { g, size in
            let shape = Path { p in p.addLines(band); p.closeSubpath() }
            for e in 2...7 { for n in [1.0, 2, 5] {
                let m = n * pow(10, Double(e)), r = m * metre
                guard r > 56, r < 300 else { continue }
                g.stroke(Path(ellipseIn: CGRect(x: home.x - r, y: home.y - r, width: 2 * r, height: 2 * r)), with: .color(.muted.opacity(0.45)), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1, 5]))
                let text = g.resolve(Text(m < 1000 ? "\(Int(m)) m" : "\(Int(m / 1000).formatted()) km").font(.caption).foregroundStyle(Color.muted)), t = text.measure(in: size)
                let spots = [CGPoint(x: home.x, y: home.y - r), CGPoint(x: home.x, y: home.y + r), CGPoint(x: home.x + r, y: home.y), CGPoint(x: home.x - r, y: home.y)]
                let free = spots.first { s in
                    let box = CGRect(x: s.x - t.width / 2 - 4, y: s.y - t.height / 2 - 2, width: t.width + 8, height: t.height + 4)
                    return CGRect(origin: .zero, size: size).insetBy(dx: 10, dy: 10).contains(box) && ![CGPoint(x: box.minX, y: s.y), CGPoint(x: box.maxX, y: s.y), CGPoint(x: s.x, y: box.minY), CGPoint(x: s.x, y: box.maxY), s].contains { shape.contains($0) }
                }
                if let s = free {
                    g.fill(Path(CGRect(x: s.x - t.width / 2 - 3, y: s.y - t.height / 2, width: t.width + 6, height: t.height)), with: .color(.card))
                    g.draw(text, at: s)
                }
            } }
        }
        .accessibilityHidden(true)
    }
}
