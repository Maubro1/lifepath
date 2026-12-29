import Core
import Diary
import SwiftUI

/// The pages under "Your habits" in the You tab.
enum Habit: String, Hashable { case outside, sleep, edges }

/// Days with their time outside, and the nights, read off the main actor in one go.
struct HabitData: Sendable {
    var outside: OutsideDays
    var nights: [Night]
    var spots: [SleepSpot]            // most nights first
    var names: [Int64: String]        // of places on the map, or once named
    var choices: [SleepColours.Choice]
    private(set) var colours: [Int?]   // per spot, see `SleepColours`

    private static let key = "sleepColours"   // in the diary, so it comes along in every backup

    static func read(_ diary: Diary, now: Date = Date()) throws -> HabitData? {
        let spans = try diary.spans()
        guard let first = spans.first?.start else { return nil }
        let days = try diary.zones().days(from: first, to: now)
        let places = try diary.places().filter { $0.isRecalled(at: now) }
        let pins = places.compactMap { p in p.pin.map { (id: p.id, lat: $0.lat, lon: $0.lon) } }
        let known = Nights.find(days, stays: try diary.stays().map { ($0.span, $0.placeId) }, pins: pins, fixed: try diary.nightsByHand())
        // Most nights first, so a spot's colour says how much of home it is.
        let order = known.spots.indices.sorted { (known.spots[$0].nights, $1) > (known.spots[$1].nights, $0) }
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        var nights = known.nights.map { n in var n = n; n.spot = n.spot.flatMap { rank[$0] }; return n }
        // Last night is told once it is over; until then a missing one is no question.
        if let last = nights.last, last.spot == nil, let today = days.last, today.clock(now) < 12 { nights.removeLast() }
        let spots = order.map { known.spots[$0] }
        let choices = (try diary.meta(key)).flatMap { try? JSONDecoder().decode([SleepColours.Choice].self, from: Data($0.utf8)) } ?? []
        return HabitData(outside: OutsideDays(Outside.days(days, spans), firstWeekday: Calendar.current.firstWeekday), nights: nights, spots: spots,
                         names: Dictionary(uniqueKeysWithValues: places.compactMap { p in p.name.map { (p.id, $0) } }), choices: choices, colours: SleepColours.of(spots, choices))
    }

    static func load() async -> HabitData? {
        guard let diary = await Recorder.shared.readDiary else { return nil }
        return await Task.detached(priority: .userInitiated) { try? read(diary) }.value
    }

    /// Shows the new colour at once and keeps it.
    mutating func choose(_ colour: Int, for spot: Int) {
        choices = SleepColours.choosing(colour, for: spots[spot], in: choices)
        colours = SleepColours.of(spots, choices)
        guard let text = try? JSONEncoder().encode(choices) else { return }
        Task { @MainActor in
            guard let diary = Recorder.shared.readDiary else { return }
            await Task.detached { try? diary.setMeta(HabitData.key, String(decoding: text, as: UTF8.self)) }.value
        }
    }

    func colour(_ spot: Int) -> Color { SleepWeeks.colour(colours[spot]) }
    func name(_ spot: Int) -> String { spots[spot].placeId.flatMap { names[$0] } ?? "No name" }
}

/// Three small pictures that open their page.
struct HabitCards: View {
    let data: HabitData
    let world: WorldEdges?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your habits").font(.display(22, relativeTo: .title2)).foregroundStyle(Color.ink)
            let days = data.outside.days.count, span = min(max(days, 14), 90)
            card(.outside, "Time outside", data.outside.facts(0..<days).peak.map { "Most often from \(Format.clock(Double($0.lowerBound))) to \(Format.clock(Double($0.upperBound)))" }) {
                OutsideChart(set: data.outside, frame: OutsideFrame(first: Double(max(0, days - span)), span: Double(span), width: 1)).frame(height: 96)
            }
            if !data.nights.isEmpty {
                card(.sleep, "Where you slept", nil) { SleepWeeks(data: data, weeks: 3, tap: nil) }
            }
            if let world {
                card(.edges, "The edges of your world", world.steps.last.flatMap { $0.across < 1000 ? nil : "\(Int(($0.across / 1000).rounded())) km across" }) { WorldShape(outline: world.everyday).frame(height: 96) }
            }
        }
    }

    private func card(_ page: Habit, _ title: String, _ line: String?, @ViewBuilder picture: () -> some View) -> some View {
        NavigationLink(value: page) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline).foregroundStyle(Color.ink)
                        if let line { Text(line).font(.subheadline).foregroundStyle(Color.muted) }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted).accessibilityHidden(true)
                }
                picture().allowsHitTesting(false).accessibilityHidden(true)
            }
            .padding(16)
            .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Two facts beside each other, title above value, in the calm cards of the You tab.
struct FactGrid: View {
    let facts: [(title: String, value: String)]
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
            ForEach(facts, id: \.title) { f in
                VStack(alignment: .leading, spacing: 4) {
                    Text(f.title).font(.footnote).foregroundStyle(Color.muted)
                    Text(f.value).font(.display(20, relativeTo: .title3)).foregroundStyle(Color.ink).lineLimit(1).minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.card, in: .rect(cornerRadius: 18, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
    }
}
