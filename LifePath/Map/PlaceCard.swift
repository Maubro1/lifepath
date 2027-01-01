import Core
import Diary
import SwiftUI

/// The rest of a town: its streets lit where you walked, one neighbourhood at a time if you like, and what is nearest to being done.
struct PlaceCard: View {
    let cityId: Int64
    let fly: (Area) -> Void

    private struct Town: Sendable {
        var city: Area, parts: [Area], counts: [Int64: AreaProgress]
        var streets: [TownStreets.Street], paths: [[Path]]    // per street its lines, metres from the middle
        var spots: [ExploreStore.Spot]
        func point(_ p: (lat: Double, lon: Double)) -> CGPoint {
            CGPoint(x: (p.lon - city.middle.lon) * PlaceGrid.mPerLat * cos(city.middle.lat * .pi / 180), y: (city.middle.lat - p.lat) * PlaceGrid.mPerLat)
        }
        func outline(_ a: Area) -> Path { Path { p in for r in a.rings + a.holes where r.count > 2 { p.addLines(r.map(point)); p.closeSubpath() } } }
    }
    private struct Drawn { var kinds: [Path] = Array(repeating: Path(), count: 4), missing = Path(), outline = Path(), counts = [0, 0, 0, 0] }

    @State private var town: Town?
    @State private var part: Int64?                       // nil: the whole town
    @State private var kind: TownStreets.Kind?
    @State private var drawn = Drawn()
    @State private var next: (name: String, at: CGPoint, to: (lat: Double, lon: Double)?, look: ExploreStore.Look?, from: ExploreStore.Spot)?
    @State private var searching = false
    @State private var failed = false
    @State private var choosing = false
    @State private var walking: OpenWalk?
    @AppStorage("countCycling") private var countCycling = false
    @Environment(\.accessibilityReduceMotion) private var still

