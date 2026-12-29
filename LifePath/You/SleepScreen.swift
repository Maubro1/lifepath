import Core
import Diary
import MapKit
import SwiftUI

/// Weeks under each other, one bar per stay. Nights carry the date of their evening.
struct SleepWeeks: View {
    let data: HabitData
    let weeks: Int
    var lit: Int?   // one place lit, the rest pale
    var tight = false   // closer together, so as many weeks fit above and below the open palette
    let tap: ((_ nights: ArraySlice<Night>) -> Void)?
    @ScaledMetric private var tall: CGFloat = 30
    private var bar: CGFloat { tight ? tall * 0.8 : tall }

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
            LazyVStack(spacing: tap == nil ? 5 : 10) {
                ForEach(rows.suffix(weeks), id: \.first!.id) { row in week(row) }
            }
            .scrollTargetLayout()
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
                shape.fill(data.colour(spot))
                if p.nights.first?.byHand == true { shape.strokeBorder(Color.page.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])).padding(2) }
                if tap != nil {
                    HStack(spacing: 4) {
                        let end = p.length > 1 && !p.goesOn, narrow = end && p.nights.count == 1   // the last day of a longer stay: the number alone fits
                        if !narrow { Text(data.name(spot)).lineLimit(1).minimumScaleFactor(0.65) }
                        if end { if !narrow { Spacer(minLength: 2) }; Text("\(p.length)").font(.footnote.weight(.semibold)).monospacedDigit() }
                    }
                    .font(p.nights.count == 1 ? .caption2.weight(.semibold) : .footnote.weight(.semibold))
                    .foregroundStyle(Self.text(data.colours[spot])).padding(.horizontal, p.nights.count == 1 ? 4 : 10)
                }
            } else {
                shape.strokeBorder(Color.muted.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                if tap != nil { Text("?").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted) }
            }
        }
        .opacity(lit == nil || lit == spot ? 1 : 0.16)
        .contentShape(.rect)
        .accessibilityElement()
        .accessibilityLabel(spot.map { "\(data.name($0)), \(p.length) \(p.length == 1 ? "night" : "nights") from \(when)" } ?? "\(when), not known")
        .accessibilityAddTraits(.isButton)
    }

    static func hex(_ colour: Int?) -> Hex { colour.map { SleepColours.all[$0] } ?? Palette.unsure }
    static func colour(_ colour: Int?) -> Color { Color(UIColor(hex(colour))) }
    /// White or dark text, whichever reads better on the bar.
    static func text(_ colour: Int?) -> Color {
        let c = hex(colour)
        func best(_ on: UInt32) -> UInt32 { Palette.contrast(on, 0xFFFFFF) >= 4.3 ? 0xFFFFFF : Palette.text.light }
        return Color(UIColor(Hex(light: best(c.light), dark: best(c.dark))))
    }
}

/// A row per month with a bar per stay: years on one screen.
private struct SleepMonths: View {
    let data: HabitData
    let lit: Int?
    let open: (_ night: Int) -> Void

    private struct Month: Identifiable { var id: Date; var bars: [(from: Int, nights: Int, spot: Int?)]; var first: Int }

    private var months: [Month] {
        let cal = Calendar.current
        var out: [Month] = []
        for (i, n) in data.nights.enumerated() {
            let month = cal.dateInterval(of: .month, for: n.date)?.start ?? n.date, day = cal.component(.day, from: n.date) - 1
            if out.last?.id != month { out.append(Month(id: month, bars: [], first: i)) }
            let m = out.count - 1
            if let b = out[m].bars.last, b.spot == n.spot, b.from + b.nights == day { out[m].bars[out[m].bars.count - 1].nights += 1 } else { out[m].bars.append((day, 1, n.spot)) }
        }
        return out
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            let all = months
            ForEach(Array(all.enumerated()), id: \.element.id) { i, m in
                let year = Calendar.current.component(.year, from: m.id)
                if i == 0 || Calendar.current.component(.year, from: all[i - 1].id) != year {
                    Text(String(year)).font(.display(20, relativeTo: .title3)).foregroundStyle(Color.ink).padding(.top, i == 0 ? 0 : 12)
                }
                Button { open(m.first) } label: {
                    HStack(spacing: 10) {
                        Text(m.id.formatted(.dateTime.month(.abbreviated))).font(.subheadline).foregroundStyle(Color.muted).frame(width: 40, alignment: .leading)
                        GeometryReader { g in
                            let day = g.size.width / 31
                            ForEach(Array(m.bars.enumerated()), id: \.offset) { _, b in
                                Group {
                                    if let s = b.spot { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(data.colour(s)).opacity(lit == nil || lit == s ? 1 : 0.16) } else { Circle().fill(Color.muted).frame(width: 3, height: 3) }
                                }
                                .frame(width: max(2, day * CGFloat(b.nights) - 1.5), height: 22).offset(x: day * CGFloat(b.from))
                            }
                        }
                        .frame(height: 22)
                    }
                    .frame(minHeight: 34).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(m.id.formatted(.dateTime.month(.wide).year()))
                .accessibilityHint("Opens its weeks")
            }
        }
    }
}

