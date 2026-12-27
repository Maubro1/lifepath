import Core
import Network
import SwiftUI

/// The downloadable maps as rows of a Settings section: where your trips are first, other countries folded away.
struct MapRows: View {
    private let store = MapStore.shared

    var body: some View {
        if store.regions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Map on your iPhone").foregroundStyle(Color.ink)
                if store.looking {
                    HStack(spacing: 8) { ProgressView(); Text("Looking for maps").font(.subheadline).foregroundStyle(Color.muted) }
                } else {
                    if let problem = store.problem { Text(problem).font(.subheadline).foregroundStyle(Color.muted) }
                    Button("Look for maps") { store.start(byHand: true) }.buttonStyle(.borderless)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            let mine = store.regions.filter { store.near.contains($0.id) || store.state($0) != .offered }
            ForEach(mine.isEmpty ? store.regions : mine) { MapRow(region: $0) }
            if !mine.isEmpty, mine.count < store.regions.count {
                DisclosureGroup("Other countries") {
                    ForEach(store.regions.filter { r in !mine.contains { $0.id == r.id } }) { MapRow(region: $0) }
                }
            }
        }
    }
}

private struct MapRow: View {
    let region: MapRegion
    private let store = MapStore.shared
    @State private var onMobile = false   // the only internet right now is mobile data
    @State private var deleting = false

    var body: some View {
        let state = store.state(region), size = MapStore.size(region.bytes)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                TilesDrawing(share: share(state), badge: badge(state))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Map of \(name)").foregroundStyle(Color.ink)
                    Text(line(state, size)).font(.subheadline).foregroundStyle(Color.muted).monospacedDigit()
                    if case .downloading(let done) = state {
                        ProgressView(value: Double(done), total: Double(region.bytes)).tint(Color.satsuma).accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .combine)
                if ready(state) {
                    Spacer(minLength: 0)
                    Button("Delete", role: .destructive) { deleting = true }.buttonStyle(.borderless)
                }
            }
            if !ready(state) { SnapDrawing(); buttons(state, size) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fullSeparator()
        .task { for await path in NWPathMonitor() { onMobile = path.status == .satisfied && path.isExpensive } }
        .confirmationDialog("Delete the map of \(name)?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete map", role: .destructive) { store.delete(region) }
        } message: {
            Text("Your trips and their streets stay. New trips wait for the map servers again.")
        }
    }

    @ViewBuilder private func buttons(_ state: MapStore.State, _ size: String) -> some View {
        HStack(spacing: 20) {
            switch state {
            case .offered:
                Button(onMobile ? "Download with mobile data (\(size))" : "Download") { store.download(region, onMobile: onMobile) }
                    .buttonStyle(PillButton(main: true))
            case .failed:
                Button(onMobile ? "Try again with mobile data (\(size))" : "Try again") { store.download(region, onMobile: onMobile) }
                    .buttonStyle(PillButton(main: true))
            case .waiting, .downloading:
                if onMobile, !store.mobile.contains(region.id) {
                    Button("Use mobile data (\(size))") { store.download(region, onMobile: true) }
                }
                Button("Stop") { store.stop(region) }
            case .checking, .ready: EmptyView()
            }
        }
        .buttonStyle(.borderless)   // each button by itself, not the whole row
    }

    private var name: String { region.name == "Netherlands" ? "the Netherlands" : region.name }
    private func ready(_ state: MapStore.State) -> Bool { if case .ready = state { true } else { false } }

    private func share(_ state: MapStore.State) -> Double {
        switch state {
        case .offered, .waiting, .failed: 0
        case .downloading(let done): Double(done) / Double(region.bytes)
        case .checking, .ready: 1
        }
    }

    private func badge(_ state: MapStore.State) -> String? {
        switch state {
        case .offered, .downloading: nil
        case .waiting: "wifi"
        case .checking: "magnifyingglass"
        case .ready: "checkmark"
        case .failed: "exclamationmark"
        }
    }

    private func line(_ state: MapStore.State, _ size: String) -> String {
        switch state {
        case .offered: return size
        case .waiting: return onMobile && !store.mobile.contains(region.id) ? "Waits for Wi-Fi, \(size)" : "Starting, \(size)"
        case .downloading(let done): return "\(MapStore.size(done)) of \(size)"
        case .checking: return "Checking the map"
        case .failed(let message): return message
        case .ready(let date):
            let day = Format.date(date)?.formatted(.dateTime.day().month(.wide).year()) ?? date
            return "On your iPhone, from \(day)"
        }
    }
}

