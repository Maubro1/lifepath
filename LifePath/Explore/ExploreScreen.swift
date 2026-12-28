import Core
import CoreLocation
import SwiftUI

/// The pages behind the pictures on the Explore tab.
enum ExplorePage: String, Hashable { case door, side, ways, dark }

/// Explore: what you know around a place and what not, and a walk past what is new.
struct ExploreScreen: View {
    @State private var store = ExploreStore.shared
    @State private var path = NavigationPath()
    @State private var walking: OpenWalk?
    @State private var minutes = 30
    @State private var none = false

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let spot = store.chosen { chooser(spot) }
                    if let v = store.view { tiles(v); walkCard(v) } else if store.loading {
                        ProgressView("Looking at your streets").frame(maxWidth: .infinity).padding(.top, 80)
                    } else { empty }
                }
                .padding(16)
            }
            .background(Color.page)
            .navigationTitle("Explore")
            .navigationDestination(for: ExplorePage.self) { page in
                if let v = store.view { ExploreDetail(page: page, view: v, start: start) } else {
                    ProgressView("Looking at your streets").frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.page)
                }
            }
        }
        .onAppear {
            store.refresh()
            if walking == nil { walking = OpenWalk.load() }
            if let p = DemoData.argument("-page").flatMap({ ExplorePage(rawValue: $0) }) { path.append(p) }
        }
        .onChange(of: store.view != nil) { _, ready in
            if ready, DemoData.argument("-walk") != nil, let a = store.view?.around { start(a.walk(minutes: 30), a) }
        }
        .fullScreenCover(item: $walking) { WalkScreen(open: $0, around: store.view?.around) }
        .alert("No good round of this length here", isPresented: $none) { Button("OK") {} } message: { Text("Try a longer one.") }
    }

    private func chooser(_ spot: ExploreStore.Spot) -> some View {
        Menu {
            Picker("From", selection: Binding(get: { spot }, set: { store.choose($0) })) { ForEach(store.spots) { Text($0.name).tag($0) } }
        } label: {
            HStack(spacing: 6) {
                Text("From \(spot.id == 0 ? "where you are now" : spot.name)").font(.headline).foregroundStyle(Color.ink)
                Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
            }
            .frame(minHeight: 44)
        }
        .accessibilityHint("Choose another place to look from")
    }

    private func tiles(_ v: ExploreStore.Look) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
            tile(.door, "Ten minutes from your door") { AroundPicture(around: v.around, look: .door, radius: 800) }
            if let s = v.side { tile(.side, "The side you never go") { AroundPicture(around: v.around, look: .side(s), radius: ExploreStore.radius).clipShape(.circle) } }
            if let w = v.ways { tile(.ways, "Your ways") { WaysPicture(ways: w, untaken: v.untaken) } }
            tile(.dark, "Before dark") { SunPath(light: Daylight.now(v.around.lat, v.around.lon)) }
        }
    }

    private func tile(_ page: ExplorePage, _ title: String, @ViewBuilder picture: () -> some View) -> some View {
        NavigationLink(value: page) {
            VStack(alignment: .leading, spacing: 10) {
                picture().aspectRatio(1, contentMode: .fit).clipped().allowsHitTesting(false)
                Text(title).font(.headline).foregroundStyle(Color.ink).multilineTextAlignment(.leading)
                    .lineLimit(2, reservesSpace: true)
            }
            .padding(12)
            .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func walkCard(_ v: ExploreStore.Look) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("A walk past what's new").font(.headline).foregroundStyle(Color.ink)
                if let d = v.lastHere { Text("Last here on \(d.formatted(.dateTime.day().month(.wide).year()))").font(.subheadline).foregroundStyle(Color.muted) }
            }
            Picker("Length", selection: $minutes) { ForEach([15, 30, 45], id: \.self) { Text("\($0) min").tag($0) } }.pickerStyle(.segmented)
            Button("Show the walk") { start(v.around.walk(minutes: Double(minutes)), v.around) }.buttonStyle(PillButton(main: true))
        }
        .padding(16)
        .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
    }

    private var empty: some View {
        ContentUnavailableView(store.chosen == nil ? "Nothing to explore yet" : "No street map here yet", systemImage: "map",
                               description: Text(store.chosen == nil ? "This fills once you have spent a night at a place." : "LifePath gets it by itself once you have been here with internet."))
            .padding(.top, 40)
    }

    private func start(_ w: Around.Walk?, _ a: Around) {
        guard let w else { none = true; return }
        walking = OpenWalk(w, home: (a.lat, a.lon))
    }
}

