import Core
import Diary
import SwiftUI

/// One day: its map, its numbers, and the day told as stays, the trips between them and what was not recorded.
struct DayPage: View {
    let day: Date
    @State private var lines: [[(lat: Double, lon: Double)]] = []
    @State private var story: [StoryItem] = []
    @State private var facts: (distance: Double, moving: TimeInterval, steps: Int?, new: Int)?
    @State private var picture: UIImage?
    @State private var tried = false   // the picture is made, or can't be: until then its spot is kept, so nothing jumps
    @State private var frame: DaySnapshot.Frame?
    @State private var moments: DayMoments?
    @State private var at = 12.0
    @State private var listed = false
    @State private var renaming: Place?
    @State private var confirmingDelete = false
    @State private var deleteFailed = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("countCycling") private var countCycling = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 0) {
                    if !tried || picture != nil { map }
                    if let moments {
                        DayStrip(moments: moments, at: $at) { stay in
                            Task { renaming = await PlaceService.pin(lat: stay.lat, lon: stay.lon, placeId: stay.placeId) }
                        }
                        .padding(16)
                    }
                }
                .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
                .clipShape(.rect(cornerRadius: 22, style: .continuous))
                if let f = facts {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 16) {
                        fact(Format.distance(f.distance), "moved")
                        fact(Format.duration(f.moving), "moving")
                        if let s = f.steps { fact(s.formatted(), "steps") }
                        fact("+\(f.new)", "new streets", accent: f.new > 0)
                    }
                    .padding(16)
                    .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
                }
                if story.isEmpty {
                    if facts != nil { Text("Nothing recorded").font(.subheadline).foregroundStyle(Color.muted) }
                } else {
                    DisclosureGroup(isExpanded: $listed) {
                    // The places of the day on a line; the line between two places is the trip, dashed where nothing was recorded.
                    VStack(spacing: 0) {
                        ForEach(Array(story.enumerated()), id: \.offset) { i, item in row(item, first: i == 0, last: i == story.count - 1) }
                    }
                    } label: { Text("Stops and trips").foregroundStyle(Color.ink).frame(minHeight: 40) }
                    .tint(Color.satsuma)
                    .padding(.horizontal, 16).padding(.vertical, 4)
                    .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
                }
            }
            .padding(16)
        }
        .background(Color.page)
        .navigationTitle(Format.dayTitle(day))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button("Delete this day", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("More")
        }
        .alert(DeletePeriodSheet.failed, isPresented: $deleteFailed) { Button("OK") {} }
        .confirmationDialog("Delete \(DeletePeriodSheet.label(day, day))?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { if await DeleteData.days(day, day) != nil { dismiss() } else { deleteFailed = true } } }
        } message: {
            Text("Everything recorded on this day goes: its lines, places you stayed, steps. This cannot be undone.")
        }
        .task(id: scheme) { await load() }
        .sheet(item: $renaming, onDismiss: { Task { await load() } }) { PlaceSheet(place: $0) }
    }

    /// The day on the map, with a dot where you were at the time below it.
    private var map: some View {
        Button {
            AppNav.shared.showDay = day
            AppNav.shared.tab = 0
        } label: {
            GeometryReader { g in
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(Color.inset)
                    if let picture { Image(uiImage: picture).resizable().frame(width: g.size.width, height: g.size.height) } else { ProgressView().frame(width: g.size.width, height: g.size.height) }
                    if let frame, let p = moments?.position(at: at) {
                        Circle().fill(Color.satsuma).stroke(Color.page, lineWidth: 3).frame(width: 18, height: 18)
                            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                            .position(frame.point(p.lat, p.lon, in: g.size))
                    }
                }
            }
            .aspectRatio(Self.shape.width / Self.shape.height, contentMode: .fit)
            .clipped()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Map of this day")
        .accessibilityHint("Shows this day on the map")
    }

    private static let shape = CGSize(width: 360, height: 220)

    private func fact(_ value: String, _ caption: String, accent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.display(30, relativeTo: .title)).foregroundStyle(accent ? Color.satsuma : Color.ink)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(caption).font(.caption).foregroundStyle(Color.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// One stop on the timeline: icon on the line, a title, and its times or distance below.
    private func entry(icon: String, tint: Color, title: String, first: Bool, last: Bool, @ViewBuilder detail: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Rectangle().fill(first ? Color.clear : Color.inset).frame(width: 2, height: 10)
                Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
                    .frame(width: 30, height: 30).background(Color.inset, in: .circle)
                Rectangle().fill(last ? Color.clear : Color.inset).frame(width: 2).frame(maxHeight: .infinity)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(Color.ink)
                detail().font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
            }
            .padding(.top, 14).padding(.bottom, 12)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func row(_ item: StoryItem, first: Bool, last: Bool) -> some View {
        switch item {
        case let .stay(name, placeId, start, end):
            Button {
                renaming = placeId.flatMap { id in PlaceService.shared.places.first { $0.id == id } }
            } label: {
                entry(icon: "mappin", tint: Color.satsuma, title: name, first: first, last: last) { Text(span(start, end)) }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(placeId == nil)
            .accessibilityHint(placeId == nil ? "" : "Rename this place")
        case let .trip(_, _, time, distance):   // time and distance only: the way of travelling stays internal
            between("\(Format.time(time)), \(Format.distance(distance))", spoken: "Trip")
        case let .gap(start, end):
            between("Nothing recorded, \(Format.time(end.timeIntervalSince(start)))", dashed: true)
        }
    }

    /// The line between two places with a short text beside it.
    private func between(_ text: String, spoken: String? = nil, dashed: Bool = false) -> some View {
        HStack(spacing: 12) {
            VerticalLine().stroke(dashed ? Color.muted : Color.inset, style: StrokeStyle(lineWidth: 2, dash: dashed ? [2, 5] : []))
                .frame(width: 30)
                .accessibilityHidden(true)
            Text(text).font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted).padding(.vertical, 8)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 36)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spoken.map { "\($0), \(text)" } ?? text)
    }

    private func span(_ a: Date, _ b: Date) -> String {
        "\(a.formatted(date: .omitted, time: .shortened)) – \(b.formatted(date: .omitted, time: .shortened))"
    }

    private func load() async {
        guard let diary = Recorder.shared.readDiary else { return }
        let day = day, bike = countCycling, places = PlaceService.shared.places
        let end = Calendar.current.date(byAdding: .day, value: 1, to: day)!, key = Days.key(day, .current), now = Date()
        let names = Dictionary(places.filter { $0.isRecalled(at: now) }.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        // In the clock of where you were that day, also after a trip across time zones.
        moments = await Task.detached(priority: .userInitiated) { () -> DayMoments? in
            guard let local = try? diary.zones().days(from: day.addingTimeInterval(-86_400), to: end.addingTimeInterval(86_400)).first(where: { $0.key == key }),
                  let spans = try? diary.spans(from: local.start, to: local.end), let stays = try? diary.stays(from: local.start, to: local.end),
                  let points = try? diary.points(from: local.start, to: local.end) else { return nil }
            return DayMoments(day: local, stays: stays.compactMap { s in
                local.hours(s.span.start, s.span.end).map {
                    DayMoments.Stay(hours: $0, start: s.span.start, end: s.span.end, lat: s.span.lat, lon: s.span.lon,
                                    placeId: s.placeId, name: s.placeId.flatMap { names[$0] ?? nil })
                }
            }, recorded: spans.filter { $0.kind != .stay }.compactMap { local.hours($0.start, $0.end) },
               track: points.filter { $0.hAcc <= 200 }.map { (local.clock($0.t), $0.lat, $0.lon) })
        }.value
        let read = await Task.detached(priority: .userInitiated) { () -> ([TripLine], [StoryItem], (Double, TimeInterval, Int?, Int))? in
            guard let lines = try? diary.tripLines(from: day, to: end), let visits = try? diary.stayVisits(from: day, to: end),
                  let points = try? diary.points(from: day, to: end) else { return nil }
            let story = DayStory.build(day: day, visits: visits, places: places, lines: lines, recorded: points.map(\.t)) { lat, lon in
                // The nearest named street within about 60 m, from the downloaded street maps only.
                let near = (try? diary.ways(minLat: lat - 0.0006, maxLat: lat + 0.0006, minLon: lon - 0.001, maxLon: lon + 0.001)) ?? []
                return near.filter { $0.name != nil && $0.countable }
                    .min { a, b in
                        a.coords.map { Geo.distance(lat, lon, $0.lat, $0.lon) }.min()! < b.coords.map { Geo.distance(lat, lon, $0.lat, $0.lon) }.min()!
                    }?.name
            }
            let summary = (try? diary.days())?.first { $0.summary.day == key }
            let new = (try? diary.newStreets(from: day, to: end, bike: bike)) ?? 0
            return (lines, story, (summary?.summary.distance ?? 0, summary?.summary.movingTime ?? 0, summary?.steps, new))
        }.value
        guard let read else { return }
        lines = read.0.map { $0.coords.map { (lat: $0.lat, lon: $0.lon) } }
        story = read.1
        facts = (read.2.0, read.2.1, read.2.2, read.2.3)
        // A day at home has no line, but still a place.
        let shown = lines + (moments?.stays.map { [(lat: $0.lat, lon: $0.lon)] } ?? [])
        if picture == nil, let m = moments {   // start at the longest stay, away from where the day began if there is one
            let later = m.stays.filter { $0.hours.lowerBound > 0 }
            if let s = (later.isEmpty ? m.stays : later).max(by: { $0.end.timeIntervalSince($0.start) < $1.end.timeIntervalSince($1.start) }) {
                at = (s.hours.lowerBound + s.hours.upperBound) / 2
            }
        }
        picture = await DaySnapshot.image(key: key, lines: shown, dark: scheme == .dark, size: Self.shape)
        frame = DaySnapshot.frame(key: key, lines: shown, dark: scheme == .dark, size: Self.shape)
        tried = true
    }
}

private struct VerticalLine: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        return p
    }
}
