import Core
import CoreLocation
import SwiftUI

/// A round past a spot, as long as you like. Tap another spot and it goes there.
struct ChooseWalk: View {
    let view: ExploreStore.Look
    let start: (OpenWalk) -> Void

    @State private var spot: (lat: Double, lon: Double)
    @State private var minutes: Int?
    @State private var least = 10
    @State private var rounds: [Around.Walk] = []
    @State private var shown = 0
    @State private var none = false
    @State private var fitted = 0                // goes up when the map has to show the whole round again
    @State private var card: CGFloat = 260
    @Environment(\.accessibilityReduceMotion) private var still
    private static let most = 150

    init(view: ExploreStore.Look, to: (lat: Double, lon: Double), start: @escaping (OpenWalk) -> Void) {
        self.view = view; self.start = start
        _spot = State(initialValue: to)
    }

    private var around: Around { view.around }
    private var walk: Around.Walk? { rounds.isEmpty ? nil : rounds[shown % rounds.count] }
    private var place: String { "\(spot.lat) \(spot.lon)" }

    var body: some View {
        ExploreMap(look: view, round: walk?.coords ?? [], spot: CLLocationCoordinate2D(latitude: spot.lat, longitude: spot.lon),
                   frame: (ExploreMap.holding((walk?.coords ?? []) + [spot, (around.lat, around.lon)]), "\(fitted)"), below: card) { c in
            let to = (lat: c.latitude, lon: c.longitude)
            guard Geo.distance(to.lat, to.lon, around.lat, around.lon) < around.radius else { return }
            minutes = nil; spot = to
        }
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            FloatingCard { said }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { card = $0 }
        }
        .navigationTitle("Your round")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarVisibility(.hidden, for: .tabBar)
        .task(id: place) { await open() }
        .task(id: "\(place) \(minutes ?? 0)") { await find() }
        .sensoryFeedback(.selection, trigger: place)
    }

    @ViewBuilder private var said: some View {
        if let w = walk, let minutes {
            VStack(alignment: .leading, spacing: 4) {
                Text(Format.time((w.length / Around.pace / 300).rounded() * 300)).font(.display(28, relativeTo: .title)).monospacedDigit().foregroundStyle(Color.ink).contentTransition(.numericText())
                Text(line(w)).foregroundStyle(Color.ink)
                Text(back(w)).foregroundStyle(Color.muted)
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            if least < Self.most {
                MinuteRuler(minutes: Binding(get: { minutes }, set: { v in self.minutes = v }), range: least...Self.most, step: 5)
            }
            HStack(spacing: 10) {
                if let s = begin(w) { Button("Start") { start(s) }.buttonStyle(PillButton(main: true)) }
                if rounds.count > 1 {
                    Button("Another round") { withAnimation(still ? nil : .snappy) { shown += 1 }; fitted += 1 }.buttonStyle(PillButton(main: false))
                }
            }
            if begin(w) == nil { Text("You can start this one when you’re there.").font(.footnote).foregroundStyle(Color.muted) }
        } else if none {
            Text("No round to walk here").font(.display(24, relativeTo: .title2)).foregroundStyle(Color.ink)
            Text("The streets there don’t connect well enough on foot. Tap another spot.").font(.callout).foregroundStyle(Color.muted)
        } else {
            ProgressView("Finding a nice round").frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    private func line(_ w: Around.Walk) -> String {
        let name = around.block(near: spot, within: 80).flatMap { around.blocks[$0].name }, share = Int((w.new / max(w.length, 1) * 20).rounded()) * 5
        return [name.map { "Past \($0)" }, Format.distance(w.length), share > 0 ? "\(share)% new to you" : "all streets you know"].compactMap { $0 }.joined(separator: ", ")
    }

    private func back(_ w: Around.Walk) -> String {
        let now = Daylight.now(around.lat, around.lon), home = now.now.addingTimeInterval(w.length / Around.pace), dark = now.left.map { w.length / Around.pace > $0 } ?? false
        return "Back about \(home.formatted(date: .omitted, time: .shortened))\(dark ? ", after dark" : "")"
    }

    /// What is possible there, and a length to begin with.
    private func open() async {
        let a = around, p = spot
        let m = await Task.detached(priority: .userInitiated) { a.least(past: p) }.value
        guard !Task.isCancelled else { return }
        guard let m else { rounds = []; none = true; return }
        none = false; least = min(m, Self.most)
        minutes = min(least + 10, Self.most)
        fitted += 1
    }

    private func find() async {
        guard let want = minutes else { return }
        let a = around, p = spot
        let found = await Task.detached(priority: .userInitiated) { () -> [Around.Walk] in
            // Where no round is exactly that long, the nearest length there is.
            for off in [0, 5, -5, 10, -10, 15, -15, 25, -25, 40, -40] where want + off >= 10 {
                if Task.isCancelled { return [] }
                let r = a.rounds(past: p, minutes: Double(want + off), most: 3)
                if !r.isEmpty { return r }
            }
            return a.pulled(to: p).map { [$0] } ?? []
        }.value
        guard !Task.isCancelled else { return }
        let first = rounds.isEmpty
        withAnimation(still ? nil : .snappy) { rounds = found; shown = 0 }
        none = found.isEmpty
        // Once the ruler rests, the whole round comes into view.
        if !first { try? await Task.sleep(for: .seconds(0.35)) }
        if !Task.isCancelled { fitted += 1 }
    }

    /// Ready to go when you are at its start. Position unknown: up to you.
    private func begin(_ w: Around.Walk) -> OpenWalk? {
        guard let a = w.coords.first else { return nil }
        if !DemoData.active, let here = CLLocationManager().location?.coordinate, Geo.distance(here.latitude, here.longitude, a.lat, a.lon) >= 400 { return nil }
        return OpenWalk(w, home: a)
    }
}