/// One picture, one line, one button.
struct ExploreDetail: View {
    let page: ExplorePage
    let view: ExploreStore.Look
    let start: (Around.Walk?, Around) -> Void
    @State private var here: Around?
    @State private var searching = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch page {
                case .door: door
                case .side: side
                case .ways: ways
                case .dark: dark
                }
            }
            .padding(16)
        }
        .background(Color.page)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var title: String {
        switch page {
        case .door: "Ten minutes from your door"
        case .side: "The side you never go"
        case .ways: "Your ways"
        case .dark: "Before dark"
        }
    }

    private func card(@ViewBuilder _ picture: () -> some View) -> some View {
        picture().aspectRatio(1, contentMode: .fit).clipped()
            .background(Color.card).clipShape(.rect(cornerRadius: 22, style: .continuous))
    }

    private func lines(_ big: String, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(big).font(.display(22, relativeTo: .title2)).foregroundStyle(Color.ink)
            Text(small).font(.subheadline).foregroundStyle(Color.muted)
        }
    }

    @ViewBuilder private var door: some View {
        card { AroundPicture(around: view.around, look: .door, radius: 750) }
        if view.unseen.isEmpty { lines("You know every street here", "Within ten minutes on foot.") } else {
            lines(view.unseen.count == 1 ? "1 street you were never in" : "\(view.unseen.count) streets you were never in", "Within ten minutes on foot. Orange is where you have been.")
            Button("A walk through a few") { start(view.around.walk(minutes: 30), view.around) }.buttonStyle(PillButton(main: true))
        }
    }

    @ViewBuilder private var side: some View {
        if let s = view.side {
            card { AroundPicture(around: view.around, look: .side(s), radius: ExploreStore.radius) }
            if s.width > 180 {
                let other = Self.compass(s.middle + 180)
                lines("You mostly go \(other)", "\(Format.distance(s.streets)) of streets on the other side.")
            } else { lines("Never further \(Self.compass(s.middle)) than \(Self.metres(s.reach))", "\(Format.distance(s.streets)) of streets beyond that.") }
            Button("A walk that way") { start(view.around.walk(minutes: 45, bearing: s.middle), view.around) }.buttonStyle(PillButton(main: true))
        }
    }

    @ViewBuilder private var ways: some View {
        if let w = view.ways {
            card { WaysPicture(ways: w, untaken: view.untaken) }
            lines("\(w.ways[0].count) of \(w.count) times the same way", view.toName.map { "There and back, to around \($0)." } ?? "There and back.")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(w.ways.prefix(4).enumerated()), id: \.offset) { i, way in
                    HStack(spacing: 12) {
                        Capsule().fill(WaysPicture.colours[i]).frame(width: 32, height: i == 0 ? 6 : 3)
                        Text(way.count == 1 ? "Once" : "\(way.count) times").foregroundStyle(Color.ink)
                        Spacer()
                        Text("last \(way.last.formatted(.dateTime.day().month(.abbreviated)))").font(.subheadline).foregroundStyle(Color.muted)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let u = view.untaken {
                    HStack(spacing: 12) {
                        HStack(spacing: 4) { ForEach(0..<4, id: \.self) { _ in Circle().fill(Color.ink).frame(width: 4, height: 4) } }.frame(width: 32)
                        Text("Never taken").foregroundStyle(Color.ink)
                        Spacer()
                        Text(Format.distance(u.length)).font(.subheadline).foregroundStyle(Color.muted)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(16)
            .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
            if let u = view.untaken { Button("Show the new way") { start(u, view.around) }.buttonStyle(PillButton(main: true)) }
        }
    }

    /// From where you are now: how far you can walk out and still be back in the light.
    @ViewBuilder private var dark: some View {
        let a = here ?? view.around, light = Daylight.now(a.lat, a.lon)
        let reach = light.left.map { max(0, ($0 / 60 - 10) / 2 * 60 * Around.pace) } ?? 0
        Group {
            if searching { ProgressView().frame(maxWidth: .infinity, minHeight: 200) } else if reach > 400 {
                card { AroundPicture(around: a, look: .light(reach: reach), radius: min(ExploreStore.radius, max(700, reach * 1.05))) }
            }
        }
        .task {
            defer { searching = false }
            guard !DemoData.active, let c = CLLocationManager().location?.coordinate, let diary = Recorder.shared.readDiary else { return }
            here = await Task.detached(priority: .userInitiated) { try? diary.around(lat: c.latitude, lon: c.longitude, radius: ExploreStore.radius) }.value
        }
        SunPath(light: light).frame(height: 110).padding(16).background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
        if let left = light.left {
            lines("\(Format.time(left)) of daylight left", reach > 400 ? "You can walk \(reach > ExploreStore.radius ? "more than " : "")\(Self.metres(min(reach, ExploreStore.radius))) out and still be back in the light." : "Too short for a walk in the light.")
            if reach > 400 {
                Button("A walk back before dark") { start(a.walk(minutes: min(45, max(12, left / 60 - 10))), a) }.buttonStyle(PillButton(main: true)).disabled(searching)
            }
        } else { lines(light.words, "Before dark shows how far you can go while it is light.") }
    }

    static func compass(_ degrees: Double) -> String {
        ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"][Int((degrees / 45).rounded()) % 8]
    }
    static func metres(_ m: Double) -> String { m < 1000 ? "\(Int((m / 10).rounded()) * 10) metres" : Format.distance(m) }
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

    static func now(_ lat: Double, _ lon: Double) -> Daylight {
        // Screenshots show an afternoon, whatever the time on the build machine.
        let now = DemoData.active ? Calendar.current.startOfDay(for: Date()).addingTimeInterval(13.5 * 3600) : Date()
        guard let day = Zones([(.distantPast, TimeZone.current.identifier)]).days(from: now, to: now).first else { return Daylight(now: now) }
        switch Sun.light(on: day, lat: lat, lon: lon) {
        case let .up(a, b): return Daylight(rise: a, set: b, now: now)
        case .always: return Daylight(now: now, always: true)
        case .never: return Daylight(now: now)
        }
    }
}

/// The sun's way over the day, with where it is now.
struct SunPath: View {
    let light: Daylight
    var body: some View {
        Canvas { g, size in
            guard let rise = light.rise, let set = light.set else { return }
            let base = size.height * 0.72, high = size.height * 0.52, w = size.width - 24
            func at(_ f: Double) -> CGPoint { CGPoint(x: 12 + w * f, y: base - high * sin(f * .pi)) }
            func arc(_ a: Double, _ b: Double) -> Path { Path { p in p.addLines((0...40).map { at(a + (b - a) * Double($0) / 40) }) } }
            let f = min(max(light.now.timeIntervalSince(rise) / set.timeIntervalSince(rise), 0), 1)
            g.stroke(Path { $0.move(to: CGPoint(x: 0, y: base)); $0.addLine(to: CGPoint(x: size.width, y: base)) }, with: .color(.muted.opacity(0.4)), lineWidth: 1)
            g.stroke(arc(0, f), with: .color(.muted.opacity(0.45)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            g.stroke(arc(f, 1), with: .color(.satsuma), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            let p = at(f)
            g.fill(Path(ellipseIn: CGRect(x: p.x - 9, y: p.y - 9, width: 18, height: 18)), with: .color(.card))
            g.fill(Path(ellipseIn: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)), with: .color(.satsuma))
            let ends: [(Date, CGFloat, UnitPoint)] = [(rise, 12, .topLeading), (set, size.width - 12, .topTrailing)]
            for (t, x, anchor) in ends {
                g.draw(Text(t.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(Color.muted), at: CGPoint(x: x, y: base + 6), anchor: anchor)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(light.left.map { "\(Format.time($0)) of daylight left" } ?? light.words)
    }
}
