import Core
import SwiftUI

/// Small drawings that show what a setting or a step does. Still pictures of plain shapes: they cost nothing while off screen.
/// Text inside them stops growing at `xxxLarge`, so they keep their form; VoiceOver reads one sentence instead.

/// A winding street, left to right, for the drawings of recorded points.
private enum Street {
    static func y(_ x: CGFloat, _ size: CGSize) -> CGFloat {
        size.height / 2 + size.height * 0.32 * CGFloat(sin(Double(x) / 19) * cos(Double(x) / 53))
    }
    static func path(from: CGFloat = 0, to: CGFloat, _ size: CGSize) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: from, y: y(from, size)))
        for x in stride(from: from, through: to, by: 2) { p.addLine(to: CGPoint(x: x, y: y(x, size))) }
        return p
    }
}

/// Recording detail: a street and the line LifePath would draw, one screen point for each metre, a dot for every saved point.
struct DetailDrawing: View {
    let quality: Quality

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Canvas { g, size in
                g.stroke(Street.path(to: size.width, size), with: .color(.inset), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                var points: [CGPoint] = []
                for x in stride(from: CGFloat(4), through: size.width - 4, by: CGFloat(quality.spacing)) {
                    // Battery saver uses rough positions: beside the street, not on it.
                    let beside: CGFloat = quality != .saver ? 0 : points.count % 2 == 0 ? 12 : -12
                    points.append(CGPoint(x: x, y: Street.y(x, size) + beside))
                }
                var line = Path()
                line.addLines(points)
                g.stroke(line, with: .color(.tripLine), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                for p in points { g.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)), with: .color(.tripLine)) }
            }
            .frame(height: 56)
            HStack(spacing: 4) {
                Text(caption).font(.footnote).foregroundStyle(Color.muted)
                Spacer(minLength: 8)
                Image(systemName: "battery.100percent").font(.footnote).foregroundStyle(Color.muted)
                ForEach(0..<Quality.allCases.count, id: \.self) { i in
                    Capsule().fill(i <= level ? Color.satsuma : Color.inset).frame(width: 12, height: 6)
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement()
        .accessibilityLabel("\(caption). Battery use \(level + 1) of \(Quality.allCases.count).")
    }

    private var level: Int { Quality.allCases.firstIndex(of: quality) ?? 0 }
    private var caption: String {
        quality == .saver ? "A rough point every 100 m, often beside the street" : "A point every \(Int(quality.spacing)) m"
            + (quality.spacing(streets: .max) < quality.spacing ? ", closer together where there are many streets" : "")
    }
}

/// Save extra battery: an hour of sitting still, a filled dot for every check.
struct ChecksDrawing: View {
    let saving: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                ForEach(0..<12, id: \.self) { i in
                    let on = !saving || i % 3 == 0
                    Circle().fill(on ? Color.satsuma : Color.inset).frame(width: 8, height: 8).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(caption).font(.footnote).foregroundStyle(Color.muted)
        }
        .accessibilityElement(children: .combine)
    }

    private var caption: String { saving ? "While you're still: a check every 15 min" : "While you're still: a check about every 5 min" }
}

/// The blue location bar: the top of the screen with and without it.
struct BlueBarDrawing: View {
    let shown: Bool

    var body: some View {
        HStack {
            Text(verbatim: "9:41").font(.footnote.weight(.semibold)).foregroundStyle(shown ? Color.white : Color.ink)
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(shown ? Color.blue : Color.clear, in: .capsule)
            Spacer()
            Image(systemName: "wifi").font(.footnote)
            Image(systemName: "battery.75percent").font(.footnote)
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.page, in: UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20, style: .continuous))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement()
        .accessibilityLabel(shown ? "The top of your screen, with the blue bar" : "The top of your screen, without the blue bar")
    }
}

/// Thicker where you go often: a street taken once, 10 and 40 times, as the map draws it.
struct ThickerDrawing: View {
    let on: Bool

