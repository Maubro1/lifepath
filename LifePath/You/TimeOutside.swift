import Core
import SwiftUI

/// One column per day, midnight at the top: when the sun was up and when you were outside. Draws only the days in view.
struct OutsideChart: View, Animatable {
    let days: [OutsideDay]
    var first: Double, span: Double   // the day at the left edge, and how many fit
    let selected: Int?
    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(first, span) }
        set { first = newValue.first; span = newValue.second }
    }

    var body: some View {
        Canvas { g, size in
            let w = Double(size.width) / span, gap = w > 5 ? 1.5 : 0.0, hour = Double(size.height) / 24
            for i in max(0, Int(first.rounded(.down)))..<max(0, min(days.count, Int((first + span).rounded(.up)))) {
                let d = days[i], x = (Double(i) - first) * w
                func fill(_ r: ClosedRange<Double>, _ colour: Color, least: Double = 0) {
                    g.fill(Path(CGRect(x: x + gap / 2, y: r.lowerBound * hour, width: w - gap, height: max((r.upperBound - r.lowerBound) * hour, least))), with: .color(colour))
                }
                if w > 5, d.recorded != [0...24] { g.fill(Path(CGRect(x: x + w / 2 - 0.25, y: 0, width: 0.5, height: size.height)), with: .color(.muted.opacity(0.5))) }
                for r in d.recorded {
                    fill(r, .inset)
                    if let s = d.sun, s.overlaps(r) { fill(max(s.lowerBound, r.lowerBound)...min(s.upperBound, r.upperBound), .sunlight) }
                }
                for r in d.light { fill(r, .satsuma, least: 1.5) }
                for r in d.dark { fill(r, .dusk, least: 1.5) }
                if i == selected { g.stroke(Path(roundedRect: CGRect(x: x, y: 0.75, width: max(w, 4), height: size.height - 1.5), cornerRadius: 3), with: .color(.ink), lineWidth: 1.5) }
            }
        }
    }
}

/// When you are outside, over days or years: pinch to zoom, drag to go back in time.
struct TimeOutsideScreen: View {
    @State private var data: HabitData?
    @State private var first = 0.0
    @State private var span = 30.0
    @State private var began: (first: Double, span: Double)?
    @State private var selected: Int?
    @State private var width: CGFloat = 300
    @Environment(\.accessibilityReduceMotion) private var still
    private let height: CGFloat = 340

    private var total: Double { Double(max(data?.outside.count ?? 0, 14)) }
    private var widest: Double { min(total, 1100) }   // three years at once: a day is still a hairline

