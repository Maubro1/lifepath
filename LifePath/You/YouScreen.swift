import Core
import Diary
import SwiftUI

/// Everything about you in one page: status, lifetime numbers, your places, the year, and your days.
struct YouScreen: View {
    @State private var data: YouData?
    @State private var habits: HabitData?
    @State private var world: WorldEdges?
    @State private var onScreen = false
    @State private var showLittle = DemoData.argument("-little") != nil   // open in a screenshot
    @State private var opened: Set<Int64> = DemoData.argument("-districts") != nil ? [1] : []   // cities showing their districts, districts showing their neighbourhoods
    @State private var path = NavigationPath()
    @AppStorage("countCycling") private var countCycling = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    private var visible: Bool { onScreen && scenePhase == .active }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { reader in ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if health.level == .problem { status(health.headline) }   // spelled out; otherwise one word at the top
                    if let d = data {
                        facts(d)
                        places(d)
                        year(d)
                        if let habits { HabitCards(data: habits, world: world).id("habits") }
                        days(d)
                    }
                }
                .padding(16)
            }
            .onChange(of: world == nil) { if DemoData.argument("-scroll") != nil { reader.scrollTo("habits", anchor: .top) } } }
            .background(Color.page)
            .navigationTitle("You")
            .toolbar {
                if health.level != .problem {
                    ToolbarItem(placement: .topBarLeading) {
                        status(String(health.headline.prefix { $0 != ":" })).fixedSize().accessibilityLabel(health.headline)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SettingsView() } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
            .refreshable {
                if let diary = Recorder.shared.readDiary { await DayService.run(diary) }
                await load()
            }
            .navigationDestination(for: Date.self) { DayPage(day: $0) }
            .navigationDestination(for: String.self) { _ in SettingsView() }
            .navigationDestination(for: Habit.self) { h in
                switch h {
                case .outside: TimeOutsideScreen()
                case .sleep: SleepScreen()
                case .edges: EdgesScreen()
                }
            }
            .onAppear {
                // Screenshot mode opens a day page or Settings directly.
                guard DemoData.active, path.isEmpty else { return }
                if DemoData.argument("-screen") == "day" { path.append(Calendar.current.startOfDay(for: Date())) }
                if DemoData.argument("-screen") == "settings" { path.append("settings") }
                if let h = DemoData.argument("-screen").flatMap({ Habit(rawValue: $0) }) { path.append(h) }
            }
        }
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .onChange(of: visible, initial: true) { _, v in if v { Task { await load() } } }
        .onChange(of: countCycling) { Task { await load() } }
        .onReceive(NotificationCenter.default.publisher(for: DayService.changed)) { _ in if visible { Task { await load() } } }
    }

    // MARK: sections

    private var health: TrackingStatus {
        let r = Recorder.shared
        return TrackingStatus.evaluate(authorization: r.authorization, preciseLocation: r.preciseLocation, state: r.state,
                                       stillSince: r.stillSince, lastCheckIn: r.lastCheckIn, notSavingSince: r.notSavingSince,
                                       signingExpiry: SigningReminder.expiry, now: Date(), paused: r.paused)
    }

    private func status(_ text: String) -> some View {
        let s = health
        let colour: Color = s.level == .problem ? Color(UIColor(Palette.cherry)) : s.level == .resting ? Color.muted : Color(UIColor(Palette.mode(.bike)))
        return HStack(spacing: 8) {
            Circle().fill(colour).frame(width: 8, height: 8)
            Text(text).font(.subheadline).foregroundStyle(Color.ink)
        }
        .padding(.horizontal, 14).frame(minHeight: 36)
        .background(Color.card, in: .capsule)   // a pill, like the place chip on the map
        .accessibilityElement(children: .combine)
    }

    private func facts(_ d: YouData) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 16) {
            fact(d.streets.formatted(), countCycling ? "streets walked or cycled" : "streets walked")
            fact(Format.distance(d.life.walked), "walked, all time")
            fact(d.neighbourhoods.formatted(), "neighbourhoods explored")
            fact(d.life.days.formatted(), "days recorded")
        }
        .padding(16)
        .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
    }

    private func fact(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.display(30, relativeTo: .title)).foregroundStyle(Color.ink)
                .lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText())
            Text(caption).font(.caption).foregroundStyle(Color.muted)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func places(_ d: YouData) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { header("Your places"); Spacer(minLength: 12); newStreets(d) }
                VStack(alignment: .leading, spacing: 4) { header("Your places"); newStreets(d) }
            }
            if let b = Processing.shared.borders { gettingBorders(b) }
            if d.cities.isEmpty {
                Text("Progress per city appears once street maps and borders are downloaded.").font(.subheadline).foregroundStyle(Color.muted)
            } else {
            // Just passed through: folded away, unless there is nothing else yet.
            VStack(spacing: 0) {
            let little = d.cities.filter { $0.share < 0.015 }, all = little.count == d.cities.count
            let main = all ? d.cities : d.cities.filter { $0.share >= 0.015 }
            ForEach(main) { c in
                if c.id != main.first?.id { line }
                city(c)
            }
            if !all, !little.isEmpty {
                line
                DisclosureGroup(isExpanded: $showLittle) {
                    VStack(spacing: 0) { ForEach(little) { c in line; city(c) } }.padding(.horizontal, -16)
                } label: {
                    HStack {
                        Text("\(little.count) more \(little.count == 1 ? "place" : "places")").foregroundStyle(Color.ink)
                        Spacer()
                        Text("0 to 1%").font(.subheadline).foregroundStyle(Color.muted)
                    }
                    .frame(minHeight: 48)
                    .contentShape(.rect)
                }
                .tint(Color.satsuma)
                .padding(.horizontal, 16)
            }
            }
            .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
            .clipShape(.rect(cornerRadius: 22, style: .continuous))
            Text("Districts are complete in the Netherlands only.").font(.footnote).foregroundStyle(Color.muted).padding(.horizontal, 16)
            }
        }
    }

    private var line: some View { Rectangle().fill(Color.inset).frame(height: 1).padding(.horizontal, 16).accessibilityHidden(true) }

    @ViewBuilder private func newStreets(_ d: YouData) -> some View {
        if d.newThisWeek > 0 {
            Text("+\(d.newThisWeek) new \(d.newThisWeek == 1 ? "street" : "streets") this week")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Color.satsuma)
        }
    }

    /// A city's name, percentage and bar; a tap opens its districts below it.
    private func city(_ c: YouData.City) -> some View {
        let open = opened.contains(c.id), some = !c.districts.isEmpty
        return VStack(spacing: 0) {
            Button {
                if some { withAnimation(still ? nil : .snappy) { opened.formSymmetricDifference([c.id]) } } else { onMap(c) }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.name).foregroundStyle(Color.ink).multilineTextAlignment(.leading)
                            if some {
                                Text("\(c.districts.count) \(c.districts.count == 1 ? "district" : "districts")").font(.footnote).foregroundStyle(Color.muted)
                            }
                        }
                        Spacer()
                        Text(c.share.formatted(.percent.precision(.fractionLength(0)))).font(.display(17, relativeTo: .headline))
                            .foregroundStyle(Color.satsuma)
                        if some {
                            Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
                                .rotationEffect(.degrees(open ? 180 : 0))
                                .accessibilityHidden(true)
                        } else { arrow }
                    }
                    bar(c.share)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityValue(some ? open ? "Open" : "Closed" : "")
            .accessibilityHint(some ? "Shows its districts" : "Shows it on the map")
            if open, some {
                VStack(spacing: 0) {
                    ForEach(c.districts) { d in
                        district(d)
                        if opened.contains(d.id) {
                            VStack(spacing: 0) { ForEach(d.districts) { district($0, small: true) } }
                                .padding(.leading, 12)
                                .overlay(alignment: .leading) { Capsule().fill(Color.inset).frame(width: 3) }
                                .padding(.bottom, 8)
                                .transition(.opacity)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 8)
                .transition(.opacity)
            }
        }
    }

    private func onMap(_ c: YouData.City) { AppNav.shared.showArea = c.id; AppNav.shared.tab = 0 }

    private var arrow: some View { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted).accessibilityHidden(true) }

    /// Borders and districts on their way, or a line saying they still have to come.
    private func gettingBorders(_ b: (text: String, share: Double?)) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(b.text).font(.footnote).foregroundStyle(Color.muted).monospacedDigit()
            if let share = b.share { ProgressView(value: min(max(share, 0), 1)).tint(Color.satsuma) }
        }
        .accessibilityElement(children: .combine)
    }

    /// A tap shows it on the map; the arrow down opens its neighbourhoods. `small`: one of those, whose long names get the room of the bar.
    private func district(_ d: YouData.City, small: Bool = false) -> some View {
        let open = opened.contains(d.id), some = !d.districts.isEmpty
        return HStack(spacing: 0) {
        Button { onMap(d) } label: { HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(d.name).font(.subheadline).foregroundStyle(d.covered > 0 ? Color.ink : Color.muted).multilineTextAlignment(.leading)
                if some { Text("\(d.districts.count) neighbourhoods").font(.footnote).foregroundStyle(Color.muted) }
            }
            Spacer(minLength: 0)
            if !small { bar(d.share).clipShape(.capsule).frame(width: 84) }
            Text(d.share.formatted(.percent.precision(.fractionLength(0)))).font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
                .frame(minWidth: 40, alignment: .trailing)
            if !some { arrow }
        }
        .padding(.vertical, 5)
        .frame(minHeight: 44)
        .contentShape(.rect) }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows it on the map")
        if some {
            Button { withAnimation(still ? nil : .snappy) { opened.formSymmetricDifference([d.id]) } } label: {
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Color.satsuma)
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .frame(width: 44, height: 44, alignment: .trailing)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.leading, -24)   // over the percentage, so that all of those stay in one column
            .accessibilityLabel("Neighbourhoods of \(d.name)")
            .accessibilityValue(open ? "Open" : "Closed")
        }
        }
    }

    private func bar(_ share: Double) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.inset)
                Rectangle().fill(Color.satsuma).frame(width: g.size.width * share)
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }

    private func year(_ d: YouData) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header("Your year")
            VStack(spacing: 6) {
            // 52 weeks, oldest left: empty paper for still weeks, deeper satsuma for more walking.
            let most = max(d.weeks.max() ?? 0, 1)
            HStack(spacing: 2) {
                ForEach(Array(d.weeks.enumerated()), id: \.offset) { _, w in
                    Rectangle().fill(w > 0 ? Color.satsuma.opacity(0.25 + 0.75 * w / most) : Color.inset).frame(height: 18)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Walked in \(d.weeks.filter { $0 > 0 }.count) of the last 52 weeks")
            HStack {
                Text((Calendar.current.date(byAdding: .weekOfYear, value: -51, to: Date()) ?? Date()).formatted(.dateTime.month(.wide).year()))
                Spacer()
                Text("This week")
            }
            .font(.caption).foregroundStyle(Color.muted).accessibilityHidden(true)
            }
            .padding(16)
            .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
        }
    }

    private func days(_ d: YouData) -> some View {
        LazyVStack(alignment: .leading, spacing: 8, pinnedViews: []) {
            header("Your days")
            ForEach(d.months, id: \.title) { month in
                Text(month.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.muted).padding(.top, 8)
                ForEach(month.days, id: \.key) { day in
                    if let date = Format.date(day.key) {
                        NavigationLink(value: date) { DayRow(day: day, date: date, dark: scheme == .dark) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.display(22, relativeTo: .title2)).foregroundStyle(Color.ink)
    }

    // MARK: loading

    private func load() async {
        guard let diary = Recorder.shared.readDiary else { return }
        let bike = countCycling, now = Date(), cal = Calendar.current
        data = await Task.detached(priority: .userInitiated) { () -> YouData? in
            try? YouData.read(diary, bike: bike, now: now, calendar: cal)
        }.value ?? data
        habits = await HabitData.load() ?? habits
        world = await EdgesScreen.load()?.edges ?? world
    }
}

/// One day in the list: its map picture, title and numbers.
private struct DayRow: View {
    let day: YouData.Day
    let date: Date
    let dark: Bool
    @State private var picture: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Rectangle().fill(Color.inset)
                if let picture { Image(uiImage: picture).resizable().scaledToFill() }
            }
            .frame(width: 64, height: 64)
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.dayTitle(date)).font(.headline).foregroundStyle(Color.ink)
                Text(((day.moving > 0 ? [Format.distance(day.distance), Format.duration(day.moving)] : ["No trips"])
                      + (day.steps.map { ["\($0.formatted()) steps"] } ?? []))
                    .map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: "\u{2003}"))
                    .font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
                if day.new > 0 {
                    Text("+\(day.new) new \(day.new == 1 ? "street" : "streets")").font(.subheadline.weight(.semibold)).foregroundStyle(Color.satsuma)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens this day")
        .task(id: dark) {
            guard let diary = Recorder.shared.readDiary, day.moving > 0 else { return }
            let from = date, to = Calendar.current.date(byAdding: .day, value: 1, to: date)!
            let lines = await Task.detached(priority: .utility) { (try? diary.tripLines(from: from, to: to)) ?? [] }.value
            picture = await DaySnapshot.image(key: day.key, lines: lines.map { $0.coords.map { (lat: $0.lat, lon: $0.lon) } }, dark: dark,
                                              size: CGSize(width: 64, height: 64))
        }
    }
}