    var body: some View {
        HStack(spacing: 16) {
            ForEach([1, 10, 40], id: \.self) { times in
                VStack(spacing: 4) {
                    Capsule().fill(Color.tripLine).frame(height: 4 * (on ? CGFloat(Bundles.width(level: Bundles.level(times))) : 1)).frame(height: 12)
                    Text(times == 40 ? "40+ times" : times == 1 ? "Once" : "\(times) times").font(.footnote).foregroundStyle(Color.muted)
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement()
        .accessibilityLabel(on ? "A street gets thicker the more often you take it, up to 40 times." : "Every street is equally thick.")
    }
}

/// Line thickness: a few streets with your lines on them, as thick as on the map when a few blocks fill the screen.
struct LinesDrawing: View {
    let width: Double
    let thicker: Bool

    var body: some View {
        Canvas { g, size in
            let w = size.width, h = size.height
            func street(_ points: [(CGFloat, CGFloat)]) -> Path {   // in shares of the drawing, corners rounded
                let p = points.map { CGPoint(x: $0.0 * w, y: $0.1 * h) }
                var path = Path()
                path.move(to: p[0])
                for i in 1..<(p.count - 1) { path.addArc(tangent1End: p[i], tangent2End: p[i + 1], radius: 14) }
                path.addLine(to: p[p.count - 1])
                return path
            }
            func draw(_ path: Path, _ colour: Color, _ line: CGFloat) {
                g.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
            }
            let main = street([(-0.05, 0.42), (0.3, 0.34), (0.68, 0.44), (1.05, 0.3)])
            let side = street([(0.24, 0.355), (0.3, 0.8), (0.62, 0.74), (0.56, 0.41)])
            for other in [main, side, street([(0.62, 0.74), (0.8, 0.7), (1.05, 0.78)]), street([(0.8, 0.7), (0.77, 0.415), (0.72, -0.1)]),
                          street([(0.3, 0.8), (0.31, 0.9), (0.33, 1.1)]), street([(0.42, 0.37), (0.44, 0.2), (0.41, -0.1)]),
                          street([(-0.05, 0.86), (0.1, 0.84), (0.3, 0.8)]), street([(0.1, 0.4), (0.12, 0.2), (0.1, -0.1)])] {
                draw(other, .inset, 10)
            }
            let once = 6 * CGFloat(width)
            g.addFilter(.shadow(color: .black.opacity(0.3), radius: 2, y: 1.5))
            g.drawLayer { l in   // one shadow under both
                let style = { (line: CGFloat) in StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round) }
                l.stroke(side, with: .color(.tripLine), style: style(once))
                l.stroke(main, with: .color(.tripLine), style: style(once * CGFloat(thicker ? Bundles.thickest : 1)))
            }
        }
        .frame(height: 130)
        .background(Color.page)
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
        .accessibilityHidden(true)   // the slider says how thick
    }
}

/// A few streets with the names a choice shows, drawn as on the map itself.
struct LabelsDrawing: View {
    let labels: MapLabels
    let satellite: Bool
    @Environment(\.colorScheme) private var scheme

    private static let names: [(text: String, kind: MapName.Kind, x: Double, y: Double, turn: Double, from: Int, photo: Bool?)] = [   // photo nil: on both maps
        ("Old Town", .area, 0.5, 0.17, 0, 0, true),
        ("Main Street", .street, 0.17, 0.44, -9, 1, true), ("Mill Lane", .street, 0.42, 0.835, -7, 1, true),
        ("Church Street", .street, 0.86, 0.785, 11, 2, true), ("Quay", .street, 0.105, 0.15, 84, 2, true),
        ("Museum", .sight, 0.6, 0.6, 0, 1, nil), ("Central Station", .sight, 0.84, 0.18, 0, 1, nil),
        ("Library", .sight, 0.33, 0.61, 0, 2, nil), ("Park", .sight, 0.12, 0.7, 0, 2, nil),
        ("Main Street", .street, 0.17, 0.44, -9, 0, false), ("Mill Lane", .street, 0.42, 0.835, -7, 0, false),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                ZStack {
                    Canvas { c, size in streets(&c, size) }
                    ForEach(Self.names.indices, id: \.self) { i in
                        let n = Self.names[i]
                        if n.photo != !satellite {
                            Image(uiImage: NameLook.image(n.text, n.kind, on: satellite ? .photo : scheme == .dark ? .night : .paper))
                                .rotationEffect(.degrees(n.turn))
                                .position(x: g.size.width * n.x, y: g.size.height * n.y)
                                .opacity(shown(n.kind, n.text, n.from))
                        }
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: labels)
            }
            .frame(height: 150)
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .accessibilityHidden(true)
            Text(words).font(.footnote).foregroundStyle(Color.muted)
        }
    }

    /// The orange line runs along Main Street, so that is the one you take most.
    private func shown(_ kind: MapName.Kind, _ text: String, _ from: Int) -> Double {
        if labels == .mine, satellite || kind == .sight { return kind == .area || text == "Main Street" ? 1 : 0 }
        return from <= (MapLabels.allCases.firstIndex(of: labels) ?? 0) ? 1 : 0
    }

    private func streets(_ g: inout GraphicsContext, _ size: CGSize) {
        let w = size.width, h = size.height
        g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(satellite ? Color(red: 0.25, green: 0.28, blue: 0.23) : .page))
        func street(_ points: [(CGFloat, CGFloat)]) -> Path {
            Path { p in p.addLines(points.map { CGPoint(x: $0.0 * w, y: $0.1 * h) }) }
        }
        let main = street([(-0.05, 0.5), (0.3, 0.38), (0.68, 0.46), (1.05, 0.34)]), side = street([(0.24, 0.4), (0.27, 0.89), (0.7, 0.75), (0.68, 0.46)])
        for s in [main, side, street([(0.7, 0.75), (1.05, 0.87)]), street([(0.1, 0.45), (0.11, -0.1)]), street([(0.27, 0.89), (0.28, 1.1)])] {
            g.stroke(s, with: .color(satellite ? Color(red: 0.45, green: 0.46, blue: 0.43) : .inset), style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
        }
        g.stroke(main, with: .color(.tripLine), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
    }

    private var words: String {
        switch (satellite, labels) {
        case (true, .few): "Neighbourhoods and towns"
        case (true, .some): "Also the longer streets, stations and well-known sights"
        case (true, .all): "Also smaller streets, parks, libraries, hospitals and universities"
        case (true, .mine): "Neighbourhoods, towns and the streets you take most"
        case (false, .mine): "The streets you take most, on top of the names of the map itself"
        case (false, .few): "Only the street and town names of the map itself"
        case (false, .some): "Also stations and well-known sights"
        case (false, .all): "Also parks, libraries, hospitals and universities"
        }
    }
}

/// Which ways of travelling count for Streets walked.
struct CountsDrawing: View {
    let cycling: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
            Image(systemName: "figure.walk")
            Image(systemName: "figure.run")
            if cycling { Image(systemName: "bicycle") }
            Spacer(minLength: 8)
            Group {
                Image(systemName: "xmark.circle")
                if !cycling { Image(systemName: "bicycle") }
                Image(systemName: "car.fill")
                Image(systemName: "bus.fill")
                Image(systemName: "tram.fill")
                Image(systemName: "ferry.fill")
            }
            .foregroundStyle(Color.muted)
        }
        .font(.subheadline)
        .foregroundStyle(Color.satsuma)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement()
        .accessibilityLabel(cycling ? "Walking, running and cycling count. Car, bus, tram, train and boat never do."
                                    : "Walking and running count. Cycling, car, bus, tram, train and boat don't.")
    }
}