    var body: some View {
        ScrollView {
            if let days = data?.outside {
                let facts = Outside.facts(days)
                VStack(alignment: .leading, spacing: 16) {
                    if let h = facts.busiest { Text("Most often from \(Format.hours(h))").font(.subheadline).foregroundStyle(Color.muted) }
                    chart(days, facts)
                    legend
                    if let i = selected, days.indices.contains(i) { chosen(days[i]) }
                    FactGrid(facts: list(facts))
                    if facts.days < 28 { Text("So far. These settle after about four weeks.").font(.footnote).foregroundStyle(Color.muted) }
                }
                .padding(16)
            } else { ProgressView().padding(.top, 80) }
        }
        .background(Color.page)
        .navigationTitle("Time outside")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let d = await HabitData.load()
            data = d
            span = min(max(Double(d?.outside.count ?? 0), 14), 366)
            if let s = DemoData.argument("-span").flatMap(Double.init) { span = s; selected = (d?.outside.count ?? 9) - 9 }
            first = max(0, Double(d?.outside.count ?? 0) - span)
        }
    }

    private func chart(_ days: [OutsideDay], _ facts: OutsideFacts) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach([0, 6, 12, 18, 24], id: \.self) { h in
                    Text(Format.hour(h)).font(.caption2.monospacedDigit()).foregroundStyle(Color.muted).fixedSize()
                        .frame(height: 0)
                    if h < 24 { Spacer(minLength: 0) }
                }
            }
            .frame(height: height)
            VStack(spacing: 6) {
                OutsideChart(days: days, first: first, span: span, selected: selected)
                    .frame(height: height)
                    .clipShape(.rect(cornerRadius: 4))
                    .contentShape(.rect)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
                    .gesture(SidewaysPan { phase, _, moved, speed in
                        if phase == .began || began == nil { began = (first, span) }
                        let day = span / Double(width)
                        first = kept(began!.first - Double(moved) * day, span)
                        guard phase == .ended else { return }
                        began = nil
                        withAnimation(still ? nil : .easeOut(duration: 0.6)) { first = kept(first - Double(speed) * 0.2 * day, span) }
                    })
                    .simultaneousGesture(MagnifyGesture().onChanged { v in
                        let b = began ?? (first, span)
                        began = b
                        let s = min(max(b.span / Double(v.magnification), 7), widest)
                        first = kept(b.first + Double(v.startAnchor.x) * (b.span - s), s)   // the day between your fingers stays there
                        span = s
                    }.onEnded { _ in began = nil })
                    .onTapGesture { p in
                        let i = Int(first + Double(p.x / width) * span)
                        selected = days.indices.contains(i) && i != selected ? i : nil
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Time outside per day")
                    .accessibilityValue(facts.usual.map { "On a usual day \(Format.time($0 * 3600))" } ?? "")
                dates(days)
            }
            VStack(alignment: .leading, spacing: 6) {
                usual(facts).frame(width: 56, height: height)
                Text("Usual hours").font(.caption2).foregroundStyle(Color.muted).fixedSize()
            }
            .frame(width: 60, alignment: .leading)
        }
    }

    private func kept(_ first: Double, _ span: Double) -> Double { min(max(first, 0), max(total - span, 0)) }

    /// Outside per hour of the day, level with the hours of the days beside it.
    private func usual(_ facts: OutsideFacts) -> some View {
        Canvas { g, size in
            let most = max(facts.hours.max() ?? 0, 0.001), h = size.height / 24
            for (i, v) in facts.hours.enumerated() where v > 0 {
                g.fill(Path(roundedRect: CGRect(x: 0, y: CGFloat(i) * h + 0.75, width: max(size.width * v / most, 1.5), height: h - 1.5), cornerRadius: 2),
                       with: .color(i == facts.busiest ? .satsuma : .satsuma.opacity(0.45)))
            }
        }
        .accessibilityHidden(true)
    }

    /// Dates under the days in view: days, else Mondays, else months, as many as fit.
    private func dates(_ days: [OutsideDay]) -> some View {
        Canvas { g, size in
            let w = Double(size.width) / span, end = Double(size.width)
            var next = -Double.infinity
            for i in max(0, Int(first.rounded(.up)))..<max(0, min(days.count, Int((first + span).rounded(.down)))) {
                let d = days[i].day
                var c = Calendar(identifier: .gregorian); c.timeZone = d.zone
                let noon = d.start.addingTimeInterval(43_200), n = c.dateComponents([.day, .weekday], from: noon)
                var style = Date.FormatStyle(timeZone: d.zone)
                if span > 100 { guard n.day == 1 else { continue }; style = span > 200 ? style.month(.narrow) : style.month(.abbreviated) } else {
                    if span > 21 { guard n.weekday == 2 else { continue } }
                    style = style.day().month(.abbreviated)
                }
                let text = g.resolve(Text(noon.formatted(style)).font(.caption2).foregroundStyle(Color.muted))
                let tw = Double(text.measure(in: size).width), left = (Double(i) - first) * w
                let x = span > 100 ? left : min(max(left + (w - tw) / 2, 0), end - tw)
                guard x >= next, x + tw <= end + 1 else { continue }
                g.draw(text, at: CGPoint(x: x, y: 0), anchor: .topLeading)
                next = x + tw + 8
            }
        }
        .frame(height: 16)
        .accessibilityHidden(true)
    }

    private var legend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { keys }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) { keys }
        }
        .font(.caption).foregroundStyle(Color.ink)
    }

    @ViewBuilder private var keys: some View {
        key(.satsuma, "In daylight"); key(.dusk, "After dark"); key(.sunlight, "Sun is up")
        HStack(spacing: 5) { Rectangle().fill(Color.muted).frame(width: 1, height: 12); Text("Not recorded") }.fixedSize()
    }

    private func key(_ c: Color, _ text: String) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 3).fill(c).frame(width: 12, height: 12); Text(text) }.fixedSize()
    }

    private func chosen(_ d: OutsideDay) -> some View {
        NavigationLink(value: Format.date(d.day.key) ?? d.day.start) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Format.date(d.day.key).map(Format.dayTitle) ?? d.day.key).font(.headline).foregroundStyle(Color.ink)
                    Text(d.outside > 0 ? "\(Format.time(d.outside * 3600)) outside" : "Not outside").font(.subheadline).foregroundStyle(Color.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
            }
            .padding(14)
            .background(Color.card, in: .rect(cornerRadius: 18, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens this day")
    }

    private func list(_ f: OutsideFacts) -> [(title: String, value: String)] {
        func about(_ h: Double?) -> String { h.map { "about \(Format.clock(($0 * 4).rounded() / 4))" } ?? "…" }
        func share(_ s: Double?) -> String { s?.formatted(.percent.precision(.fractionLength(0))) ?? "…" }
        return [("Busiest hour", f.busiest.map(Format.hours) ?? "…"), ("Usual day outside", f.usual.map { "about \(Format.time(($0 * 12).rounded() * 300))" } ?? "…"),
                ("In daylight", share(f.daylight)), ("After dark", share(f.daylight.map { 1 - $0 })),
                ("Usually first out", about(f.firstOut)), ("Usually last in", about(f.lastIn))]
    }
}
