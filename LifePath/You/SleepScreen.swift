import Core
import Diary
import SwiftUI

/// Weeks under each other, one bar per stay. Nights carry the date of their evening.
struct SleepWeeks: View {
    let data: HabitData
    let weeks: Int
    let tap: ((_ nights: ArraySlice<Night>) -> Void)?
    @ScaledMetric private var bar: CGFloat = 30

    private struct Piece: Identifiable { var id: Int; var column: Int; var nights: ArraySlice<Night>; var goesOn: Bool; var cameFrom: Bool; var length: Int }

    /// The nights in calendar weeks: `offset` empty cells before the first.
    private var rows: [[Piece]] {
        let n = data.nights, cal = Calendar.current
        guard let first = n.first else { return [] }
        let offset = (cal.component(.weekday, from: first.date) - cal.firstWeekday + 7) % 7
        func joined(_ a: Int, _ b: Int) -> Bool { n[a].spot != nil && n[a].spot == n[b].spot && !n[a].byHand && !n[b].byHand }
        var out: [[Piece]] = [], i = 0
        while i < n.count {
            var j = i
            while j + 1 < n.count, joined(j, j + 1) { j += 1 }
            var a = i
            while a <= j {
                let row = (a + offset) / 7, end = min(j, row * 7 + 6 - offset)
                while out.count <= row { out.append([]) }
                out[row].append(Piece(id: a, column: (a + offset) % 7, nights: n[a...end], goesOn: end < j, cameFrom: a > i, length: j - i + 1))
                a = end + 1
            }
            i = j + 1
        }
        return out
    }

    var body: some View {
        VStack(spacing: 8) {
            if tap != nil {
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { d in
                        Text(Calendar.current.veryShortStandaloneWeekdaySymbols[(d + Calendar.current.firstWeekday - 1) % 7]).frame(maxWidth: .infinity)
                    }
                }
                .font(.caption).foregroundStyle(Color.muted).accessibilityHidden(true)
            }
            LazyVStack(spacing: tap == nil ? 5 : 10) {
                ForEach(rows.suffix(weeks), id: \.first?.id) { row in week(row) }
            }
        }
    }

    private func week(_ row: [Piece]) -> some View {
        GeometryReader { g in
            let cell = g.size.width / 7
            ForEach(row) { p in
                VStack(alignment: .leading, spacing: 3) {
                    if tap != nil {
                        HStack(spacing: 0) {
                            ForEach(Array(p.nights), id: \.day) { n in
                                Text(date(n, first: p.id == 0 && n.day == p.nights.first?.day)).frame(width: cell, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .font(.caption2.monospacedDigit()).foregroundStyle(Color.muted).lineLimit(1).padding(.leading, 6)
                        .frame(height: bar * 0.5)
                        .accessibilityHidden(true)
                    }
                    Button { tap?(p.nights) } label: { stay(p) }
                        .buttonStyle(.plain)
                        .disabled(tap == nil)
                        .frame(width: cell * CGFloat(p.nights.count) - (p.goesOn ? 0 : 4), height: bar)
                }
                .offset(x: cell * CGFloat(p.column))
            }
        }
        .frame(height: tap == nil ? bar * 0.55 : bar * 1.5 + 3)
        .clipped()
    }

    private func date(_ n: Night, first: Bool) -> String {
        let day = Calendar.current.component(.day, from: n.date)
        return first || day == 1 ? n.date.formatted(.dateTime.day().month(.abbreviated)) : "\(day)"
    }

    @ViewBuilder private func stay(_ p: Piece) -> some View {
        let r: CGFloat = 8, spot = p.nights.first?.spot
        let shape = UnevenRoundedRectangle(topLeadingRadius: p.cameFrom ? 0 : r, bottomLeadingRadius: p.cameFrom ? 0 : r,
                                           bottomTrailingRadius: p.goesOn ? 0 : r, topTrailingRadius: p.goesOn ? 0 : r, style: .continuous)
        let when = p.nights.first!.date.formatted(.dateTime.weekday(.wide).day().month(.wide))
        ZStack {
            if let spot {
                shape.fill(Self.colour(spot))
                if p.nights.first?.byHand == true { shape.strokeBorder(Color.page.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])).padding(2) }
                if tap != nil {
                    HStack(spacing: 4) {
                        Text(data.name(spot)).lineLimit(1).minimumScaleFactor(0.65)
                        if p.length > 1, !p.goesOn, p.nights.count > 1 || p.length > 1 { Spacer(minLength: 2); Text("\(p.length)").monospacedDigit() }
                    }
                    .font(p.nights.count == 1 ? .caption2.weight(.semibold) : .footnote.weight(.semibold))
                    .foregroundStyle(Self.text(spot)).padding(.horizontal, p.nights.count == 1 ? 4 : 10)
                }
            } else {
                shape.strokeBorder(Color.muted.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                if tap != nil { Text("?").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted) }
            }
        }
        .contentShape(.rect)
        .accessibilityElement()
        .accessibilityLabel(spot.map { "\(data.name($0)), \(p.length) \(p.length == 1 ? "night" : "nights") from \(when)" } ?? "\(when), not known")
        .accessibilityAddTraits(.isButton)
    }

    private static let colours = [Palette.satsuma, Palette.earth, Palette.sand, Palette.navy, Palette.mustard, Palette.plum]
    static func colour(_ spot: Int) -> Color { spot < colours.count ? Color(UIColor(colours[spot])) : Color(UIColor(Palette.unsure)) }
    /// White or dark text, whichever reads better on the bar.
    private static func text(_ spot: Int) -> Color {
        let c = spot < colours.count ? colours[spot] : Palette.unsure
        func best(_ on: UInt32) -> UInt32 { Palette.contrast(on, 0xFFFFFF) >= 4.3 ? 0xFFFFFF : Palette.text.light }
        return Color(UIColor(Hex(light: best(c.light), dark: best(c.dark))))
    }
}