/// Things with a sign between them: "diary + backup = both".
struct FlowDrawing: View {
    let parts: [(symbol: String, label: String)]
    let signs: [String]   // SF Symbols, one fewer than `parts`
    let spoken: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(parts.indices, id: \.self) { i in
                VStack(spacing: 6) {
                    Image(systemName: parts[i].symbol).font(.title3).foregroundStyle(i == parts.count - 1 ? Color.satsuma : Color.ink).frame(height: 28)
                    Text(parts[i].label).font(.footnote).foregroundStyle(Color.muted).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                if i < signs.count { Image(systemName: signs[i]).font(.footnote.weight(.semibold)).foregroundStyle(Color.muted).frame(height: 28) }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement()
        .accessibilityLabel(spoken)
    }

    static let backup = FlowDrawing(parts: [("iphone", "LifePath"), ("folder.fill", "Copy in Files")], signs: ["arrow.right"],
                                    spoken: "A copy of your diary goes from LifePath to Files.")
    static let restore = FlowDrawing(parts: [("book.closed", "Your diary"), ("doc", "Backup"), ("books.vertical.fill", "Both together")],
                                     signs: ["plus", "equal"], spoken: "The backup is added to your diary. You keep both.")
}

/// Redrawing old trips: every recorded point is there from the start, only the line through them is drawn again up to `share`.
struct RedrawDrawing: View {
    let share: Double

    var body: some View {
        Canvas { g, size in
            if share > 0 {
                g.stroke(Street.path(from: 4, to: 4 + (size.width - 8) * CGFloat(min(share, 1)), size), with: .color(.tripLine),
                         style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            for x in stride(from: CGFloat(4), through: size.width - 4, by: 14) {
                g.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: Street.y(x, size) - 2.5, width: 5, height: 5)), with: .color(.ink))
            }
        }
        .frame(height: 36)
        .accessibilityElement()
        .accessibilityLabel("Drawing new lines through your saved points")
        .accessibilityValue(min(max(share, 0), 1).formatted(.percent.precision(.fractionLength(0))))
    }
}
