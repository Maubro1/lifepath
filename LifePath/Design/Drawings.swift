import Core
import MapKit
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
            + (quality.spacing(streets: .max) < quality.spacing ? ", closer where there are many streets" : "")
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

/// The blue location arrow: the top of an iPhone with the Dynamic Island, with and without it.
struct LocationArrowDrawing: View {
    let shown: Bool

    var body: some View {
        ZStack {
            HStack(spacing: 5) {
                Text(verbatim: "9:41").font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "cellularbars")
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
            }
            .font(.footnote).foregroundStyle(Color.ink)
            .padding(.horizontal, 22)
            // Always black, as on the phone; wider while something is in it.
            HStack {
                Image(systemName: "location.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(red: 0.04, green: 0.52, blue: 1))
                    .opacity(shown ? 1 : 0)
                Spacer(minLength: 0)
                Circle().fill(RadialGradient(colors: [Color(white: 0.2), Color(white: 0.07)], center: .center, startRadius: 0, endRadius: 5)).frame(width: 10, height: 10)
            }
            .padding(.horizontal, 10)
            .frame(width: shown ? 132 : 92, height: 28).background(Color.black, in: .capsule)
        }
        .padding(.top, 10).padding(.bottom, 12)
        .background(Color.page, in: UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous))
        .animation(.snappy, value: shown)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .accessibilityElement()
        .accessibilityLabel(shown ? "The top of your screen, with the blue arrow" : "The top of your screen, without the blue arrow")
    }
}

/// Line thickness: a small town with made-up trips, some streets taken once and one all the time. Its lines are made by the map's own code,
/// so this is what the map will look like when a few blocks fill the screen (owner, 27 Dec).
struct LinesDrawing: View {
    let once: Double, often: Double
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Canvas { g, size in
                g.scaleBy(x: size.width / Town.width, y: size.width / Town.width)
                Town.ground(&g, dark: dark)
            }
            Canvas { g, size in
                g.scaleBy(x: size.width / Town.width, y: size.width / Town.width)
                let lines = Town.lines(once: once, often: often)
                g.drawLayer { l in   // the shadow of the map: 1.2 points down, a little soft
                    l.addFilter(.shadow(color: .black.opacity(dark ? 0.6 : 0.4), radius: 1.3, y: 1.2))
                    l.fill(lines, with: .color(.tripLine), style: FillStyle(eoFill: true))
                }
            }
        }
        .aspectRatio(Town.width / Town.height, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
        .accessibilityHidden(true)   // the slider says how thick
    }
}

/// The town of `LinesDrawing`, in points. It goes on past its edges, so lines run off the picture.
private enum Town {
    static let width: CGFloat = 338, height: CGFloat = 160
    private static let past: CGFloat = 40   // points past every edge that are worked out too

    private static let main = curve((-70, 104), (-20, 98), (40, 84), (100, 72), (156, 78), (210, 94), (262, 90), (312, 70), (360, 56), (410, 50))
    private static let south = curve((100, 72), (108, 104), (104, 136), (112, 170), (116, 230))
    private static let north = curve((210, 94), (216, 58), (206, 24), (212, -10), (208, -70))
    private static let park = curve((40, 84), (30, 50), (44, 22), (84, 12), (124, 20), (150, 44), (156, 78))
    private static let back = curve((108, 104), (150, 116), (200, 124), (240, 120), (270, 122))
    private static let quay = curve((262, 90), (270, 122), (262, 150), (270, 190), (268, 230))
    private static let wide = [main, south, north, park, back, quay, curve((206, 24), (250, 26), (292, 14), (330, -6), (360, -40)),
                               curve((84, 12), (78, -20), (82, -70)), curve((-20, 98), (-24, 50), (-16, 0), (-22, -70)), curve((360, 56), (366, 110), (350, 160), (356, 230))]
    private static let narrow = [curve((-70, 146), (-20, 142), (40, 134), (104, 136)), curve((30, 50), (0, 46), (-24, 50)), curve((200, 124), (196, 160), (204, 230)),
                                 curve((150, 44), (180, 40), (206, 24)), curve((312, 70), (322, 30), (330, -6)), curve((262, 150), (310, 146), (350, 160))]

