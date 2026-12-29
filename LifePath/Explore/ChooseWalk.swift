import Core
import CoreLocation
import SwiftUI

/// Streets around a walk, drawn by the app itself: pale, yours in orange, the walk in dots that become a line where you have been.
struct StreetMap: View, Animatable {
    struct Frame: Equatable { var scale = 0.1, x = 0.0, y = 0.0 }   // points per metre, and the metres in the middle

    let paths: ReachPaths
    var walk: [CGPoint] = []
    var done: [CGPoint] = []
    var others: [[CGPoint]] = []
    var trips: [(line: [CGPoint], wide: CGFloat)] = []
    var frame: Frame
    let middle: CGPoint
    nonisolated var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(frame.scale, AnimatablePair(frame.x, frame.y)) }
        set { frame.scale = newValue.first; frame.x = newValue.second.first; frame.y = newValue.second.second }
    }

    func point(_ p: CGPoint) -> CGPoint { Self.point(p, frame, middle) }
    static func point(_ p: CGPoint, _ f: Frame, _ middle: CGPoint) -> CGPoint { CGPoint(x: middle.x + (p.x - f.x) * f.scale, y: middle.y + (p.y - f.y) * f.scale) }
    static func metres(_ p: CGPoint, _ f: Frame, _ middle: CGPoint) -> CGPoint { CGPoint(x: f.x + (p.x - middle.x) / f.scale, y: f.y + (p.y - middle.y) / f.scale) }

    /// All of it inside `room`.
    static func fit(_ points: [CGPoint], _ room: CGSize) -> Frame {
        guard let a = points.map(\.x).min(), let b = points.map(\.x).max(), let c = points.map(\.y).min(), let d = points.map(\.y).max() else { return Frame() }
        return Frame(scale: min(Double(room.width) / max(b - a, 300), Double(room.height) / max(d - c, 300)), x: (a + b) / 2, y: (c + d) / 2)
    }

    var body: some View {
        Canvas { g, size in
            let to = CGAffineTransform(a: frame.scale, b: 0, c: 0, d: frame.scale, tx: middle.x - frame.x * frame.scale, ty: middle.y - frame.y * frame.scale)
            func draw(_ p: Path, _ c: Color, _ w: CGFloat, _ dash: [CGFloat] = []) {
                g.stroke(p.applying(to), with: .color(c), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round, dash: dash))
            }
            func line(_ p: [CGPoint]) -> Path { Path { $0.addLines(p) } }
            let thick = min(max(frame.scale * 12, 1), 5)
            draw(paths.all, .muted.opacity(0.28), thick)
            draw(paths.been, .satsuma.opacity(trips.isEmpty ? 0.38 : 0.2), thick)
            for t in trips { draw(line(t.line), .satsuma.opacity(0.55), t.wide) }
            for o in others { draw(line(o), .muted.opacity(0.75), 4, [0.1, 9]) }
            if walk.count > 1 { draw(line(walk), .page, 10); draw(line(walk), .satsuma, 6, [0.1, 10]) }
            if done.count > 1 { draw(line(done), .page, 10); draw(line(done), .satsuma, 6) }
        }
        .accessibilityHidden(true)
    }
}

/// A round past what is new, or another way for a trip you make often. One gesture for both: pull the line.
struct ChooseWalk: View {
    let view: ExploreStore.Look
    let from: ExploreStore.Spot?
    let ways: Bool
    let start: (OpenWalk) -> Void
    private let around: Around, paths: ReachPaths
    private let trips: [(line: [CGPoint], wide: CGFloat)]

    @State private var walk: Around.Walk?
    @State private var others: [Around.Walk] = []
    @State private var frame = StreetMap.Frame()
    @State private var finger: CGPoint?          // m
    @State private var want: CGPoint?            // the last spot asked for while a line is being worked out
    @State private var busy = false
    @State private var size = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var textSize

    init(view: ExploreStore.Look, from: ExploreStore.Spot?, ways: Bool, given: Around.Walk?, start: @escaping (OpenWalk) -> Void) {
        self.view = view; self.from = from; self.ways = ways; self.start = start
        let a = ways ? view.between?.around ?? view.around : view.around
        around = a
        paths = ways ? view.between?.paths ?? view.paths : view.paths
        trips = ways ? (view.ways?.ways ?? []).reversed().flatMap { w in w.lines.suffix(3).map { ($0.map { ReachPaths.at($0, a) }, min(9, 2 + CGFloat(w.count).squareRoot())) } } : []
        let first = given ?? view.rounds.first
        _walk = State(initialValue: ways ? view.untaken : first)
        _others = State(initialValue: ways || given != nil ? [] : Array(view.rounds.dropFirst()))
    }

