import Core
import SwiftUI

/// Where each day lies in the picture. The day under your finger swells and the ones beside it make room.
struct OutsideFrame {
    var first: Double, span: Double   // the day at the left edge, and how many fit
    var focus = 0.0, swell = 0.0      // the middle of the day under your finger; 0 to 1
    var width: Double
    var day: Double { width / span }
    /// Days in one column: a day, a week, or a month when they get too thin.
    var unit: Int { day >= 3.6 ? 1 : 7 * day >= 3.6 ? 7 : 30 }

    func x(_ d: Double) -> Double {
        let plain = (d - first) * day, u = Double(unit), extra = swell * max(0, 26 - day * u)
        guard extra > 0.01 else { return plain }
        let reach = max(4 * u, 110 / day), left = max(0.001, min(reach, focus - first)), right = max(0.001, min(reach, first + span - focus))
        func room(_ z: Double) -> Double { max(0, 0.6 * (z - min(u, z)) * day) }
        var l = min(extra / 2, room(left))
        let r = min(extra - l, room(right))
        l = min(extra - r, room(left))
        let z = abs(d - focus), side = d < focus ? left : right
        let push = (d < focus ? l : r) * (sin(.pi / 2 * min(1, z / min(u, side))) - min(1, z / side))
        return plain + (d < focus ? -push : push)
    }
}

/// Your days against the sun, midnight at the top: when it was up and when you were outside. Draws only what is in view.
struct OutsideChart: View, Animatable {
    let set: OutsideDays
    var frame: OutsideFrame
    var hour: Int?
    var picked: Range<Int>?
    var shown = 1.0   // grows from midnight when the page opens
    nonisolated var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<AnimatablePair<Double, Double>, Double>> {
        get { AnimatablePair(AnimatablePair(frame.first, frame.span), AnimatablePair(AnimatablePair(frame.focus, frame.swell), shown)) }
        set {
            frame.first = newValue.first.first; frame.span = newValue.first.second
            frame.focus = newValue.second.first.first; frame.swell = newValue.second.first.second; shown = newValue.second.second
        }
    }

    var body: some View {
        Canvas { g, size in
            var f = frame
            f.width = size.width
            let h = size.height / 24, end = f.first + f.span
            func fill(_ x: (Double, Double), _ r: ClosedRange<Double>, _ c: Color, least: Double = 0, round: Double = 0) {
                let gap = min(1.5, (x.1 - x.0) * 0.2)
                let box = CGRect(x: x.0 + gap / 2, y: r.lowerBound * h, width: x.1 - x.0 - gap, height: max((r.upperBound - r.lowerBound) * h, least))
                g.fill(round > 0 ? Path(roundedRect: box, cornerRadius: round) : Path(box), with: .color(c))
            }
            if f.unit == 1 {
                for i in max(0, Int(f.first.rounded(.down)))..<max(0, min(set.days.count, Int(end.rounded(.up)))) {
                    let d = set.days[i], x = (f.x(Double(i)), f.x(Double(i + 1)))
                    for r in d.recorded {
                        fill(x, r, .inset)
                        if let s = d.sun, s.overlaps(r) { fill(x, s.clamped(to: r), .sunlight) }
                    }
                    for r in d.light + d.dark where r.lowerBound < shown * 24 { fill(x, r, .satsuma, least: 2.4, round: min(1.5, (x.1 - x.0) / 3)) }
                }
            } else {
                for w in f.unit == 7 ? set.weeks : set.months where Double(w.days.upperBound) > f.first && Double(w.days.lowerBound) < end {
                    let x = (f.x(Double(w.days.lowerBound)), f.x(Double(w.days.upperBound)))
                    for (q, share) in w.quarters.enumerated() {
                        guard let share else { continue }
                        let a = Double(q) / 4, r = a...(a + 0.25)
                        fill(x, r, w.sun?.contains(a + 0.125) == true ? .sunlight : .inset, least: h / 4 + 0.4)
                        if share > 0, a < shown * 24 { fill(x, r, .satsuma.opacity(min(1, pow(share / w.most, 1.35))), least: h / 4 + 0.4) }
                    }
                }
            }
            func fade(_ r: CGRect, _ a: Double) { g.fill(Path(r), with: .color(.page.opacity(a))) }
            if let p = picked, f.swell > 0 {
                let a = f.x(Double(p.lowerBound)), b = f.x(Double(p.upperBound))
                fade(CGRect(x: 0, y: 0, width: max(0, a), height: size.height), 0.62 * f.swell)
                fade(CGRect(x: b, y: 0, width: max(0, size.width - b), height: size.height), 0.62 * f.swell)
                if f.unit == 1, set.days.indices.contains(p.lowerBound), set.days[p.lowerBound].recorded.isEmpty {
                    g.stroke(Path(roundedRect: CGRect(x: a + 1.5, y: 1, width: max(0, b - a - 3), height: size.height - 2), cornerRadius: 4), with: .color(.muted), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                }
            }
            if let hour {
                fade(CGRect(x: 0, y: 0, width: size.width, height: Double(hour) * h), 0.7)
                fade(CGRect(x: 0, y: Double(hour + 1) * h, width: size.width, height: Double(23 - hour) * h), 0.7)
            }
        }
        .clipShape(.rect(cornerRadius: 8))
    }
}

/// When you are outside, over days or years. Touch a day or an hour and the words at the top tell about it; pinch to zoom.
struct TimeOutsideScreen: View {
    @State private var set: OutsideDays?
    @State private var frame = OutsideFrame(first: 0, span: 30, width: 300)
    @State private var began: (first: Double, span: Double)?
    @State private var picked: Int?   // a day in the column under your finger
    @State private var hour: Int?
    @State private var shown = 0.0
    @State private var byMonth = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var textSize
    private let height: CGFloat = 390
    private static let least = 7.0