/// Where you slept, week by week. A tap on a bar names the place, a tap on a question mark fills it in.
struct SleepScreen: View {
    @State private var data: HabitData?
    @State private var all = false
    @State private var opened: Place?
    @State private var asking: Night?
    @State private var busy = false

    var body: some View {
        ScrollView {
            if let d = data {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Every bar is one stay").font(.subheadline).foregroundStyle(Color.muted)
                    if !all, d.nights.count > 70 { Button("Show earlier weeks") { all = true }.font(.subheadline.weight(.semibold)) }
                    SleepWeeks(data: d, weeks: all ? .max : 10) { nights in
                        guard let n = nights.first else { return }
                        if n.byHand || n.spot == nil { asking = n } else { open(d.spots[n.spot!]) }
                    }
                    list(d)
                    Text("Tap a bar to name the place, a question mark to fill it in.").font(.footnote).foregroundStyle(Color.muted)
                }
                .padding(16)
                .disabled(busy)
                .overlay { if busy { ProgressView().controlSize(.large) } }
            } else { ProgressView().padding(.top, 80) }
        }
        .background(Color.page)
        .navigationTitle("Where you slept")
        .navigationBarTitleDisplayMode(.inline)
        .task { data = await HabitData.load(); if DemoData.argument("-tap") != nil, let d = data, let s = d.spots.first(where: { $0.placeId == nil }) { open(s) } }
        .sheet(item: $opened, onDismiss: { Task { data = await HabitData.load() } }) { PlaceSheet(place: $0) }
        .confirmationDialog(asking.map { "Where did you sleep on \($0.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))?" } ?? "",
                            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), titleVisibility: .visible, presenting: asking) { n in
            if let d = data {
                ForEach(Array(d.spots.indices.filter { d.spots[$0].placeId != nil }.prefix(6)), id: \.self) { i in
                    Button(d.name(i)) { fill(n, d.spots[i]) }
                }
                if n.byHand { Button("Not known", role: .destructive) { fill(n, nil) } }
            }
        }
    }

    private func list(_ d: HabitData) -> some View {
        VStack(spacing: 0) {
            ForEach(d.spots.indices.prefix(12), id: \.self) { i in
                Button { open(d.spots[i]) } label: { row(SleepWeeks.colour(i), d.name(i), d.spots[i].nights) }.buttonStyle(.plain)
            }
            let unknown = d.nights.filter { $0.spot == nil }.count
            if unknown > 0 { row(nil, "Not known", unknown) }
        }
        .padding(.vertical, 6)
        .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
    }

    private func row(_ colour: Color?, _ name: String, _ nights: Int) -> some View {
        HStack(spacing: 12) {
            if let colour { RoundedRectangle(cornerRadius: 4).fill(colour).frame(width: 16, height: 16) } else {
                RoundedRectangle(cornerRadius: 4).strokeBorder(Color.muted, style: StrokeStyle(lineWidth: 1, dash: [3, 2])).frame(width: 16, height: 16)
            }
            Text(name).foregroundStyle(colour == nil ? Color.muted : Color.ink)
            Spacer()
            Text("\(nights) \(nights == 1 ? "night" : "nights")").font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(colour == nil ? Color.muted : Color.ink)
        }
        .padding(.horizontal, 16).frame(minHeight: 40)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func open(_ s: SleepSpot) {
        busy = true
        Task { opened = await PlaceService.pin(lat: s.lat, lon: s.lon, placeId: s.placeId); busy = false }
    }

    private func fill(_ n: Night, _ spot: SleepSpot?) {
        guard let diary = Recorder.shared.readDiary else { return }
        Task {
            await Task.detached { try? diary.setNight(n.day, at: spot.map { ($0.lat, $0.lon) }) }.value
            data = await HabitData.load()
        }
    }
}