    /// The trips as the map draws them, worked out once.
    private static let streets: [CentreLines.Line] = {
        func part(_ road: [CGPoint], _ from: CGPoint, _ to: CGPoint) -> [CGPoint] {
            func at(_ p: CGPoint) -> Int { road.indices.min { hypot(road[$0].x - p.x, road[$0].y - p.y) < hypot(road[$1].x - p.x, road[$1].y - p.y) }! }
            let a = at(from), b = at(to)
            return a <= b ? Array(road[a...b]) : road[b...a].reversed()
        }
        let trips: [(times: Int, way: [CGPoint])] = [
            (30, main), (9, part(main, main[0], north[0]) + north), (5, Array(south.reversed()) + part(main, south[0], main[main.count - 1])), (1, park),
            (2, part(south, CGPoint(x: 104, y: 136), back[0]) + back + part(quay, back[back.count - 1], quay[0]))]
        return CentreLines.of(trips.flatMap { t in Array(repeating: t.way.map { (x: Double(2 * ($0.x + past)), y: Double(2 * ($0.y + past))) }, count: t.times) },
                              width: Int(2 * (width + 2 * past)), height: Int(2 * (height + 2 * past)), soft: 5, beside: 2)
    }()

    static func lines(once: Double, often: Double) -> Path {
        var path = Path()
        // 2.9 m in a point: the closest zoom that adds detail in the Netherlands.
        for s in LinesContent.shapes(streets, width: Int(2 * (width + 2 * past)), height: Int(2 * (height + 2 * past)), metres: 2.9, once: once, often: often) ?? [] {
            for ring in [s.outer] + s.holes { path.addLines(ring.map { CGPoint(x: CGFloat($0.x) / 2 - past, y: CGFloat($0.y) / 2 - past) }); path.closeSubpath() }
        }
        return path
    }

    /// Land, water, a park and streets in the colours of the map.
    static func ground(_ g: inout GraphicsContext, dark: Bool) {
        func colour(_ light: UInt32, _ night: UInt32) -> GraphicsContext.Shading { .color(Color(UIColor(rgb: dark ? night : light))) }
        func shape(_ p: [CGPoint]) -> Path { Path { $0.addLines(p); $0.closeSubpath() } }
        g.fill(Path(CGRect(x: 0, y: 0, width: width, height: height)), with: colour(0xF7F3EC, 0x1E2124))
        g.fill(shape(park + part(ofMain: 40...156)), with: colour(0xDFEDD3, 0x22302A))
        g.fill(shape(curve((84, 34), (104, 32), (120, 42), (114, 54), (94, 54), (80, 46), (84, 34))), with: colour(0xB5E2F7, 0x1D3948))
        g.stroke(Path { $0.addLines(curve((300, -70), (288, -20), (296, 40), (290, 100), (296, 160), (288, 230))) }, with: colour(0xB5E2F7, 0x1D3948), lineWidth: 15)
        for (shade, more) in [(colour(0xDAD5CB, 0x17191B), CGFloat(1.6)), (colour(0xFFFFFF, 0x3A3F44), CGFloat(0))] {   // edges first, so streets run into each other
            for (roads, across) in [(wide, CGFloat(9)), (narrow, CGFloat(6))] {
                for r in roads { g.stroke(Path { $0.addLines(r) }, with: shade, style: StrokeStyle(lineWidth: across + more, lineCap: .round, lineJoin: .round)) }
            }
        }
    }

    private static func part(ofMain x: ClosedRange<CGFloat>) -> [CGPoint] { main.filter { x.contains($0.x) }.reversed() }

