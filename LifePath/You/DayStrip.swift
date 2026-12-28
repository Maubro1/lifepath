import Core
import SwiftUI

/// Where you were at each moment of one day.
struct DayMoments: Sendable {
    struct Stay: Sendable, Equatable { var hours: ClosedRange<Double>; var start: Date; var end: Date; var lat: Double; var lon: Double; var placeId: Int64?; var name: String? }
    var day: LocalDay
    var stays: [Stay]
    var recorded: [ClosedRange<Double>]
    var track: [(hour: Double, lat: Double, lon: Double)]

    func stay(at h: Double) -> Stay? { stays.first { $0.hours.contains(h) } }
    func known(at h: Double) -> Bool { stay(at: h) != nil || recorded.contains { $0.contains(h) } }

    func position(at h: Double) -> (lat: Double, lon: Double)? {
        if let s = stay(at: h) { return (s.lat, s.lon) }
        guard known(at: h), !track.isEmpty else { return nil }
        var lo = 0, hi = track.count
        while lo < hi { let m = (lo + hi) / 2; if track[m].hour < h { lo = m + 1 } else { hi = m } }
        guard lo > 0, lo < track.count else { let t = track[min(lo, track.count - 1)]; return (t.lat, t.lon) }
        let a = track[lo - 1], b = track[lo], f = b.hour > a.hour ? (h - a.hour) / (b.hour - a.hour) : 0
        return (a.lat + (b.lat - a.lat) * f, a.lon + (b.lon - a.lon) * f)
    }
}

/// The day as one bar from midnight to midnight: blocks where you stayed, a thin line on the way, dots where nothing was recorded. Drag along it.
struct DayStrip: View {
    let moments: DayMoments
    @Binding var at: Double
    /// Opens the place of a stay, to name it.
    let open: (DayMoments.Stay) -> Void
    @State private var width: CGFloat = 1
    @State private var from: Double?

    var body: some View {
        let stay = moments.stay(at: at)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Text(Format.clock(min(at, 23.99))).font(.display(30, relativeTo: .title)).foregroundStyle(Color.satsuma).monospacedDigit()
                Spacer(minLength: 12)
                if let stay {
                    Button { open(stay) } label: {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(stay.name ?? "Name this place").font(.headline).foregroundStyle(stay.name == nil ? Color.satsuma : Color.ink)
                            Text(span(stay)).font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                } else { Text(moments.known(at: at) ? "On the way" : "Not recorded").font(.headline).foregroundStyle(Color.muted) }
            }
            .frame(minHeight: 44)
            VStack(spacing: 6) {
                bar(stay)
                HStack(spacing: 0) {
                    ForEach([0, 6, 12, 18, 24], id: \.self) { h in
                        Text(Format.hour(h)).fixedSize().frame(width: 0, alignment: h == 0 ? .leading : h == 24 ? .trailing : .center)
                        if h < 24 { Spacer(minLength: 0) }
                    }
                }
                .font(.caption2.monospacedDigit()).foregroundStyle(Color.muted).accessibilityHidden(true)
            }
        }
    }

    private func bar(_ now: DayMoments.Stay?) -> some View {
        Canvas { g, size in
            let h = size.width / 24, mid = size.height / 2
            g.stroke(Path { $0.move(to: CGPoint(x: 0, y: mid)); $0.addLine(to: CGPoint(x: size.width, y: mid)) }, with: .color(.muted.opacity(0.7)),
                     style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.1, 5]))
            for r in moments.recorded {   // covers the dots
                let box = CGRect(x: r.lowerBound * h, y: mid - 2.5, width: (r.upperBound - r.lowerBound) * h, height: 5)
                g.fill(Path(box.insetBy(dx: 0, dy: -2)), with: .color(.card))
                g.fill(Path(box), with: .color(.tripLine))
            }
            for s in moments.stays {
                let box = CGRect(x: s.hours.lowerBound * h, y: 6, width: max((s.hours.upperBound - s.hours.lowerBound) * h, 2), height: size.height - 12)
                g.fill(Path(box), with: .color(.card))
                g.fill(Path(roundedRect: box.insetBy(dx: min(0.75, box.width / 4), dy: 0), cornerRadius: 5), with: .color(s == now ? .satsuma : .earth.opacity(0.75)))
            }
            let x = min(max(at * h, 2), size.width - 2)
            g.fill(Path(roundedRect: CGRect(x: x - 3.5, y: -1, width: 7, height: size.height + 2), cornerRadius: 3.5), with: .color(.card))
            g.fill(Path(roundedRect: CGRect(x: x - 2, y: 0, width: 4, height: size.height), cornerRadius: 2), with: .color(.ink))
        }
        .frame(height: 44)
        .contentShape(.rect)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .gesture(SidewaysPan { phase, x, _, _ in at = min(max(x / width * 24, 0), 24) })
        .onTapGesture { p in at = min(max(p.x / width * 24, 0), 24) }
        .accessibilityElement()
        .accessibilityLabel("Time of day")
        .accessibilityValue(Format.clock(min(at, 23.99)))
        .accessibilityAdjustableAction { d in at = min(max(at + (d == .increment ? 0.25 : -0.25), 0), 24) }
    }

    private func span(_ s: DayMoments.Stay) -> String {
        let a = s.hours.lowerBound > 0 ? Format.clock(s.hours.lowerBound) : nil, b = s.hours.upperBound < 24 ? Format.clock(s.hours.upperBound) : nil
        switch (a, b) {
        case let (a?, b?): return "\(a) – \(b)"
        case let (a?, nil): return "From \(a)"
        case let (nil, b?): return "Until \(b)"
        default: return "All day"
        }
    }
}
