import Core
import SwiftUI

/// The day from midnight to midnight: blocks where you stayed, a thin line on the way, dots where nothing was recorded. Slide along it.
struct DayBar: View {
    let data: DayData
    @Binding var at: Double
    @Environment(\.dynamicTypeSize) private var textSize
    /// Opens the place of a stay, to name it.
    let open: (DayData.Stay) -> Void
    @State private var width: CGFloat = 1
    @ScaledMetric private var tall: CGFloat = 52

    private var now: Int? { data.parts.index(at: at) }
    private var piece: DayParts.Piece? { now.map { data.parts.pieces[$0] } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head.frame(minHeight: 48)
            bar.padding(.top, 10)
            HStack(spacing: 0) {
                ForEach(textSize.isAccessibilitySize ? [0, 12, 24] : [0, 6, 12, 18, 24], id: \.self) { h in
                    Text(Format.hour(h)).fixedSize().frame(width: 0, alignment: h == 0 ? .leading : h == 24 ? .trailing : .center)
                    if h < 24 { Spacer(minLength: 0) }
                }
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(Color.muted).padding(.top, 6).accessibilityHidden(true)
        }
    }

    private var head: some View {
        HStack(alignment: .center) {
            Text(Format.clock(min(at, 23.99))).font(.display(34, relativeTo: .largeTitle)).foregroundStyle(Color.ink).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
            Spacer(minLength: 12)
            if let stay {
                Button { open(stay) } label: { words(stay.name ?? "Name this place", span, stay.name == nil ? .satsuma : .ink).contentShape(.rect) }
                    .buttonStyle(.plain).accessibilityHint("Opens this place")
            } else if case .moving? = piece?.kind { words("On the way", span, .ink) } else { words("Not recorded", seen, .muted) }
        }
    }

    private func words(_ title: String, _ line: String?, _ colour: Color) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(title).font(.headline).foregroundStyle(colour).lineLimit(1)
            if let line { Text(line).font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted).lineLimit(1).minimumScaleFactor(0.5) }
        }
    }

    private var stay: DayData.Stay? { if case let .stay(i)? = piece?.kind { data.stays[i] } else { nil } }

    private var span: String? {
        guard let p = piece else { return nil }
        let a = p.from > 0 ? Format.clock(p.from) : nil, b = p.to < data.parts.end ? Format.clock(p.to) : nil
        switch (a, b) {
        case let (a?, b?): return "\(a) to \(b)"
        case let (a?, nil): return "From \(a)"
        case let (nil, b?): return "Until \(b)"
        default: return data.parts.end < 24 ? "So far today" : "All day"
        }
    }

    private var seen: String? {
        guard case let .last(_, hour) = data.spot(at: at) else { return nil }
        if let hour { return "Last seen \(Format.clock(hour))" }
        return data.before.map { "Last seen \($0.seen.formatted(.dateTime.day().month(.abbreviated)))" }
    }

    private var bar: some View {
        let hour = width / 24
        return ZStack(alignment: .leading) {
            Capsule().fill(Color.inset).frame(height: 2)   // the hours still to come
            ForEach(Array(data.parts.pieces.enumerated()), id: \.offset) { i, p in
                part(p, now: i == now).frame(width: max(2, (p.to - p.from) * hour - 2)).offset(x: p.from * hour + 1)
            }
            Capsule().fill(Color.ink).frame(width: 5, height: tall + 10).background { Capsule().fill(Color.page).padding(-3) }
                .offset(x: min(max(at * hour, 3), width - 3) - 2.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: tall + 10)
        .animation(.snappy(duration: 0.25), value: now)
        .contentShape(.rect)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .gesture(SidewaysPan { _, x, _, _ in slide(x) })
        .onTapGesture { slide($0.x) }
        .sensoryFeedback(.selection, trigger: now)
        .accessibilityElement()
        .accessibilityLabel("Time of day")
        .accessibilityValue("\(Format.clock(min(at, 23.99))), \(stay.map { $0.name ?? "a place without a name" } ?? (piece?.kind == .moving ? "on the way" : "not recorded"))")
        .accessibilityAdjustableAction { d in at = min(max(at + (d == .increment ? 0.25 : -0.25), 0), data.parts.end) }
    }

    private func slide(_ x: CGFloat) { at = min(data.parts.hour(finger: min(max(x / width * 24, 0), 24)), data.parts.end) }

    @ViewBuilder private func part(_ p: DayParts.Piece, now: Bool) -> some View {
        switch p.kind {
        case let .stay(i):
            ZStack {
                Rectangle().fill(Color.page).padding(.horizontal, -1)
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(data.colour(data.stays[i]))
            }
            .frame(height: now ? tall : tall - 12)
        case .moving: Capsule().fill(Color.tripLine).frame(height: 5).background(Color.page)
        case .unknown:
            Line().stroke(Color.muted, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [0.1, 7])).frame(height: 5).background(Color.page)
        }
    }

    private struct Line: Shape {
        func path(in r: CGRect) -> Path { Path { $0.move(to: CGPoint(x: r.minX, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) } }
    }
}

extension DayData {
    /// The colour the place has in Where you slept; grey where you never slept.
    func colour(_ s: Stay) -> Color { SleepWeeks.colour(s.placeId.flatMap { ranks[$0] } ?? .max) }
}
