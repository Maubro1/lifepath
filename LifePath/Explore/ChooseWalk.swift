import Core
import CoreLocation
import SwiftUI

/// Streets around a walk, drawn by the app itself: pale, yours in orange, the walk in dots that become a line where you have been.
struct StreetMap: View, Animatable {
    struct Frame: Equatable { var scale = 0.1, x = 0.0, y = 0.0 }   // points per metre, and the metres in the middle

    let paths: ReachPaths
    var walk: [CGPoint] = []
    var done: [CGPoint] = []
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
            draw(paths.been, .satsuma.opacity(0.38), thick)
            if walk.count > 1 { draw(line(walk), .page, 10); draw(line(walk), .satsuma, 6, [0.1, 10]) }
            if done.count > 1 { draw(line(done), .page, 10); draw(line(done), .satsuma, 6) }
        }
        .accessibilityHidden(true)
    }
}

/// A walk to a street you picked and back. Pull the line to change it.
struct ChooseWalk: View {
    let view: ExploreStore.Look
    let start: (OpenWalk) -> Void
    private let around: Around, paths: ReachPaths

    @State private var walk: Around.Walk?
    @State private var frame = StreetMap.Frame()
    @State private var finger: CGPoint?          // m
    @State private var want: CGPoint?            // the last spot asked for while a line is being worked out
    @State private var busy = false
    @State private var size = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var textSize

    init(view: ExploreStore.Look, given: Around.Walk, start: @escaping (OpenWalk) -> Void) {
        self.view = view; self.start = start
        around = view.around; paths = view.paths
        _walk = State(initialValue: given)
    }

    private var middle: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2 + 28) }
    private var line: [CGPoint] { walk.map { $0.coords.map { ReachPaths.at($0, around) } } ?? [] }
    /// Where the thumb sits: as far out as the walk goes.
    private var thumb: CGPoint? {
        if let finger { return finger }
        let l = line
        return l.first.flatMap { a in l.max { hypot($0.x - a.x, $0.y - a.y) < hypot($1.x - a.x, $1.y - a.y) } }
    }

    var body: some View {
        VStack(spacing: 0) {
            map
            card
        }
        .background(Color.page)
        .navigationTitle("Walk there")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private var map: some View {
        ZStack {
            StreetMap(paths: paths, walk: line, frame: frame, middle: middle)
            if let home = line.first {
                ZStack {
                    Circle().fill(Color.page).frame(width: 24, height: 24)
                    Circle().fill(Color.ink).frame(width: 16, height: 16)
                }
                .position(StreetMap.point(home, frame, middle))
            }
            if let thumb { Handle(text: finger == nil ? nil : walk.map { ExploreScreen.walkTime($0.length) }).position(StreetMap.point(thumb, frame, middle)) }
        }
        .allowsHitTesting(true)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 4).onChanged { pull(StreetMap.metres($0.location, frame, middle)) }.onEnded { _ in want = nil; finger = nil; settle() })
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0; settle(animated: false) }
        .clipped()
        .accessibilityElement().accessibilityLabel("The walk on the map")
    }

    private func settle(animated: Bool = true) {
        guard size.width > 0 else { return }
        let to = StreetMap.fit(line, CGSize(width: size.width - 80, height: max(100, size.height - 120)))
        withAnimation(animated && !still ? .smooth(duration: 0.45) : nil) { frame = to }
    }

    /// One line at a time, always for where the finger is by then.
    private func pull(_ p: CGPoint) {
        finger = p; want = p
        guard !busy else { return }
        busy = true
        let around = around
        Task {
            while let next = want {
                want = nil
                let spot = ReachPaths.spot(next, around)
                let w = await Task.detached(priority: .userInitiated) { around.pulled(to: spot) }.value
                if let w, w.length > 200 { walk = w }
            }
            busy = false
            if finger == nil { settle() }
        }
    }

    /// Five minutes more or less, the same way out.
    private func change(_ by: Double) {
        guard let w = walk, let t = thumb, let o = line.first else { return }
        let goal = min(max((w.length / Around.pace / 60 / 5).rounded() * 5 + by, 10), 90), way = atan2(t.x - o.x, o.y - t.y) * 180 / .pi, around = around
        busy = true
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
                roundLines(w)
                if let s = begin(w) {
                    Button("Start") { start(s) }.buttonStyle(PillButton(main: true)).disabled(finger != nil)
                } else {
                    Text("You can start this one when you're there.").font(.callout).foregroundStyle(Color.muted)
                }
            } else {
                Text("No round to walk here").font(.display(24, relativeTo: .title2)).foregroundStyle(Color.ink)
                Text("The streets here don't connect well enough on foot.").font(.callout).foregroundStyle(Color.muted)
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

    /// Ready to go when you are at its start. Position unknown: up to you.
    private func begin(_ w: Around.Walk) -> OpenWalk? {
        guard let a = w.coords.first else { return nil }
        if !DemoData.active, let here = CLLocationManager().location?.coordinate, Geo.distance(here.latitude, here.longitude, a.lat, a.lon) >= 400 { return nil }
        return OpenWalk(w, home: a)
    }
}