    private var shown: Area? { town.map { t in t.parts.first { $0.id == part } ?? t.city } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let town, let a = shown {
                        picture(town).frame(height: 300)
                        number(town.counts[a.id])
                        if !town.parts.isEmpty { row(town) }
                        VStack(spacing: 10) {
                            choice(.nearly, "Nearly walked", "Half or more done, a little to go")
                            choice(.corner, "One turn away", "They begin where you once walked")
                            choice(.further, "Further", "Nothing next to them walked yet")
                        }
                        Button("Show on the map") { fly(a) }.buttonStyle(PillButton(main: false))
                    } else if failed {
                        ContentUnavailableView("No streets here yet", systemImage: "map", description: Text("The street map of this town isn't on your phone yet."))
                    } else { ProgressView("Counting its streets").frame(maxWidth: .infinity, minHeight: 300) }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .background(Color.page)
            .closeToTitle()
            .navigationTitle(shown?.name ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $choosing) {
                if let look = next?.look, let to = next?.to { ChooseWalk(view: look, to: to) { walking = $0 } }
            }
        }
        .fullScreenCover(item: $walking) { WalkScreen(open: $0) }
        .sensoryFeedback(.selection, trigger: part)
        .sensoryFeedback(.selection, trigger: kind)
        .task { await load() }
        .task(id: kind.map { "\($0.rawValue) \(part ?? 0)" }) { await findNext() }
    }

    // MARK: - The picture

    private func picture(_ t: Town) -> some View {
        let circle = next?.at, kind = kind, drawn = drawn, whole = t.outline(t.city), lit = part != nil
        return Canvas { g, size in
            let box = drawn.outline.boundingRect, s = min((size.width - 24) / max(box.width, 1), (size.height - 24) / max(box.height, 1))
            let to = CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: size.width / 2 - box.midX * s, ty: size.height / 2 - box.midY * s)
            func line(_ p: Path, _ c: Color, _ w: CGFloat) { g.stroke(p.applying(to), with: .color(c), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round)) }
            if lit { g.fill(whole.applying(to), with: .color(.card.opacity(0.5)), style: FillStyle(eoFill: true)) }
            g.fill(drawn.outline.applying(to), with: .color(.card), style: FillStyle(eoFill: true))
            let w = min(max(s * 14, 0.7), 4)
            for k in [TownStreets.Kind.further, .corner, .nearly] { line(drawn.kinds[k.rawValue], kind == k ? .ink : .muted.opacity(kind == nil ? 0.45 : 0.25), kind == k ? w * 1.4 : w) }
            line(drawn.kinds[0], .satsuma.opacity(kind == nil ? 1 : 0.55), w * 1.5)
            if kind == .nearly { line(drawn.missing, .satsuma, w * 2.2) }
            if let circle {
                let p = circle.applying(to)
                g.stroke(Path(ellipseIn: CGRect(x: p.x - 17, y: p.y - 17, width: 34, height: 34)), with: .color(.page), lineWidth: 7)
                g.stroke(Path(ellipseIn: CGRect(x: p.x - 17, y: p.y - 17, width: 34, height: 34)), with: .color(.satsuma), lineWidth: 3.5)
            }
        }
        .accessibilityHidden(true)
    }

    private func number(_ p: AreaProgress?) -> some View {
        let all = p?.total ?? 0, done = p?.covered ?? 0, share = all > 0 ? Double(done) / Double(all) : 0
        let what = countCycling ? "walked or cycled" : "walked"
        // A small share of a big town says little; the number of streets does.
        return VStack(alignment: .leading, spacing: 2) {
            Text(share >= 0.1 ? share.formatted(.percent.precision(.fractionLength(0))) : done == 1 ? "1 street" : "\(done.formatted()) streets")
                .font(.display(34, relativeTo: .largeTitle)).foregroundStyle(Color.satsuma).contentTransition(.numericText())
            Text(share >= 0.1 ? "\(done.formatted()) of \(all.formatted()) streets \(what)" : "\(what), of \(all.formatted())").foregroundStyle(Color.ink)
            Text("A street counts once you have covered 90% of it.").font(.footnote).foregroundStyle(Color.muted)
        }
        .accessibilityElement(children: .combine)
    }

    private func row(_ t: Town) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) { ForEach([t.city] + t.parts, id: \.id) { a in shape(t, a) } }.padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden).padding(.horizontal, -16)
    }

    private func shape(_ t: Town, _ a: Area) -> some View {
        let id = a.id == t.city.id ? nil : a.id, on = part == id, p = t.outline(a)
        return Button { pick(id) } label: {
            VStack(spacing: 6) {
                Canvas { g, size in
                    let b = p.boundingRect, s = min(size.width / max(b.width, 1), size.height / max(b.height, 1))
                    g.fill(p.applying(CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: size.width / 2 - b.midX * s, ty: size.height / 2 - b.midY * s)), with: .color(on ? .satsuma : .muted.opacity(0.45)), style: FillStyle(eoFill: true))
                }
                .frame(width: 52, height: 44)
                Text(id == nil ? "All of it" : a.name).font(.caption.weight(on ? .semibold : .regular)).foregroundStyle(on ? Color.ink : Color.muted)
                    .multilineTextAlignment(.center).lineLimit(2).frame(width: 84)
            }
            .padding(.vertical, 10).frame(width: 96, alignment: .top).frame(minHeight: 104, alignment: .top)
            .background(on ? Color.card : .clear, in: .rect(cornerRadius: 16, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func choice(_ k: TownStreets.Kind, _ title: String, _ line: String) -> some View {
        let n = drawn.counts[k.rawValue], on = kind == k
        return VStack(alignment: .leading, spacing: 12) {
            Button { withAnimation(still ? nil : .snappy) { kind = on ? nil : k; next = nil } } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline).foregroundStyle(Color.ink)
                        Text(line).font(.subheadline).foregroundStyle(Color.muted)
                    }
                    Spacer(minLength: 8)
                    Text(n.formatted()).font(.display(22, relativeTo: .title2)).monospacedDigit().foregroundStyle(on ? Color.satsuma : Color.ink)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).disabled(n == 0)
            if on, k != .further {
                if let next {
                    Text("Nearest to \(next.from.name): \(next.name)").font(.callout).foregroundStyle(Color.ink)
                    if next.to != nil { Button("Walk there") { choosing = true }.buttonStyle(PillButton(main: true)) }
                } else if searching { ProgressView("Looking for the nearest") }
            }
        }
        .padding(16)
        .background(Color.card, in: .rect(cornerRadius: 20, style: .continuous))
    }

    // MARK: - The work

    private func pick(_ id: Int64?) {
        withAnimation(still ? nil : .snappy) { part = id; next = nil; if let town { drawn = Self.draw(town, id) } }
    }

    private static func draw(_ t: Town, _ part: Int64?) -> Drawn {
        var d = Drawn()
        d.outline = t.outline(t.parts.first { $0.id == part } ?? t.city)
        for (s, lines) in zip(t.streets, t.paths) where part == nil || s.areas.contains(part!) {
            d.counts[s.kind.rawValue] += 1
            for l in lines { d.kinds[s.kind.rawValue].addPath(l) }
            for m in s.missing { d.missing.addLines(m.map(t.point)) }
        }
        return d
    }

    private func load() async {
        guard let diary = Recorder.shared.readDiary else { failed = true; return }
        let id = cityId, bike = countCycling
        let read = await Task.detached(priority: .userInitiated) { () -> Town? in
            guard let city = try? diary.area(id: id), let counts = try? Dictionary(diary.areaProgress(bike: bike).map { ($0.areaId, $0) }, uniquingKeysWith: { a, _ in a }),
                  let found = try? diary.town(city, bike: bike), !found.streets.isEmpty else { return nil }
            func share(_ a: Area) -> Double { counts[a.id].map { $0.total > 0 ? Double($0.covered) / Double($0.total) : 0 } ?? 0 }
            let b = city.bounds, near = (try? diary.areas(minLat: b.minLat, maxLat: b.maxLat, minLon: b.minLon, maxLon: b.maxLon)) ?? []
            let parts = Areas.neighbourhoods(of: city, in: near.filter { counts[$0.id] != nil }).sorted { (share($0), $1.name) > (share($1), $0.name) }
            var t = Town(city: city, parts: parts, counts: counts, streets: found.streets, paths: [], spots: (try? ExploreStore.spots(diary, here: nil)) ?? [])
            t.paths = found.streets.map { s in s.lines.map { l in Path { $0.addLines(l.map(t.point)) } } }
            return t
        }.value
        guard let read else { failed = true; return }
        drawn = Self.draw(read, nil); town = read
        if let k = DemoData.argument("-kind").flatMap(Int.init) { kind = TownStreets.Kind(rawValue: k) }
    }

    /// The street of the chosen kind nearest to a place you are often, with a walk there when it is within reach.
    private func findNext() async {
        guard let kind, kind != .further, let town, let diary = Recorder.shared.readDiary else { return }
        let part = part
        searching = true
        defer { searching = false }
        let found = await Task.detached(priority: .userInitiated) { () -> (String, (lat: Double, lon: Double), (lat: Double, lon: Double)?, ExploreStore.Look?, ExploreStore.Spot)? in
            var best: (d: Double, name: String, at: (lat: Double, lon: Double), from: ExploreStore.Spot)?
            for s in town.streets where s.kind == kind && (part == nil || s.areas.contains(part!)) {
                guard let name = s.name else { continue }
                for l in s.missing.isEmpty ? s.lines : s.missing {
                    let p = l[l.count / 2]
                    for from in town.spots { let d = Geo.distance(from.lat, from.lon, p.lat, p.lon); if d < best?.d ?? .infinity { best = (d, name, p, from) } }
                }
            }
            guard let b = best else { return nil }
            guard b.d < ExploreStore.radius * 0.8, let a = try? diary.around(lat: b.from.lat, lon: b.from.lon, radius: ExploreStore.radius),
                  let k = a.block(near: b.at, within: 40), case let c = a.blocks[k].coords, a.least(past: c[c.count / 2]) != nil else { return (b.name, b.at, nil, nil, b.from) }
            return (b.name, b.at, c[c.count / 2], ExploreStore.Look(around: a, trips: ExploreStore.trips(diary, a.lat, a.lon)), b.from)
        }.value
        guard !Task.isCancelled, let found else { return }
        withAnimation(still ? nil : .snappy) { next = (found.0, town.point(found.1), found.2, found.3, found.4) }
    }
}