/// A map as 25 tiles that fill as it comes in, with a badge once there is something to say.
private struct TilesDrawing: View {
    let share: Double
    let badge: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let filled = Int((min(max(share, 0), 1) * 25).rounded(.down))
        Grid(horizontalSpacing: 2, verticalSpacing: 2) {
            ForEach(0..<5, id: \.self) { y in
                GridRow {
                    ForEach(0..<5, id: \.self) { x in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(y * 5 + x < filled ? Color.satsuma : Color.inset)
                            .frame(width: 10, height: 10)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: filled)
        .overlay(alignment: .bottomTrailing) {
            if let badge {
                Image(systemName: badge).font(.system(size: 11, weight: .bold)).foregroundStyle(Color.card)
                    .frame(width: 22, height: 22)
                    .background(Color.ink, in: .circle)
                    .overlay { Circle().stroke(Color.card, lineWidth: 2) }
                    .offset(x: 6, y: 6)
            }
        }
        .accessibilityHidden(true)   // the line beside it says the same
    }
}

/// What the map is for: a trip beside the streets, then on them.
private struct SnapDrawing: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                panel(snapped: false)
                Image(systemName: "arrow.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
                panel(snapped: true)
            }
            Text("Puts trips on the streets right away, without waiting for a server.").font(.footnote).foregroundStyle(Color.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Puts trips on the streets right away, without waiting for a server.")
    }

    private func panel(snapped: Bool) -> some View {
        Canvas { g, size in
            let w = size.width, h = size.height
            var streets = Path()
            for y in [0.3, 0.75] { streets.move(to: CGPoint(x: 0, y: h * y)); streets.addLine(to: CGPoint(x: w, y: h * y)) }
            for x in [0.25, 0.6, 0.9] { streets.move(to: CGPoint(x: w * x, y: 0)); streets.addLine(to: CGPoint(x: w * x, y: h)) }
            g.stroke(streets, with: .color(.card), lineWidth: 7)
            let on: [CGPoint] = [CGPoint(x: 0, y: h * 0.75), CGPoint(x: w * 0.6, y: h * 0.75), CGPoint(x: w * 0.6, y: h * 0.3), CGPoint(x: w, y: h * 0.3)]
            let off: [CGPoint] = [CGPoint(x: 0, y: h * 0.62), CGPoint(x: w * 0.2, y: h * 0.9), CGPoint(x: w * 0.4, y: h * 0.58), CGPoint(x: w * 0.7, y: h * 0.66),
                                  CGPoint(x: w * 0.52, y: h * 0.42), CGPoint(x: w * 0.75, y: h * 0.14), CGPoint(x: w, y: h * 0.42)]
            var trip = Path()
            trip.addLines(snapped ? on : off)
            g.stroke(trip, with: .color(.tripLine), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 48)
        .frame(maxWidth: 130)
        .background(Color.inset)
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
    }
}

/// The streets, rails and borders come from OpenStreetMap; its licence asks for this line with the map. Beside Apple's own "Legal".
struct MapCredit: View {
    let satellite: Bool
    static let gap: CGFloat = 12, below: CGFloat = 7   // to the side of the screen and to the panel below, for Apple's credits too
    @ScaledMetric(relativeTo: .caption2) private var size = 8.0

    var body: some View {
        Link(destination: URL(string: "https://www.openstreetmap.org/copyright")!) {
            Text("© OpenStreetMap contributors")
                .font(.system(size: size))
                .foregroundStyle(satellite ? Color.white : Color.muted)
                .shadow(color: satellite ? .black.opacity(0.6) : .clear, radius: 2)
                .padding(.top, 16).padding(.leading, 16).padding(.trailing, Self.gap).padding(.bottom, Self.below)   // easier to tap than to see
                .contentShape(.rect)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