/// Where you slept, week by week, newest at the bottom. A tap on a bar opens the place, a tap on a question mark fills it in.
struct SleepScreen: View {
    @State private var data: HabitData?
    @State private var months = DemoData.argument("-months") != nil
    @State private var lit = DemoData.argument("-lit").flatMap(Int.init)
    @State private var painting = DemoData.argument("-colours") != nil   // the palette: swipe the calendar down to open it, up to close it
    @State private var lent = false      // `lit` came with the palette and goes with it
    @State private var touched: CGFloat?   // where the calendar was when the finger came down
    @State private var top: Int?   // the first night of the topmost week in view
    @State private var opened: Place?
    @State private var asking: Night?
    @State private var busy = false

    var body: some View {
        Group {
            if let d = data {
                if d.nights.isEmpty {
                    ContentUnavailableView("Your first night appears tomorrow", systemImage: "moon", description: Text("Every night becomes a piece of a bar."))
                } else { VStack(spacing: 0) { header(d); nights(d) } }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .background(Color.page)
        .navigationTitle("Where you slept")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if let d = data, d.nights.count > 27 { Button(months ? "Weeks" : "Months") { top = nil; months.toggle() } } }
        .task { data = await HabitData.load(); if DemoData.argument("-ask") != nil { asking = data?.nights.last { $0.spot == nil } } }
        .sheet(item: $opened, onDismiss: { Task { data = await HabitData.load() } }) { PlaceSheet(place: $0) }
        .sheet(item: $asking) { n in if let d = data { NightSheet(night: n, data: d) { fill(n, $0) } } }
    }

    private func header(_ d: HabitData) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(months ? "\(d.nights.filter { $0.spot != nil }.count) nights" : month(d)).font(.display(24, relativeTo: .title2)).foregroundStyle(Color.ink)
                .contentTransition(.numericText()).padding(.horizontal, 16)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(d.spots.indices, id: \.self) { i in
                        Button { withAnimation(.snappy) { lit = lit == i && !painting ? nil : i; lent = lent && painting } } label: {
                            HStack(spacing: 8) {
                                Circle().fill(d.colour(i)).frame(width: 11, height: 11)
                                Text(d.name(i)).foregroundStyle(Color.ink)
                                Text("\(d.spots[i].nights)").foregroundStyle(Color.muted).monospacedDigit()
                                if lit == i, longest(d, i) > 1 { Text("longest \(longest(d, i))").foregroundStyle(Color.muted) }
                            }
                            .font(.subheadline.weight(.medium)).padding(.horizontal, 14).frame(minHeight: 44)
                            .background(lit == i ? Color.inset : Color.card, in: .capsule)
                            .opacity(lit == nil || lit == i ? 1 : 0.5)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(d.name(i)), \(d.spots[i].nights) nights")
                        .accessibilityAddTraits(lit == i ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            if painting { swatches(d, lit ?? 0) }
            Button(painting ? "Close colors" : "Colors") { paint(!painting) }.buttonStyle(Handle()).frame(maxWidth: .infinity)
            if !months {
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { n in
                        Text(Calendar.current.veryShortStandaloneWeekdaySymbols[(n + Calendar.current.firstWeekday - 1) % 7]).frame(maxWidth: .infinity)
                    }
                }
                .font(.caption).foregroundStyle(Color.muted).padding(.horizontal, 16).accessibilityHidden(true)
            }
        }
        .padding(.top, 8).padding(.bottom, 6)
        .contentShape(.rect)
        .simultaneousGesture(DragGesture(minimumDistance: 16).onEnded { g in
            let y = g.translation.height
            if abs(y) > 24, abs(y) > 1.5 * abs(g.translation.width) { paint(y > 0) }
        })
        .sensoryFeedback(.selection, trigger: painting)
    }

    private func paint(_ on: Bool) {
        guard on != painting else { return }
        withAnimation(.snappy) {
            if on, lit == nil { lit = 0; lent = true }
            if !on, lent { lit = nil; lent = false }
            painting = on
        }
    }

    /// The short bar that says there is something to pull out.
    private struct Handle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Capsule().fill(Color.muted.opacity(configuration.isPressed ? 0.8 : 0.4)).frame(width: 36, height: 5)
                .frame(width: 88, height: 22).contentShape(.rect)
                .accessibilityRepresentation { configuration.label }
        }
    }

    /// The palette, for the place that is lit.
    private func swatches(_ d: HabitData, _ spot: Int) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                ForEach(SleepColours.all.indices, id: \.self) { c in
                    let on = d.colours[spot] == c
                    Button { withAnimation(.snappy) { data?.choose(c, for: spot) } } label: {
                        Circle().fill(SleepWeeks.colour(c)).frame(width: 30, height: 30)
                            .overlay { if on { Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(SleepWeeks.text(c)) } }
                            .frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Color \(c + 1) for \(d.name(spot))")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 9)
        }
        .scrollIndicators(.hidden)
        .sensoryFeedback(.selection, trigger: d.colours[spot])
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func nights(_ d: HabitData) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                Group {
                    if months {
                        SleepMonths(data: d, lit: painting ? nil : lit) { n in
                            months = false
                            Task { try? await Task.sleep(for: .milliseconds(50)); reader.scrollTo(week(d, n), anchor: .top) }
                        }
                    } else {
                        SleepWeeks(data: d, weeks: .max, lit: painting ? nil : lit, tight: painting) { nights in
                            guard let n = nights.first else { return }
                            if n.byHand || n.spot == nil { asking = n } else { open(d.spots[n.spot!]) }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            .id(months)   // each opens at its newest end
            .defaultScrollAnchor(d.nights.count > 35 ? .bottom : .top)
            .defaultScrollAnchor(.top, for: .alignment)   // a short list begins at the top
            .scrollPosition(id: $top, anchor: .top)
            .onScrollPhaseChange { _, phase, context in
                touched = phase == .interacting ? context.geometry.contentOffset.y + context.geometry.contentInsets.top : nil
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
                guard let touched else { return }
                if y < -44 { paint(true) } else if y - touched > 24 { paint(false) }   // pulled down past its first week, or pushed up
            }
            .disabled(busy)
            .overlay { if busy { ProgressView().controlSize(.large) } }
        }
    }

    /// The first night in the same week, which names its row.
    private func week(_ d: HabitData, _ n: Int) -> Int {
        let cal = Calendar.current, offset = (cal.component(.weekday, from: d.nights[0].date) - cal.firstWeekday + 7) % 7
        return max(0, (n + offset) / 7 * 7 - offset)
    }

    private func month(_ d: HabitData) -> String {
        let i = min((top ?? d.nights.count - 1) + (top == nil ? 0 : 10), d.nights.count - 1)
        return d.nights[max(0, i)].date.formatted(.dateTime.month(.wide).year())
    }

    private func longest(_ d: HabitData, _ spot: Int) -> Int {
        d.nights.reduce(into: (best: 0, run: 0)) { x, n in x.run = n.spot == spot ? x.run + 1 : 0; x.best = max(x.best, x.run) }.best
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

/// A night the phone doesn't know: a few likely places to choose from, on a map.
private struct NightSheet: View {
    let night: Night
    let data: HabitData
    let choose: (SleepSpot?) -> Void
    @Environment(\.dismiss) private var dismiss

    /// Where you slept before and after it, then where you sleep most.
    private var guesses: [Int] {
        guard let i = data.nights.firstIndex(where: { $0.day == night.day }) else { return [] }
        let near = [data.nights[..<i].last { $0.spot != nil }?.spot, data.nights[(i + 1)...].first { $0.spot != nil }?.spot, night.spot].compactMap { $0 }
        var out: [Int] = []
        for s in near + Array(data.spots.indices) where !out.contains(s) && out.count < 4 { out.append(s) }
        return out
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Map(interactionModes: [.pan, .zoom]) {
                    ForEach(guesses, id: \.self) { g in
                        Annotation(data.name(g), coordinate: CLLocationCoordinate2D(latitude: data.spots[g].lat, longitude: data.spots[g].lon)) { PinDot(colour: data.colour(g)) }
                    }
                }
                .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
                .frame(height: 260)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Where did you sleep?").font(.display(26, relativeTo: .title)).foregroundStyle(Color.ink)
                    Text(night.date.formatted(.dateTime.weekday(.wide).day().month(.wide))).foregroundStyle(Color.muted).padding(.bottom, 4)
                    ForEach(guesses, id: \.self) { g in
                        Button { choose(data.spots[g]); dismiss() } label: {
                            HStack(spacing: 12) {
                                Circle().fill(data.colour(g)).frame(width: 13, height: 13)
                                Text(data.name(g)).font(.headline).foregroundStyle(Color.ink)
                                Spacer(minLength: 0)
                                if night.byHand, night.spot == g { Image(systemName: "checkmark").foregroundStyle(Color.satsuma) }
                            }
                            .padding(.horizontal, 16).frame(minHeight: 54)
                            .background(Color.card, in: .rect(cornerRadius: 18, style: .continuous)).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    if night.byHand { Button("Not known", role: .destructive) { choose(nil); dismiss() }.frame(maxWidth: .infinity, minHeight: 44) }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 16)
        }
        .background(Color.page)
        .overlay(alignment: .topTrailing) { Button("Cancel") { dismiss() }.font(.headline).buttonStyle(.glass).controlSize(.large).padding(14) }
        .presentationDragIndicator(.visible)
    }
}

extension Night: @retroactive Identifiable { public var id: String { day } }