    private var middle: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2 + (ways ? -8 : 28)) }   // the names of both ends hang under them
    private var line: [CGPoint] { walk.map { $0.coords.map { ReachPaths.at($0, around) } } ?? [] }
    /// Where the thumb sits: as far out as the walk goes, or halfway along another way.
    private var thumb: CGPoint? {
        if let finger { return finger }
        let l = line
        guard let a = l.first, let b = l.last else { return nil }
        func off(_ p: CGPoint) -> Double {
            guard ways else { return hypot(p.x - a.x, p.y - a.y) }
            let d = max(hypot(b.x - a.x, b.y - a.y), 1)
            return abs((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) / d
        }
        return l.max { off($0) < off($1) }
    }

    var body: some View {
        VStack(spacing: 0) {
            map
            card
        }
        .background(Color.page)
        .navigationTitle(ways ? "Your ways" : "A walk past what's new")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private var map: some View {
        ZStack {
            StreetMap(paths: paths, walk: line, others: others.map { $0.coords.map { ReachPaths.at($0, around) } }, trips: trips, frame: frame, middle: middle)
            ForEach(ends.indices, id: \.self) { i in
                let e = ends[i], p = StreetMap.point(e.at, frame, middle)
                ZStack {
                    Circle().fill(Color.page).frame(width: 24, height: 24)
                    Circle().fill(Color.ink).frame(width: 16, height: 16)
                }
                .overlay(alignment: .top) {
                    if ways { Text(e.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink).lineLimit(1).frame(maxWidth: 150).fixedSize().padding(.horizontal, 10).padding(.vertical, 4).background(Color.page, in: .capsule).offset(y: 28) }
                }
                .position(p)
            }
            if let thumb { Handle(text: finger == nil ? nil : walk.map { ExploreScreen.walkTime($0.length) }).position(StreetMap.point(thumb, frame, middle)) }
        }
        .allowsHitTesting(true)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 4).onChanged { pull(StreetMap.metres($0.location, frame, middle)) }.onEnded { _ in want = nil; finger = nil; settle() })
        .onTapGesture { tap($0) }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0; settle(animated: false) }
        .clipped()
        .accessibilityElement().accessibilityLabel(ways ? "Your ways on the map" : "The walk on the map")
    }

    private var ends: [(at: CGPoint, name: String)] {
        guard ways, let u = view.ways else { return line.first.map { [($0, from?.name ?? "")] } ?? [] }
        return [(ReachPaths.at(u.home, around), from?.name ?? "Here"), (ReachPaths.at(u.to, around), view.toName ?? "There")]
    }

    private func settle(animated: Bool = true) {
        guard size.width > 0 else { return }
        let all = line + ends.map(\.at) + trips.flatMap(\.line) + others.flatMap { $0.coords.map { ReachPaths.at($0, around) } }
        let to = StreetMap.fit(all, CGSize(width: size.width - 80, height: max(100, size.height - (ways ? 140 : 120))))
        withAnimation(animated && !still ? .smooth(duration: 0.45) : nil) { frame = to }
    }

    /// One line at a time, always for where the finger is by then.
    private func pull(_ p: CGPoint) {
        guard !ways || view.between != nil else { return }
        finger = p; want = p; others = []
        guard !busy else { return }
        busy = true
        let around = around, u = ways ? view.ways : nil
        Task {
            while let next = want {
                want = nil
                let spot = ReachPaths.spot(next, around)
                let w = await Task.detached(priority: .userInitiated) { u.map { around.way(from: $0.home, to: $0.to, through: spot) } ?? around.pulled(to: spot) }.value
                if let w, w.length > 200 { walk = w }
            }
            busy = false
            if finger == nil { settle() }
        }
    }

    private func tap(_ p: CGPoint) {
        func off(_ w: Around.Walk) -> Double { w.coords.map { let q = StreetMap.point(ReachPaths.at($0, around), frame, middle); return hypot(q.x - p.x, q.y - p.y) }.min() ?? .infinity }
        guard let i = others.indices.min(by: { off(others[$0]) < off(others[$1]) }), off(others[i]) < 30, let now = walk else { return }
        walk = others[i]; others[i] = now
    }

    /// Five minutes more or less, the same way out.
    private func change(_ by: Double) {
        guard let w = walk, let t = thumb, let o = line.first else { return }
        let goal = min(max((w.length / Around.pace / 60 / 5).rounded() * 5 + by, 10), 90), way = atan2(t.x - o.x, o.y - t.y) * 180 / .pi, around = around
        others = []; busy = true
        Task {
            let found = await Task.detached(priority: .userInitiated) { around.walk(minutes: goal, bearing: (way + 360).truncatingRemainder(dividingBy: 360)) ?? around.walk(minutes: goal) }.value
            busy = false
            if let found { walk = found; settle() }
        }
    }

    // MARK: - The card

    private var card: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let w = walk {
                if ways { waysLines(w) } else { roundLines(w) }
                if let s = begin(w) {
                    Button("Start") { start(s) }.buttonStyle(PillButton(main: true)).disabled(finger != nil)
                } else {
                    Text("You can start this one when you're there.").font(.callout).foregroundStyle(Color.muted)
                }
            } else {
                Text(ways ? waysCount : "No round to walk here").font(.display(24, relativeTo: .title2)).foregroundStyle(Color.ink)
                Text(ways ? "No other way that isn't much longer." : "The streets here don't connect well enough on foot.").font(.callout).foregroundStyle(Color.muted)
            }
        }
        .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: .rect(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous))
        .background(Color.card.padding(.top, 60).ignoresSafeArea(edges: .bottom))
    }

    private func roundLines(_ w: Around.Walk) -> some View {
        let back = Date().addingTimeInterval(w.length / Around.pace), sun = Daylight.now(around.lat, around.lon)
        let late = sun.left.map { w.length / Around.pace > $0 } ?? false
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                step("minus", "Shorter") { change(-5) }
                Text(ExploreScreen.walkTime(w.length)).font(.display(28, relativeTo: .title)).monospacedDigit().foregroundStyle(Color.ink).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity)
                step("plus", "Longer") { change(5) }
            }
            VStack(spacing: 2) {
                Text(w.new > 50 ? "\(Format.distance(w.new)) new to you" : "Streets you know").font(.headline).foregroundStyle(Color.ink)
                Text("Back about \(back.formatted(date: .omitted, time: .shortened))\(late ? ", after sunset" : "")").font(.callout).foregroundStyle(Color.muted)
            }
            .frame(maxWidth: .infinity).multilineTextAlignment(.center)
        }
    }

    private func step(_ icon: String, _ label: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) { Image(systemName: icon).font(.headline).foregroundStyle(Color.ink).frame(width: 48, height: 48).background(Color.inset, in: .circle) }
            .buttonStyle(.plain).disabled(busy).accessibilityLabel(label)
    }

    private var waysCount: String { view.ways.map { "\($0.ways[0].count) of \($0.count) times the same way" } ?? "" }

    private func waysLines(_ w: Around.Walk) -> some View {
        let more = w.length - usual
        return VStack(alignment: .leading, spacing: 4) {
            Text(more > 50 ? "\(Format.distance(more)) longer" : more < -50 ? "\(Format.distance(-more)) shorter" : "Just as far").font(.display(28, relativeTo: .title)).foregroundStyle(Color.ink)
            Text(w.new > 50 ? "\(Format.distance(w.new)) new to you" : "Streets you know").font(.headline).foregroundStyle(Color.ink)
            Text(waysCount).font(.callout).foregroundStyle(Color.muted)
        }
    }

    /// How long your usual way is: the middle one of those trips.
    private var usual: Double {
        let l = (view.ways?.ways.first?.lines ?? []).map { l in zip(l, l.dropFirst()).reduce(0.0) { $0 + Geo.distance($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon) } }.sorted()
        return l.isEmpty ? 0 : l[l.count / 2]
    }

    /// Ready to go when you are at its start, for another way at either end. Position unknown: up to you.
    private func begin(_ w: Around.Walk) -> OpenWalk? {
        guard let a = w.coords.first, let b = w.coords.last else { return nil }
        let here = DemoData.active ? nil : CLLocationManager().location?.coordinate
        guard let here else { return OpenWalk(w, home: a) }
        func close(_ p: (lat: Double, lon: Double)) -> Bool { Geo.distance(here.latitude, here.longitude, p.lat, p.lon) < 400 }
        if close(a) { return OpenWalk(w, home: a) }
        return ways && close(b) ? OpenWalk(w.reversed, home: b) : nil
    }
}
