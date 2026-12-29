import Core
import CoreLocation
import SwiftUI

/// The pages behind the Explore tab.
enum ExplorePage: String, Hashable { case walk, ways }

/// Explore: what you can do from where you are. One map, three ways to look at it, each with one handle to pull.
struct ExploreScreen: View {
    @State private var store = ExploreStore.shared
    @State private var path = NavigationPath()
    @State private var walking: OpenWalk?
    @State private var planned: Around.Walk?
    @State private var lens = ReachMap.Lens.door
    @State private var chosenLens = false
    @State private var minutes = 10                 // the 10-minutes view, 3 to 30
    @State private var shown = 0.0                  // what the map shows now
    @State private var turn = 0.0
    @State private var hand = 45.0                  // the direction the handle stands in
    @State private var scale = 0.2
    @State private var leave: Date?                 // before dark: when you go, nil is now
    @State private var ready = false
    @State private var pick: (name: String, away: Double, been: Bool, walk: Around.Walk)?
    @State private var surprised: Set<String> = []
    @State private var tooFar: Double?
    @State private var held = false
    @State private var onSun = false
    @State private var size = CGSize(width: 390, height: 430)
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var textSize
    private static let overlap: CGFloat = 26, sunStrip: CGFloat = 104

    var body: some View {
        NavigationStack(path: $path) {
            GeometryReader { g in
                VStack(spacing: -Self.overlap) {
                    map.frame(height: (g.size.height + g.safeAreaInsets.top) * (textSize.isAccessibilitySize ? 0.4 : 0.56))
                    panel
                }
                .ignoresSafeArea(edges: .top)
            }
            .background(Color.page)
            .toolbar(.hidden, for: .navigationBar)
            .navigationTitle("Explore")
            .navigationDestination(for: ExplorePage.self) { page in
                if let v = store.view { ChooseWalk(view: v, from: store.chosen, ways: page == .ways, given: page == .walk ? planned : nil) { walking = $0 } } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.page) }
            }
        }
        .onAppear {
            store.refresh()
            if walking == nil { walking = OpenWalk.load() }
            if let l = DemoData.argument("-lens").flatMap(Int.init) { lens = ReachMap.Lens.allCases[l]; chosenLens = true }
            if let p = DemoData.argument("-page").flatMap({ ExplorePage(rawValue: $0) }) { path.append(p) }
            if ready { settle(animated: false) }     // the sun has moved on
        }
        .onChange(of: store.view != nil, initial: true) { _, there in
            guard there, let v = store.view else { ready = false; return }
            pick = nil; surprised = []; leave = nil; tooFar = nil
            if !chosenLens, let left = light(v)?.left, left > 1200, left < 9000 { lens = .dark }   // the last light of the day comes first
            open(v)
            if DemoData.argument("-surprise") != nil { surprise(v) }
            if DemoData.argument("-walk") != nil, let w = v.rounds.first { walking = OpenWalk(w, home: (v.around.lat, v.around.lon)) }
        }
        .fullScreenCover(item: $walking) { WalkScreen(open: $0) }
        .sensoryFeedback(.selection, trigger: minutes)
        .sensoryFeedback(.impact(weight: .light), trigger: store.view.map { v in v.paths.days[Int(turn.truncatingRemainder(dividingBy: 360) / 5 + 72) % 72] > 0 ? Int(turn / 5) : -1 })
    }

    // MARK: - The map

    private var middle: CGPoint { CGPoint(x: size.width / 2, y: 60 + (size.height - 60 - Self.overlap - (lens == .dark ? Self.sunStrip : 0)) / 2 + 20) }
    private var room: Double { max(60, min(size.width / 2 - 26, size.height - Self.overlap - (lens == .dark ? Self.sunStrip : 0) - middle.y - 14)) }

    private var map: some View {
        ZStack(alignment: .topLeading) {
            if let v = store.view {
                ReachMap(paths: v.paths, lens: lens, minutes: shown, turn: turn, scale: scale, walk: walkLine(v), middle: middle)
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 6).onChanged { drag($0, v) }.onEnded { _ in letGo(v) })
                    .onTapGesture { tap($0, v) }
                    .accessibilityElement().accessibilityLabel(lens.rawValue).accessibilityValue(words(v).title)
                    .accessibilityAdjustableAction { d in adjust(d == .increment ? 1 : -1, v) }
                handle(v).allowsHitTesting(false)
                if lens == .dark, let l = light(v), l.rise != nil { sun(l) }
            } else { Color(UIColor(Palette.fog)).opacity(0.6) }
            if let spot = store.chosen { chooser(spot).padding(.leading, 12).padding(.top, 60) }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0; if ready { settle(animated: false) } }
        .clipped()
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)   // words on the picture; the panel below grows all the way
    }

    private func walkLine(_ v: ExploreStore.Look) -> [CGPoint] {
        guard let w = pick?.walk, lens == .door else { return [] }
        return w.coords.map { ReachPaths.at($0, v.around) }
    }

    @ViewBuilder private func handle(_ v: ExploreStore.Look) -> some View {
        let deg = lens == .side ? turn : hand, r = lens == .side ? ReachMap.ring * scale - 34 : v.paths.reach(hand, shown) * scale
        let p = CGPoint(x: middle.x + sin(deg * .pi / 180) * r, y: middle.y - cos(deg * .pi / 180) * r)
        if lens == .side || shown > 0.5 { Handle(text: lens == .door ? "\(minutes) min" : nil).position(x: min(max(p.x, 30), size.width - 30), y: min(max(p.y, 110), size.height - 60)) }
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

    /// The sun's way over the day, along the edge of the panel. The knob is when you leave.
    private func sun(_ l: Daylight) -> some View {
        let base = size.height - Self.overlap - 16, w = size.width - 124, high = Self.sunStrip - 44
        func at(_ f: Double) -> CGPoint { CGPoint(x: 62 + w * f, y: base - high * sin(f * .pi)) }
        func arc(_ a: Double, _ b: Double) -> Path { Path { p in p.addLines((0...40).map { at(a + (b - a) * Double($0) / 40) }) } }
        let day = l.set!.timeIntervalSince(l.rise!), now = min(max(l.now.timeIntervalSince(l.rise!) / day, 0), 1), f = min(max((leave ?? l.now).timeIntervalSince(l.rise!) / day, 0), 1)
        return ZStack {
            LinearGradient(colors: [.page.opacity(0), .page], startPoint: .top, endPoint: .bottom).frame(height: Self.sunStrip + 50).frame(maxHeight: .infinity, alignment: .bottom)
            arc(0, f).stroke(Color.muted.opacity(0.35), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            arc(f, 1).stroke(Color.satsuma, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            if leave != nil, l.left != nil { Circle().fill(Color.satsuma).frame(width: 11, height: 11).position(at(now)) }
            Handle(text: leave.map(Self.clock), sun: true).position(at(f))
            ForEach([l.rise!, l.set!], id: \.self) { t in
                Text(Self.clock(t)).font(.footnote.monospacedDigit().weight(.medium)).foregroundStyle(Color.muted).fixedSize().position(x: t == l.rise ? 32 : size.width - 32, y: base)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    // MARK: - The sun

    /// Today's light, or tomorrow's once the sun is down.
    private func light(_ v: ExploreStore.Look) -> Daylight? {
        let l = Daylight.now(v.around.lat, v.around.lon)
        if let set = l.set, l.now >= set { return Daylight.now(v.around.lat, v.around.lon, tomorrow: true) }
        return l
    }
    /// The earliest you can leave in the light.
    private func start(_ l: Daylight) -> Date { max(l.now, l.rise ?? l.now) }
    /// Minutes out, so that you are back at sunset.
    private func out(_ l: Daylight) -> Double {
        guard let set = l.set, leave != nil || l.left != nil else { return 0 }   // dark now: nothing until you choose a time
        return max(0, set.timeIntervalSince(leave ?? start(l)) / 120)
    }

    // MARK: - The finger

    private func target(_ v: ExploreStore.Look) -> (shown: Double, scale: Double) {
        func fit(_ m: Double) -> Double { room / max((0..<24).map { v.paths.reach(Double($0) * 15, m) }.max() ?? 1, 350) }
        switch lens {
        case .door: return (Double(minutes), fit(Double(minutes)))
        case .side: return (0, (min(size.width / 2, size.height - Self.overlap - middle.y) - 26) / ReachMap.ring)
        case .dark: let m = min(light(v).map(out) ?? 0, 30); return (m, fit(max(m, 5)))
        }
    }

    private func settle(animated: Bool = true) {
        guard let v = store.view else { return }
        let t = target(v)
        withAnimation(animated && !still ? .smooth(duration: 0.5) : nil) { shown = t.shown; scale = t.scale }
    }

    private func open(_ v: ExploreStore.Look) {
        ready = true
        if lens == .dark, leave == nil, let l = light(v), let left = l.left, left > 74 * 60 { leave = l.set!.addingTimeInterval(-3600) }
        let to = v.side?.middle ?? stride(from: 0.0, to: 360, by: 15).min { a, b in let x = v.around.beam(a), y = v.around.beam(b); return (x.days, -x.new) < (y.days, -y.new) } ?? 0
        turn = lens == .side && !still ? to - 120 : to
        scale = target(v).scale
        if lens == .side { withAnimation(still ? nil : .smooth(duration: 0.9)) { turn = to } } else { shown = 0; settle() }
    }

    private func drag(_ d: DragGesture.Value, _ v: ExploreStore.Look) {
        let x = d.location.x - middle.x, y = d.location.y - middle.y, r = hypot(x, y)
        if !held { held = true; pick = nil; tooFar = nil; onSun = lens == .dark && d.startLocation.y > size.height - Self.overlap - Self.sunStrip }
        if onSun {
            guard let l = light(v), let rise = l.rise, let set = l.set else { return }
            let t = rise.addingTimeInterval((d.location.x - 62) / (size.width - 124) * set.timeIntervalSince(rise))
            setLeave(min(max(t, start(l)), set), l); shown = min(out(l), 30)
            return
        }
        guard r > 14 else { return }
        let deg = (atan2(x, -y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        hand = deg
        switch lens {
        case .side: turn = deg
        case .door: minutes = min(max(Int(v.paths.minutes(deg, r / scale)), 3), 30); shown = Double(minutes)
        case .dark:
            guard let l = light(v), let set = l.set else { return }
            let m = min(max(v.paths.minutes(deg, r / scale), 1), set.timeIntervalSince(start(l)) / 120)
            setLeave(set.addingTimeInterval(-m * 120), l); shown = min(m, 30)
        }
    }

    private func setLeave(_ t: Date, _ l: Daylight) { leave = l.left != nil && t.timeIntervalSince(start(l)) < 120 ? nil : t }

    private func letGo(_ v: ExploreStore.Look) {
        held = false
        if lens == .side {
            if let s = v.side { let off = (s.middle - turn + 900).truncatingRemainder(dividingBy: 360) - 180; if abs(off) < 9 { withAnimation(still ? nil : .snappy) { turn += off } } }
        } else { settle() }
    }

    private func tap(_ p: CGPoint, _ v: ExploreStore.Look) {
        tooFar = nil
        if lens == .side {
            let deg = atan2(p.x - middle.x, middle.y - p.y) * 180 / .pi, off = (deg - turn + 1260).truncatingRemainder(dividingBy: 360) - 180
            withAnimation(still ? nil : .smooth(duration: 0.4)) { turn += off }
            return
        }
        let at = ReachPaths.spot(CGPoint(x: (p.x - middle.x) / scale, y: (p.y - middle.y) / scale), v.around)
        guard let k = v.around.block(near: at, within: 34 / scale) else { withAnimation { pick = nil }; return }
        if lens == .door { choose(k, v); return }
        let b = v.around.blocks[k], away = ((b.away ?? 0) + b.length / 2) / Around.pace
        guard let l = light(v), let set = l.set else { return }
        let t = set.addingTimeInterval(-2 * away)
        if t < start(l) { leave = nil; tooFar = away } else { setLeave(t, l) }
        settle()
    }

    private func adjust(_ by: Int, _ v: ExploreStore.Look) {
        pick = nil
        switch lens {
        case .door: minutes = min(max(minutes + by, 3), 30); settle()
        case .side: turn += Double(by) * 15
        case .dark: if let l = light(v), let set = l.set { setLeave(min(max((leave ?? start(l)).addingTimeInterval(Double(by) * 300), start(l)), set), l); settle() }
        }
    }

    private func choose(_ k: Int, _ v: ExploreStore.Look) {
        guard let w = v.around.there(k) else { return }
        let b = v.around.blocks[k]
        withAnimation(still ? nil : .smooth) { pick = (b.name ?? "", b.away ?? 0, b.been, w) }
        let m = Int(((b.away ?? 0) / Around.pace / 60).rounded(.up))
        if m > minutes { minutes = min(m, 30) }
        settle()
    }

    /// A street you were never in, none twice until all have had their turn.
    private func surprise(_ v: ExploreStore.Look) {
        let all = v.paths.streets[minutes].unseen.map(\.name)
        if surprised.isSuperset(of: all) { surprised = pick.map { all.count > 1 ? [$0.name] : [] } ?? [] }
        let left = all.filter { !surprised.contains($0) }
        guard let name = DemoData.active ? left.first : left.randomElement(), let k = v.around.block(named: name) else { return }
        surprised.insert(name)
        choose(k, v)
    }

    // MARK: - The panel

    private var panel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Look at", selection: Binding(get: { lens }, set: { look($0) })) { ForEach(ReachMap.Lens.allCases) { Text($0 == .door ? "\(minutes) minutes" : $0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).controlSize(.large)
                if let v = store.view { said(v); cards(v) } else if store.loading {
                    ProgressView("Looking at your streets").frame(maxWidth: .infinity).padding(.top, 24)
                } else { empty }
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background { UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous).fill(Color.page) }
        .clipShape(.rect(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous))
    }

    private func look(_ l: ReachMap.Lens) {
        lens = l; chosenLens = true; pick = nil; leave = nil; tooFar = nil
        if l == .door { minutes = 10 }
        if let v = store.view { open(v) }
    }

    private func said(_ v: ExploreStore.Look) -> some View {
        let w = words(v)
        return VStack(alignment: .leading, spacing: 6) {
            Text(w.title).font(.display(26, relativeTo: .title)).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
            Text(w.line).font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                switch lens {
                case .door:
                    if let p = pick {
                        Button("Walk there") { plan(p.walk) }.buttonStyle(PillButton(main: true))
                        if v.paths.streets[minutes].unseen.count > 1 { Button("Another") { surprise(v) }.buttonStyle(PillButton(main: false)).frame(maxWidth: 130) }
                    } else if !v.paths.streets[minutes].unseen.isEmpty { Button("Surprise me") { surprise(v) }.buttonStyle(PillButton(main: true)) }
                case .side:
                    if !held, v.around.beam(turn).new > 500 { Button("Walk that way") { if let r = v.around.walk(minutes: 45, bearing: (turn + 720).truncatingRemainder(dividingBy: 360)) { plan(r) } }.buttonStyle(PillButton(main: true)) }
                case .dark:
                    if let l = light(v), let left = l.left, let set = l.set, left > 1200 {
                        let from = leave ?? l.now, most = min(45, set.timeIntervalSince(from) / 60 - 5)
                        if most >= 12 { Button("A walk, back by \(Self.clock(from.addingTimeInterval(most * 60)))") { if let r = v.around.walk(minutes: most * 0.92) { plan(r) } }.buttonStyle(PillButton(main: true)) }
                    }
                }
            }
            .padding(.top, 10)
        }
        .animation(still ? nil : .snappy, value: pick?.name)
    }

    private func plan(_ w: Around.Walk) { planned = w; path.append(ExplorePage.walk) }

    private func words(_ v: ExploreStore.Look) -> (title: String, line: String) {
        switch lens {
        case .door:
            if let p = pick {
                return ("About \(Self.walkTime(p.away)) away", "\(p.name), \(p.been ? "you know it" : "never been"). There and back takes about \(Self.walkTime(p.walk.length)).")
            }
            let s = v.paths.streets[minutes], known = s.all - s.unseen.count
            var line = "You know \(known) of the \(s.all) streets here."
            if s.all == 0 { line = "Only paths here, no streets with a name." }
            else if known == 0 { line = s.all == 1 ? "The one street here is new to you." : "All \(s.all) streets here are new to you." }
            else if s.unseen.isEmpty { line = "You know all \(s.all) streets here." }
            return ("\(minutes) minutes from \(store.chosen?.id == 0 ? "here" : "your door")", line)
        case .side:
            guard v.paths.outings > 0 else { return ("Nowhere yet from here", "Once you go further than 500 m, this ring shows which way.") }
            let b = v.around.beam(turn), way = Self.compass(turn), up = way.prefix(1).uppercased() + way.dropFirst()
            let from = v.side.map { (turn - $0.from + 1080).truncatingRemainder(dividingBy: 360) }, inside = from.map { $0 <= v.side!.width } ?? false
            var title = "\(up) on \(b.days) days"
            if !b.been { title = v.paths.outings < 5 ? "Not been \(way) yet" : "You never go \(way)" }
            else if inside { title = "Only one road \(way)" }
            else if b.days == 0 { title = "\(up), long ago" }
            else if b.days == 1 { title = "\(up) once" }
            return (title, b.new > 950 ? "About \(Int((b.new / 1000).rounded())) km of streets there you have never been in." : b.new > 50 ? "Nearly every street there is yours." : "No new streets there.")
        case .dark:
            guard let l = light(v) else { return ("", "") }
            guard let rise = l.rise, let set = l.set else { return l.always ? ("The sun stays up", "Go as far as you like.") : ("No sun today", "It stays below the horizon.") }
            if let t = tooFar { return ("Too far for today", "That street is \(Format.time(t)) away, too far to be back in the light.") }
            let next = !Calendar.current.isDate(set, inSameDayAs: l.now), far = Format.time(out(l) * 60)
            if let leave { return ("\(next ? "Tomorrow, leave" : "Leave") by \(Self.clock(leave))", out(l) < 1 ? "The sun sets at \(Self.clock(set))." : "\(far) out, \(far) back, home at sunset, \(Self.clock(set)).") }
            guard let left = l.left else { return ("Dark until \(Self.clock(rise))", "\(next ? "Tomorrow" : "Today") has \(Format.time(set.timeIntervalSince(rise))) of light.") }
            return left < 60 ? ("The sun is setting", "Stay close.") : ("\(Format.time(left)) of light left", left < 240 ? "Stay close, it sets at \(Self.clock(set))." : "Go up to \(far) out and you are back by \(Self.clock(set)).")
        }
    }

    static func walkTime(_ metres: Double) -> String { let m = max(1, Int((metres / Around.pace / 60).rounded())); return m == 1 ? "1 minute" : "\(m) minutes" }
    static func compass(_ degrees: Double) -> String {
        ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"][Int((degrees / 45).rounded() + 800) % 8]
    }

    @ViewBuilder private func cards(_ v: ExploreStore.Look) -> some View {
        if let w = v.rounds.first {
            card("A walk past what's new", v.lastHere.map { "Last here on \($0.formatted(.dateTime.day().month(.wide).year()))" } ?? "\(Self.walkTime(w.length)), \(Format.distance(w.new)) new to you") { planned = nil; path.append(ExplorePage.walk) } picture: {
                RoundPicture(around: v.around, walk: w)
            }
        }
        if let u = v.ways, u.ways[0].count >= 3 {
            card("Your ways", "\(u.ways[0].count) of \(u.count) times the same way") { path.append(ExplorePage.ways) } picture: { WaysPicture(ways: u, untaken: v.untaken) }
        }
    }

    private func card(_ title: String, _ line: String, _ go: @escaping () -> Void, @ViewBuilder picture: () -> some View) -> some View {
        Button(action: go) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline).foregroundStyle(Color.ink)
                        Text(line).font(.subheadline).foregroundStyle(Color.muted)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted).accessibilityHidden(true)
                }
                picture().frame(height: 150).frame(maxWidth: .infinity).background(Color.page).clipShape(.rect(cornerRadius: 14, style: .continuous))
            }
            .padding(16)
            .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var empty: some View {
        ContentUnavailableView(store.chosen == nil ? "Nothing to explore yet" : "No street map here yet", systemImage: "map",
                               description: Text(store.chosen == nil ? "This fills once you have spent a night at a place." : "LifePath gets it by itself once you have been here with internet."))
    }
}

/// Today's sun at a spot, in the clock of the phone.
struct Daylight {
    var rise: Date? = nil
    var set: Date? = nil
    var now: Date
    var always = false
    /// Until sunset; nil when the sun isn't up, or never sets.
    var left: TimeInterval? { guard let rise, let set, now > rise, now < set else { return nil }; return set.timeIntervalSince(now) }
    var words: String {
        if always { return "It stays light tonight" }
        guard let rise, let set else { return "The sun doesn't come up today" }
        return now < rise ? "The sun comes up at \(rise.formatted(date: .omitted, time: .shortened))" : "The sun went down at \(set.formatted(date: .omitted, time: .shortened))"
    }

    static func now(_ lat: Double, _ lon: Double, tomorrow: Bool = false) -> Daylight {
        // Screenshots show an afternoon, whatever the time on the build machine.
        let now = DemoData.active ? Calendar.current.startOfDay(for: Date()).addingTimeInterval(13.5 * 3600) : Date()
        let that = tomorrow ? Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now : now
        guard let day = Zones([(.distantPast, TimeZone.current.identifier)]).days(from: that, to: that).first else { return Daylight(now: now) }
        switch Sun.light(on: day, lat: lat, lon: lon) {
        case let .up(a, b): return Daylight(rise: a, set: b, now: now)
        case .always: return Daylight(now: now, always: true)
        case .never: return Daylight(now: now)
        }
    }
}