    private var total: Double { Double(max(set?.days.count ?? 0, 14)) }
    private var zoomed: Bool { frame.span < total - 0.5 }

    var body: some View {
        ScrollView {
            if let set {
                let facts = set.facts(Int(frame.first.rounded())..<max(Int(frame.first.rounded()), Int((frame.first + frame.span).rounded())))
                VStack(alignment: .leading, spacing: 16) {
                    head(set, facts)
                    chart(set, column(set).map(set.facts) ?? facts).dynamicTypeSize(...DynamicTypeSize.xxLarge)   // its hours and dates; the words around it grow all the way
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 18) { key(.sunlight, "Sun is up"); key(.satsuma, "You were outside") }
                        VStack(alignment: .leading, spacing: 6) { key(.sunlight, "Sun is up"); key(.satsuma, "You were outside") }
                    }
                    .font(.subheadline).foregroundStyle(Color.muted)
                    if set.ready {
                        FactGrid(facts: [("On a usual day", facts.usual.map(Self.about) ?? "Too few days"),
                                         ("In daylight", facts.daylight?.formatted(.percent.precision(.fractionLength(0))) ?? "Too little to say")])
                        months(set)
                    }
                    Text("Time on the move outside. Sitting still is not counted.").font(.footnote).foregroundStyle(Color.muted)
                }
                .padding(16)
            } else { ProgressView().padding(.top, 80) }
        }
        .background(Color.page)
        .navigationTitle("Time outside")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if zoomed { Button("All") { clear(); fly(0, total) } } }
        .sensoryFeedback(.selection, trigger: picked)
        .task {
            guard set == nil, let d = await HabitData.load()?.outside else { return }
            set = d
            frame.span = d.days.count > 400 ? 365 : total
            frame.first = max(0, Double(d.days.count) - frame.span)
            if let back = DemoData.argument("-pick").flatMap(Int.init) { pick(d.days.count - 1 - back) }
            hour = DemoData.argument("-hour").flatMap(Int.init)
            byMonth = DemoData.argument("-byMonth") != nil
            withAnimation(still ? nil : .easeOut(duration: 0.8)) { shown = 1 }
        }
    }

    // MARK: - The words at the top

    @ViewBuilder private func head(_ set: OutsideDays, _ facts: OutsideDays.Facts) -> some View {
        let w = words(set, facts), row = HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(w.small).font(.callout).foregroundStyle(Color.muted)
                Text(w.large).font(.display(26, relativeTo: .title)).foregroundStyle(Color.ink)
            }
            Spacer()
            if picked != nil { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted) }
        }.contentShape(.rect)
        if let i = picked, let c = column(set) {
            if c.count == 1, let day = Format.date(set.days[i].day.key) { NavigationLink(value: day) { row }.buttonStyle(.plain).accessibilityHint("Opens this day") } else {
                Button { clear(); fly(Double(c.lowerBound), Double(c.count)) } label: { row }.buttonStyle(.plain).accessibilityHint("Shows its days")
            }
        } else { row.accessibilityElement(children: .combine) }
    }

    private func words(_ set: OutsideDays, _ f: OutsideDays.Facts) -> (small: String, large: String) {
        if let hour {
            let n = f.hours[hour]
            return ("Outside between \(Format.clock(Double(hour))) and \(Format.clock(Double(hour + 1)))", n.of > 0 ? "\(n.out) of \(n.of) \(n.of == 1 ? "day" : "days")" : "Not recorded")
        }
        if let i = picked, let c = column(set) {
            let d = set.days[i], date = Format.date(d.day.key) ?? d.day.start
            if c.count == 1 {
                let title = Format.dayTitle(date), partly = !d.recorded.isEmpty && !set.isFull(i) && i < set.days.count - 1
                return (partly ? "\(title), partly recorded" : title, d.recorded.isEmpty ? "Not recorded" : d.outside > 1.0 / 60 ? "\(Format.time(d.outside * 3600)) outside" : "No time outside")
            }
            let g = (frame.unit == 7 ? set.weeks : set.months).first { $0.days == c }
            let start = Format.date(set.days[c.lowerBound].day.key) ?? date
            return (frame.unit == 7 ? "Week from \(start.formatted(.dateTime.day().month(.wide).year()))" : start.formatted(.dateTime.month(.wide).year()),
                    g.flatMap { g in g.full >= (frame.unit == 7 ? 4 : 7) ? g.usual.map { Self.about($0) + " a day" } : nil } ?? "Too little recorded")
        }
        if let p = f.peak { return ("Most often outside", "\(Format.clock(Double(p.lowerBound))) to \(Format.clock(Double(p.upperBound)))") }
        return set.ready ? ("In these days", "No usual hour") : ("Your usual hours", "Ready after a week")
    }

    private static func about(_ hours: Double) -> String { hours < 1.0 / 12 ? "under 5 min" : "about \(Format.time((hours * 12).rounded() * 300))" }

    // MARK: - The picture

    private func chart(_ set: OutsideDays, _ facts: OutsideDays.Facts) -> some View {
        HStack(alignment: .top, spacing: 8) {
            scale(set)
            VStack(spacing: 6) {
                OutsideChart(set: set, frame: frame, hour: hour, picked: column(set), shown: shown)
                    .frame(height: height)
                    .contentShape(.rect)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { frame.width = max($0, 1) }
                    .gesture(SidewaysPan { phase, x, moved, speed in slide(phase, Double(x), Double(moved), Double(speed)) })
                    .simultaneousGesture(MagnifyGesture().onChanged { v in
                        let b = began ?? (frame.first, frame.span), at = Double(v.startAnchor.x)
                        began = b
                        clear()
                        let s = min(max(b.span / Double(v.magnification), Self.least), total)
                        frame.span = s
                        frame.first = kept(b.first + at * (b.span - s), s)   // the day between your fingers stays there
                    }.onEnded { _ in began = nil })
                    .onTapGesture { p in
                        let i = day(at: Double(p.x)), same = column(set).map { $0.contains(i) } ?? false
                        withAnimation(still ? nil : .snappy) { if same || !set.days.indices.contains(i) { clear() } else { pick(i) } }
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Time outside per day")
                    .accessibilityValue({ let w = words(set, facts); return "\(w.small), \(w.large)" }())
                    .accessibilityAdjustableAction { d in pick(min(max((picked ?? set.days.count) + (d == .increment ? 1 : -1), 0), set.days.count - 1)) }
                dates(set)
            }
            if set.ready {
                VStack(alignment: .leading, spacing: 6) {
                    usual(set, facts).frame(width: 60, height: height).contentShape(.rect)
                        .onTapGesture { p in
                            let h = min(max(Int(p.y / height * 24), 0), 23)
                            withAnimation(still ? nil : .snappy) { let same = hour == h; clear(); hour = same ? nil : h }
                        }
                    Text("Usual hours").font(.caption2).foregroundStyle(Color.muted).fixedSize()
                }
                .frame(width: 62, alignment: .leading)
            }
        }
    }

    /// A finger moves the picture along; when all days are in view it goes from day to day instead.
    private func slide(_ phase: SidewaysPan.Phase, _ x: Double, _ moved: Double, _ speed: Double) {
        guard zoomed else {
            let i = day(at: x)
            if let set, set.days.indices.contains(i), column(set)?.contains(i) != true { withAnimation(still || phase != .began ? nil : .snappy) { pick(i) } }
            return
        }
        if phase == .began || began == nil { began = (frame.first, frame.span) }
        let one = frame.span / frame.width
        frame.first = kept(began!.first - moved * one, frame.span)
        guard phase == .ended else { return }
        began = nil
        withAnimation(still ? nil : .easeOut(duration: 0.6)) { frame.first = kept(frame.first - speed * 0.2 * one, frame.span) }
    }

    private func day(at x: Double) -> Int { Int((frame.first + x / frame.width * frame.span).rounded(.down)) }
    private func kept(_ first: Double, _ span: Double) -> Double { min(max(first, 0), max(total - span, 0)) }

    /// The days that share the column under your finger.
    private func column(_ set: OutsideDays) -> Range<Int>? {
        guard let i = picked, set.days.indices.contains(i) else { return nil }
        return frame.unit == 1 ? i..<(i + 1) : (frame.unit == 7 ? set.weeks : set.months).first { $0.days.contains(i) }?.days
    }

    private func pick(_ i: Int) {
        guard let set, set.days.indices.contains(i) else { return }
        hour = nil; picked = i
        if let c = column(set) { frame.focus = Double(c.lowerBound + c.upperBound) / 2 }
        frame.swell = 1
    }

    private func clear() { picked = nil; hour = nil; frame.swell = 0 }

    private func fly(_ first: Double, _ span: Double) {
        withAnimation(still ? nil : .smooth(duration: 0.5)) {
            frame.span = min(max(span, Self.least), total)
            frame.first = kept(first, frame.span)
        }
    }

    /// The hours; for a day under your finger its sunrise and sunset too.
    private func scale(_ set: OutsideDays) -> some View {
        let sun = picked.flatMap { frame.unit == 1 ? set.days[$0].sun : nil }.map { [$0.lowerBound, $0.upperBound].filter { $0 > 0 && $0 < 24 } } ?? []
        return ZStack(alignment: .topTrailing) {
            Text(Format.clock(20)).font(.caption2.monospacedDigit()).hidden()   // keeps its width
            ForEach([0, 6, 12, 18, 24], id: \.self) { h in
                if !sun.contains(where: { abs($0 - Double(h)) < (textSize > .xLarge ? 1.4 : 0.9) }) {
                    Text(Format.hour(h)).font(.caption2.monospacedDigit()).foregroundStyle(Color.muted).fixedSize().frame(height: 0).offset(y: height * CGFloat(h) / 24)
                }
            }
            ForEach(sun, id: \.self) { s in
                Text(Format.clock(s)).font(.caption2.monospacedDigit().weight(.semibold)).foregroundStyle(Color.ink).fixedSize().frame(height: 0).offset(y: height * s / 24)
            }
        }
        .frame(height: height, alignment: .topTrailing)
        .accessibilityHidden(true)
    }

    /// On how many days you were out in each hour, level with the hours beside it.
    private func usual(_ set: OutsideDays, _ facts: OutsideDays.Facts) -> some View {
        let shares = (0..<24).map(facts.share), most = max(shares.max() ?? 0, 0.05), one = column(set).flatMap { $0.count == 1 ? $0.lowerBound : nil }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<24, id: \.self) { h in
                let on = hour.map { $0 == h } ?? one.map { set.wasOut($0, h) } ?? (facts.peak?.contains(h) == true)
                RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(Color.satsuma.opacity(on ? 1 : 0.35))
                    .frame(width: shares[h] > 0 ? max(4, 60 * shares[h] / most * shown) : 0).padding(.vertical, 1).frame(height: height / 24)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(still ? nil : .snappy, value: shares)
        .accessibilityHidden(true)
    }

    /// Dates under the days in view: days, else Mondays, else months, else years, as many as fit.
    private func dates(_ set: OutsideDays) -> some View {
        Canvas { g, size in
            var f = frame
            f.width = size.width
            let end = Double(size.width), span = f.span
            var next = -Double.infinity
            for i in max(0, Int(f.first.rounded(.up)))..<max(0, min(set.days.count, Int((f.first + span).rounded(.down)))) {
                let d = set.days[i].day
                var c = Calendar(identifier: .gregorian); c.timeZone = d.zone
                let noon = d.start.addingTimeInterval(43_200), n = c.dateComponents([.day, .weekday, .month], from: noon)
                var style = Date.FormatStyle(timeZone: d.zone)
                if span > 100 {
                    guard n.day == 1, span <= 500 || n.month == 1 else { continue }
                    style = span > 500 ? style.year() : style.month(.abbreviated)
                } else {
                    if span > 21 { guard n.weekday == 2 else { continue } }
                    style = style.day().month(.abbreviated)
                }
                let text = g.resolve(Text(noon.formatted(style)).font(.caption2).foregroundStyle(Color.muted))
                let tw = Double(text.measure(in: size).width), a = f.x(Double(i)), b = f.x(Double(i + 1))
                let x = span > 100 ? a : min(max((a + b - tw) / 2, 0), end - tw)
                guard x >= next, x + tw <= end + 1 else { continue }
                g.draw(text, at: CGPoint(x: x, y: 0), anchor: .topLeading)
                next = x + tw + 8
            }
        }
        .frame(height: 16)
        .accessibilityHidden(true)
    }

    private func key(_ c: Color, _ text: String) -> some View {
        HStack(spacing: 8) { RoundedRectangle(cornerRadius: 4).fill(c).frame(width: 14, height: 14); Text(text) }.fixedSize()
    }

    // MARK: - Month by month

    @ViewBuilder private func months(_ set: OutsideDays) -> some View {
        let known = set.months.filter { $0.full >= 7 }
        if !known.isEmpty {
            DisclosureGroup(isExpanded: $byMonth.animation(still ? nil : .snappy)) {
                VStack(spacing: 0) {
                    ForEach(known.reversed(), id: \.days.lowerBound) { m in
                        let start = Format.date(set.days[m.days.lowerBound].day.key) ?? Date()
                        Divider()
                        Button { clear(); fly(Double(m.days.lowerBound), Double(m.days.count)) } label: {
                            HStack(spacing: 12) {
                                Text(start.formatted(set.months.count > 12 ? .dateTime.month(.abbreviated).year() : .dateTime.month(.wide))).foregroundStyle(Color.ink).frame(width: 92, alignment: .leading)
                                strip(m)
                                Text(m.usual.map(Self.about) ?? "").foregroundStyle(Color.muted).fixedSize()
                            }
                            .font(.callout).lineLimit(1).minimumScaleFactor(0.7).frame(minHeight: 48).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 8)
            } label: { Text("Month by month").font(.headline).foregroundStyle(Color.ink).frame(minHeight: 28) }
            .tint(Color.muted)
            .padding(16)
            .background(Color.card, in: .rect(cornerRadius: 22, style: .continuous))
        }
    }

    /// A month's day lying on its side.
    private func strip(_ m: OutsideDays.Group) -> some View {
        Canvas { g, size in
            for (q, share) in m.quarters.enumerated() {
                guard let share else { continue }
                let r = Path(CGRect(x: size.width * Double(q) / 96, y: 0, width: size.width / 96 + 0.4, height: size.height))
                g.fill(r, with: .color(m.sun?.contains(Double(q) / 4 + 0.125) == true ? .sunlight : .inset))
                if share > 0 { g.fill(r, with: .color(.satsuma.opacity(min(1, pow(share / m.most, 1.35))))) }
            }
        }
        .frame(height: 16).clipShape(.rect(cornerRadius: 5)).accessibilityHidden(true)
    }
}
