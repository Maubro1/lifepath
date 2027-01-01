import Core
import Diary
import MapKit
import SwiftUI

/// A bit you went all the way around and never into, and the place of yours it is near.
struct WhiteSpot: Identifiable, Sendable {
    let spot: Around.Spot, from: ExploreStore.Spot
    var id: String { "\(spot.lat) \(spot.lon)" }
}

/// The white spots to draw; `round` counts up with every change.
struct WhiteSpots { var all: [WhiteSpot] = [], round = 0 }

/// Drawn by the map itself: small shapes, so they come at once and move in the same frame as the streets.
final class SpotShapes: MKMultiPolygon {
    private(set) var shown: [WhiteSpot] = []

    static func of(_ all: [WhiteSpot]) -> SpotShapes? {
        let good = all.filter { $0.spot.ring.count > 2 }, shapes = good.map { s in
            let c = s.spot.ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            return MKPolygon(coordinates: c, count: c.count)
        }
        guard !shapes.isEmpty else { return nil }
        let s = SpotShapes(shapes)
        s.shown = good
        return s
    }
    @MainActor var renderer: MKOverlayRenderer {
        let r = MKMultiPolygonRenderer(multiPolygon: self)
        r.fillColor = UIColor.white.withAlphaComponent(0.45); r.strokeColor = UIColor(Palette.satsuma); r.lineWidth = 1.5; r.lineJoin = .round
        return r
    }
}

/// What is in there: how often you went past, how much street it holds, and a walk into it.
struct SpotCard: View {
    let spot: WhiteSpot
    @State private var look: ExploreStore.Look?
    @State private var way: Around.Walk?
    @State private var days = 0
    @State private var done = false
    @State private var choosing = false
    @State private var walking: OpenWalk?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(days > 1 ? "You went past on \(days) days, never in." : "You went all the way around it, never in.").foregroundStyle(Color.ink)
                        Text("\(Format.distance(spot.spot.streets)) of streets inside").foregroundStyle(Color.muted)
                    }
                    .font(.callout)
                    if let look, let w = way {
                        RoundPicture(around: look.around, walk: w).frame(height: 190).frame(maxWidth: .infinity)
                            .background(Color.card).clipShape(.rect(cornerRadius: 18, style: .continuous))
                        Button("Walk into it") { choosing = true }.buttonStyle(PillButton(main: true))
                        Text("About \(ExploreScreen.walkTime(w.length)) from \(spot.from.name) and back").font(.footnote).foregroundStyle(Color.muted).frame(maxWidth: .infinity)
                    } else if done { Text("No way in on foot found on the map here.").font(.callout).foregroundStyle(Color.muted) }
                    else { ProgressView("Finding a way in").frame(maxWidth: .infinity, minHeight: 190) }
                }
                .padding(20)
            }
            .background(Color.page)
            .navigationTitle(spot.spot.names.first.map { "Around \($0)" } ?? "A white spot")
            .navigationBarTitleDisplayMode(.inline)
            .closeToTitle()
            .navigationDestination(isPresented: $choosing) {
                if let look { ChooseWalk(view: look, to: (spot.spot.lat, spot.spot.lon)) { walking = $0 } }
            }
        }
        .presentationDetents(choosing ? [.large] : [.medium, .large])
        .fullScreenCover(item: $walking) { WalkScreen(open: $0) }
        .task { await load() }
    }

    private func load() async {
        guard let diary = Recorder.shared.readDiary else { done = true; return }
        let s = spot
        let found = await Task.detached(priority: .userInitiated) { () -> (ExploreStore.Look?, Around.Walk?, Int) in
            let ring = s.spot.ring, pad = 0.0005
            let near = (try? diary.tripLines(minLat: ring.map(\.lat).min()! - pad, maxLat: ring.map(\.lat).max()! + pad, minLon: ring.map(\.lon).min()! - pad, maxLon: ring.map(\.lon).max()! + pad,
                                             from: .distantPast, to: .distantFuture)) ?? []
            let past = near.filter { l in l.coords.contains { p in ring.contains { Geo.distance($0.lat, $0.lon, p.lat, p.lon) < 45 } } }
            let days = Set(past.map { Calendar.current.startOfDay(for: $0.start) }).count
            guard let a = try? diary.around(lat: s.from.lat, lon: s.from.lon, radius: ExploreStore.radius), let w = a.pulled(to: (s.spot.lat, s.spot.lon)) else { return (nil, nil, days) }
            return (ExploreStore.Look(around: a, trips: ExploreStore.trips(diary, a.lat, a.lon)), w, days)
        }.value
        look = found.0; way = found.1; days = found.2; done = true
    }
}