    /// A smooth line through the points (Catmull-Rom), a point every 2.
    private static func curve(_ points: (CGFloat, CGFloat)...) -> [CGPoint] {
        let p = points.map { CGPoint(x: $0.0, y: $0.1) }
        var out: [CGPoint] = []
        for i in 0..<(p.count - 1) {
            let a = p[max(0, i - 1)], b = p[i], c = p[i + 1], d = p[min(p.count - 1, i + 2)]
            let n = max(2, Int(hypot(c.x - b.x, c.y - b.y) / 2))
            for k in 0..<n {
                let t = CGFloat(k) / CGFloat(n)
                func at(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    let e = 2 * b + (c - a) * t, f = (2 * a - 5 * b + 4 * c - d) * t * t, g = (3 * b - a - 3 * c + d) * t * t * t
                    return (e + f + g) / 2
                }
                out.append(CGPoint(x: at(a.x, b.x, c.x, d.x), y: at(a.y, b.y, c.y, d.y)))
            }
        }
        return out + [p[p.count - 1]]
    }
}

/// A few streets with the names a choice shows, drawn as on the map itself.
struct LabelsDrawing: View {
    let labels: MapLabels
    let satellite: Bool
    @Environment(\.colorScheme) private var scheme
    private var own: Bool { satellite || MKMapView.canHideNames }   // else Apple's street names always show

    private static let names: [(text: String, kind: MapName.Kind, x: Double, y: Double, turn: Double, from: Int, own: Bool?)] = [   // own nil: either way
        ("Riverton", .area, 0.5, 0.17, 0, 0, true), ("Old Town", .area, 0.86, 0.6, 0, 1, true),   // the town, a neighbourhood
        ("Main Street", .street, 0.17, 0.44, -9, 0, true), ("Mill Lane", .street, 0.42, 0.835, -7, 0, true),
        ("Church Street", .street, 0.86, 0.785, 11, 0, true), ("Quay", .street, 0.105, 0.15, 84, 0, true),
        ("Museum", .sight, 0.6, 0.6, 0, 1, nil), ("Central Station", .sight, 0.84, 0.18, 0, 1, nil),
        ("Library", .sight, 0.33, 0.61, 0, 1, nil), ("Park", .sight, 0.12, 0.7, 0, 1, nil),
        ("Main Street", .street, 0.17, 0.44, -9, 0, false), ("Mill Lane", .street, 0.42, 0.835, -7, 0, false),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                ZStack {
                    Canvas { c, size in streets(&c, size) }
                    ForEach(Self.names.indices, id: \.self) { i in
                        let n = Self.names[i]
                        if n.own != !own {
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
        if !own, kind == .street { return 1 }   // Apple's own, always there
        if labels == .mine { return kind == .area && from == 0 || text == "Main Street" ? 1 : 0 }
        return labels == .all || labels == .streets && from == 0 ? 1 : 0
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
        switch (own, labels) {
        case (true, .off): satellite ? "Only the photo and your lines" : "Only the map and your lines"
        case (false, .off), (false, .streets): "Apple's own street and town names, which always stay on this map"
        case (true, .streets): "Every street, smaller ones as you zoom in, and the city when you zoom out"
        case (true, .all): "Streets, neighbourhoods, stations, sights and parks, and the city when you zoom out"
        case (true, .mine): "The streets you take most, and the city when you zoom out"
        case (false, .mine): "The streets you take most, on top of the names of the map itself"
        case (false, .all): "Also stations, sights, parks, libraries, hospitals and universities"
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

    static let restore = FlowDrawing(parts: [("book.closed", "Your diary"), ("doc", "Backup"), ("books.vertical.fill", "Both")],
                                     signs: ["plus", "equal"], spoken: "The backup is added to your diary. You keep both.")
}

/// Redrawing old trips: every recorded point is there from the start, only the line through them is drawn again up to `share`.
struct RedrawDrawing: View {
    let share: Double
    var height: CGFloat = 36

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
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("Drawing new lines through your saved points")
        .accessibilityValue(min(max(share, 0), 1).formatted(.percent.precision(.fractionLength(0))))
    }
}