/// What the You tab shows, read off the main actor in one go.
struct YouData: Sendable {
    struct Day: Sendable { var key: String; var distance: Double; var moving: TimeInterval; var steps: Int?; var new: Int }
    struct City: Sendable, Identifiable { var id: Int64; var name: String; var share: Double; var covered: Int; var districts: [City] }   // a district's are its neighbourhoods
    var life: LifeStats
    var streets: Int
    var neighbourhoods: Int
    var newThisWeek: Int
    var cities: [City]
    var weeks: [Double]                 // metres walked per week, 52, oldest first
    var months: [(title: String, days: [Day])]

    static func read(_ diary: Diary, bike: Bool, now: Date, calendar cal: Calendar) throws -> YouData {
        let progress = Dictionary(uniqueKeysWithValues: try diary.areaProgress(bike: bike).filter { $0.total > 0 }.map { ($0.areaId, $0) })
        let areas = try diary.areas(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180).filter { progress[$0.id] != nil }
        func listed(_ areas: [Area], _ districts: (Area) -> [City]) -> [City] {
            areas.map { a in
                let p = progress[a.id]!
                return City(id: a.id, name: a.name, share: Double(p.covered) / Double(p.total), covered: p.covered, districts: districts(a))
            }.sorted { ($0.share, $0.covered, $1.name) > ($1.share, $1.covered, $0.name) }
        }
        let tops = Areas.cities(in: areas)
        let cities = listed(tops) { listed(Areas.districts(of: $0, in: areas)) { listed(Areas.neighbourhoods(of: $0, in: areas)) { _ in [] } } }
        // Neighbourhoods walked in; an area holding finer ones is left out, as in the place card.
        let top = Set(tops.map(\.id)), fine = areas.filter { !top.contains($0.id) && progress[$0.id]!.covered > 0 }
        let explored = fine.filter { a in !fine.contains { $0.id != a.id && a.contains(lat: $0.middle.lat, lon: $0.middle.lon) } }.count
        let weekStart = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        let days = try diary.days()
        var weeks = [Double](repeating: 0, count: 52)
        for d in days {
            guard let date = Format.date(d.summary.day) else { continue }
            let back = cal.dateComponents([.weekOfYear], from: cal.dateInterval(of: .weekOfYear, for: date)?.start ?? date, to: weekStart).weekOfYear ?? 99
            if (0..<52).contains(back) { weeks[51 - back] += d.summary.walked }
        }
        var months: [(title: String, days: [Day])] = []
        for d in days {
            guard let date = Format.date(d.summary.day) else { continue }
            let title = date.formatted(.dateTime.month(.wide).year())
            let end = cal.date(byAdding: .day, value: 1, to: date)!
            let day = Day(key: d.summary.day, distance: d.summary.distance, moving: d.summary.movingTime, steps: d.steps,
                          new: try diary.newStreets(from: date, to: end, bike: bike))
            if months.last?.title == title { months[months.count - 1].days.append(day) } else { months.append((title, [day])) }
        }
        return YouData(life: try diary.lifeStats(), streets: try diary.streetsWalked(bike: bike)?.covered ?? 0, neighbourhoods: explored,
                       newThisWeek: try diary.newStreets(from: weekStart, to: .distantFuture, bike: bike), cities: cities, weeks: weeks, months: months)
    }
}
