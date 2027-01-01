import Core
import CoreLocation
import MapKit
import SwiftUI

/// Explore: what you can do from where you are. One map you can move, one card that says what you see.
struct ExploreScreen: View {
    enum Lens: String, CaseIterable, Identifiable { case near = "Nearby", side = "Unseen side", dark = "Before dark"; var id: String { rawValue } }

    @State private var store = ExploreStore.shared
    @State private var lens = Lens.near
    @State private var chosenLens = false
    @State private var minutes = 10             // Nearby, 3 to 30
    @State private var leave: Date?             // Before dark: when you go, nil is now
    @State private var to: Target?
    @State private var walking: OpenWalk?
    @State private var random: Set<String> = []
    @State private var card: CGFloat = 260
    @State private var rested = 0               // goes up when the map has to fit again
    @Environment(\.accessibilityReduceMotion) private var still

    private struct Target: Hashable { var lat, lon: Double }

    var body: some View {
        NavigationStack {
            ZStack {
                if let v = store.view {
                    ExploreMap(look: v, shade: shade(v), side: lens == .side ? v.side : nil, frame: (area(v), "\(v.around.lat) \(v.around.lon) \(lens) \(rested)"), below: card) { c in
                        // Any spot is somewhere to walk to.
                        guard Geo.distance(c.latitude, c.longitude, v.around.lat, v.around.lon) < v.around.radius else { return }
                        to = Target(lat: c.latitude, lon: c.longitude)
                    }
                    .ignoresSafeArea()
                } else { Color(UIColor(Palette.fog)).opacity(0.6).ignoresSafeArea() }
            }
            .overlay(alignment: .top) {
                LinearGradient(colors: [.page.opacity(0.85), .page.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 20).ignoresSafeArea(edges: .top).allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) { if let spot = store.chosen { chooser(spot).padding(.leading, 12).padding(.top, 6) } }
            .overlay(alignment: .bottom) {
                FloatingCard {
                    Picker("Look at", selection: Binding(get: { lens }, set: { look($0) })) { ForEach(Lens.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).controlSize(.large)
                    if let v = store.view { said(v) } else if store.loading {
                        ProgressView("Looking at your streets").frame(maxWidth: .infinity, minHeight: 120)
                    } else { empty }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { card = $0 }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationTitle("Explore")
            .navigationDestination(item: $to) { t in
                if let v = store.view { ChooseWalk(view: v, to: (t.lat, t.lon)) { walking = $0 } }
            }
        }
        .onAppear {
            store.refresh()
            if walking == nil { walking = OpenWalk.load() }
            if let l = DemoData.argument("-lens").flatMap(Int.init) { lens = Lens.allCases[l]; chosenLens = true }
        }
        .onChange(of: store.view != nil, initial: true) { _, there in
            guard there, let v = store.view else { return }
            random = []; leave = nil; rested += 1
            if !chosenLens, let left = light(v).left, left > 1200, left < 9000 { lens = .dark }   // the last light of the day comes first
            if let m = DemoData.argument("-leave").flatMap(Double.init) { leave = light(v).now.addingTimeInterval(m * 60) }
            if DemoData.argument("-choose") != nil || DemoData.argument("-walk") != nil { demo(v) }
        }
        .fullScreenCover(item: $walking) { WalkScreen(open: $0) }
        .sensoryFeedback(.selection, trigger: lens)
    }

    private func look(_ l: Lens) {
        withAnimation(still ? nil : .snappy) { lens = l }
        chosenLens = true; leave = nil; minutes = 10; rested += 1
    }

    private func demo(_ v: ExploreStore.Look) {
        guard let s = v.near[15].unseen.last(where: { $0.away > 600 }) ?? v.near[30].unseen.last, let p = spot(named: s.name, v) else { return }
        if DemoData.argument("-walk") != nil { walking = v.around.rounds(past: p, minutes: 50, most: 1).first.map { OpenWalk($0, home: (v.around.lat, v.around.lon)) } } else { to = Target(lat: p.lat, lon: p.lon) }
    }

    private func spot(named name: String, _ v: ExploreStore.Look) -> (lat: Double, lon: Double)? {
        v.around.block(named: name).map { let c = v.around.blocks[$0].coords; return c[c.count / 2] }
    }

    private func chooser(_ spot: ExploreStore.Spot) -> some View {
        Menu {
            Picker("From", selection: Binding(get: { spot }, set: { store.choose($0) })) { ForEach(store.spots) { Text($0.name).tag($0) } }
        } label: {
            HStack(spacing: 8) {
                Text("From \(spot.id == 0 ? "where you are now" : spot.name)").font(.headline).lineLimit(1)
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
            }
            .foregroundStyle(Color.ink).padding(.horizontal, 18).frame(minHeight: 46).glassEffect()
        }
        .accessibilityHint("Choose another place to look from")
    }

    // MARK: - The map

    private func shade(_ v: ExploreStore.Look) -> ExploreMap.Shade? {
        let metres: Double, kind: ExploreMap.Shade.Kind
        switch lens {
        case .near: metres = Double(minutes) * 60 * Around.pace; kind = .mist
        case .side: return nil
        case .dark:
            let l = light(v)
            if l.always { return nil }
            metres = (out(l) * 60 * Around.pace / 50).rounded() * 50; kind = .night
        }
        let none = kind == .night && metres < 60
        guard none || metres < Around.Ground.most else { return nil }     // further than you would walk: all of it is in the light
        let clear = none ? [] : v.ground?.reach(metres) ?? []
        return ExploreMap.Shade(kind: kind, clear: clear.map { $0.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) } }, key: "\(kind) \(Int(metres))")
    }

    private func area(_ v: ExploreStore.Look) -> MKMapRect {
        let metres: Double = switch lens {
        case .near: Double(minutes) * 60 * Around.pace
        case .side: v.around.radius * 0.72
        case .dark: min(max(out(light(v)), 12) * 60 * Around.pace * 0.85, 4200)
        }
        return ExploreMap.around(v.around.lat, v.around.lon, max(metres, 250))
    }

    // MARK: - The light

    /// Today's light, or tomorrow's once it is dark.
    private func light(_ v: ExploreStore.Look) -> Daylight {
        let l = Daylight.now(v.around.lat, v.around.lon)
        if let set = l.set, l.now >= set { return Daylight.now(v.around.lat, v.around.lon, tomorrow: true) }
        return l
    }
    /// The earliest you can leave in the light.
    private func start(_ l: Daylight) -> Date { max(l.now, l.rise ?? l.now) }
    /// Minutes out, so that you are back when it gets dark.
    private func out(_ l: Daylight) -> Double { l.set.map { max(0, $0.timeIntervalSince(leave ?? start(l)) / 120) } ?? 0 }

    private static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// From now until dark. The sun on it is when you leave.
    private func day(_ l: Daylight, _ set: Date) -> some View {
        let from = start(l), long = max(set.timeIntervalSince(from), 1), share = min(max((leave ?? from).timeIntervalSince(from) / long, 0), 1)
        func move(_ f: Double) { let t = (f * long / 300).rounded() * 300; leave = t < 60 ? nil : from.addingTimeInterval(min(t, long)) }
        return VStack(spacing: 6) {
            GeometryReader { g in
                let w = g.size.width - 34
                ZStack(alignment: .leading) {
                    Capsule().fill(LinearGradient(colors: [Color(UIColor(Hex(light: 0xFBD98A, dark: 0xE9BE62))), .sun, Color(UIColor(Palette.plum)), Color(UIColor(Hex(light: 0x1B2540, dark: 0x0B1020)))], startPoint: .leading, endPoint: .trailing)).frame(height: 16)
                    Circle().fill(Color.sun).stroke(.white, lineWidth: 7).frame(width: 27, height: 27).frame(width: 34, height: 34).shadow(color: .black.opacity(0.25), radius: 4, y: 1).offset(x: w * share)
                }
                .frame(maxHeight: .infinity).contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { move(min(max(($0.location.x - 17) / max(w, 1), 0), 1)) }.onEnded { _ in rested += 1 })
            }
            .frame(height: 44)
            .sensoryFeedback(.selection, trigger: leave)
            .accessibilityElement().accessibilityLabel("When you leave").accessibilityValue(Self.clock(leave ?? from))
            .accessibilityAdjustableAction { d in move(min(max(share + (d == .increment ? 900 : -900) / long, 0), 1)); rested += 1 }
            HStack {
                Text(leave == nil && l.left != nil ? "Leave now" : "Leave at \(Self.clock(leave ?? from))")
                Spacer()
                Text("Dark at \(Self.clock(set))")
            }
            .font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(Color.muted)
        }
    }

    // MARK: - The card

    @ViewBuilder private func said(_ v: ExploreStore.Look) -> some View {
        let w = words(v)
        VStack(alignment: .leading, spacing: 4) {
            Text(w.title).font(.display(26, relativeTo: .title)).foregroundStyle(Color.ink)
            Text(w.line).font(.callout).foregroundStyle(Color.muted)
        }
        .fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
        switch lens {
        case .near:
            MinuteRuler(minutes: $minutes, range: 3...30, step: 1).onChange(of: minutes) { rested += 1 }
            if !v.near[minutes].unseen.isEmpty { Button("Random street") { surprise(v) }.buttonStyle(PillButton(main: true)) }
        case .side:
            if let s = v.side { Button("Walk that way") { thatWay(s, v) }.buttonStyle(PillButton(main: true)) }
        case .dark:
            let l = light(v)
            if let set = l.set { day(l, set) }
        }
    }

    /// A street you were never in, none twice until all have had their turn.
    private func surprise(_ v: ExploreStore.Look) {
        let all = v.near[minutes].unseen.map(\.name)
        if random.isSuperset(of: all) { random = [] }
        guard let name = all.filter({ !random.contains($0) }).randomElement(), let p = spot(named: name, v) else { return }
        random.insert(name)
        to = Target(lat: p.lat, lon: p.lon)
    }

    /// Somewhere new in the middle of that side, some twenty minutes out.
    private func thatWay(_ s: Around.Side, _ v: ExploreStore.Look) {
        let a = v.around
        var best: (score: Double, at: (lat: Double, lon: Double))?
        for b in a.blocks where !b.been && b.name != nil {
            guard let away = b.away else { continue }
            let p = b.coords[b.coords.count / 2], x = (p.lon - a.lon) * cos(a.lat * .pi / 180), y = p.lat - a.lat
            let off = abs(remainder(atan2(x, y) * 180 / .pi - s.middle, 360))
            guard off < s.width / 2, away > 500 else { continue }
            let score = abs(away - 1200) + off * 20
            if score < best?.score ?? .infinity { best = (score, p) }
        }
        if let p = best?.at { to = Target(lat: p.lat, lon: p.lon) }
    }

    private func words(_ v: ExploreStore.Look) -> (title: String, line: String) {
        switch lens {
        case .near:
            let s = v.near[minutes], known = s.all - s.unseen.count
            let line = s.all == 0 ? "Only paths here, no streets with a name." : known == 0 ? "All \(s.all) streets here are new to you." : s.unseen.isEmpty ? "You know all \(s.all) streets here." : "You know \(known) of the \(s.all) streets here."
            return ("\(minutes) minutes from \(store.chosen?.id == 0 ? "here" : "your door")", line + " Tap anywhere to walk there.")
        case .side:
            guard v.around.outings > 0 else { return ("Nowhere yet from here", "Go further than 500 m a few times and this shows which side you skip.") }
            guard let s = v.side else { return ("You go every way", "There is no whole side you skip from here.") }
            return ("You never go \(Self.compass(s.middle))", "About \(max(1, Int((s.streets / 1000).rounded()))) km of streets there are new to you.")
        case .dark:
            let l = light(v)
            guard l.rise != nil, let set = l.set else { return l.always ? ("It stays light", "Go as far as you like.") : ("No light today", "The sun stays well below the horizon.") }
            let tomorrow = !Calendar.current.isDate(set, inSameDayAs: l.now), far = out(l)
            let line = far < 3 ? "Too late to go far and be home in the light." : far * 60 * Around.pace >= Around.Ground.most ? "Go as far as you like for now." : "Stay in the light part and you’re home before dark."
            if let left = l.left, leave == nil { return ("\(Format.time(left)) until dark", line) }
            return ("\(tomorrow ? "Tomorrow at" : "Leave at") \(Self.clock(leave ?? start(l)))", line)
        }
    }

    static func walkTime(_ metres: Double) -> String { let m = max(1, Int((metres / Around.pace / 60).rounded())); return m == 1 ? "1 minute" : "\(m) minutes" }
    static func compass(_ degrees: Double) -> String {
        ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"][Int((degrees / 45).rounded() + 800) % 8]
    }

    private var empty: some View {
        ContentUnavailableView(store.chosen == nil ? "Nothing to explore yet" : "No street map here yet", systemImage: "map",
                               description: Text(store.chosen == nil ? "This fills once you have spent a night at a place." : "LifePath gets it by itself once you have been here with internet."))
    }
}

extension Color { static let sun = Color(red: 0.96, green: 0.65, blue: 0.22) }

/// Today's light at a spot, from first light until dark, in the clock of the phone.
struct Daylight {
    var rise: Date? = nil
    var set: Date? = nil
    var now: Date
    var always = false
    /// Until dark; nil when it is dark, or never gets dark.
    var left: TimeInterval? { guard let rise, let set, now > rise, now < set else { return nil }; return set.timeIntervalSince(now) }
    static func now(_ lat: Double, _ lon: Double, tomorrow: Bool = false) -> Daylight {
        // Screenshots show an afternoon, whatever the time on the build machine.
        let now = DemoData.active ? Calendar.current.startOfDay(for: Date()).addingTimeInterval(13.5 * 3600) : Date()
        let that = tomorrow ? Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now : now
        guard let day = Zones([(.distantPast, TimeZone.current.identifier)]).days(from: that, to: that).first else { return Daylight(now: now) }
        switch Sun.light(on: day, lat: lat, lon: lon, dusk: true) {
        case let .up(a, b): return Daylight(rise: a, set: b, now: now)
        case .always: return Daylight(now: now, always: true)
        case .never: return Daylight(now: now)
        }
    }
}
