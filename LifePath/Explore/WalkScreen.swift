import Core
import CoreLocation
import MapKit
import SwiftUI

extension OpenWalk: Identifiable { var id: Date { started } }

/// A walk on the map: the line, where you are, the next street and the way back. Leaving the line does nothing; the recorder goes on as always.
struct WalkScreen: View {
    @State var open: OpenWalk
    let around: Around?
    @Environment(\.dismiss) private var dismiss
    @State private var here: CLLocationCoordinate2D?
    @State private var off = 0.0
    @State private var camera: MapCameraPosition = .automatic
    @State private var finished = false
    @State private var lost = false

    private var walk: Around.Walk { open.walk }

    var body: some View {
        if finished { after } else { during }
    }

    private var during: some View {
        let w = walk, line = w.coords.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        let split = Self.split(w, open.done)
        return Map(position: $camera) {
            MapPolyline(coordinates: line).stroke(Color.page, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
            MapPolyline(coordinates: line).stroke(Color.satsuma.opacity(0.55), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            if split.count > 1 { MapPolyline(coordinates: split).stroke(Color.satsuma, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)) }
            UserAnnotation()
        }
        .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControls { MapUserLocationButton(); MapCompass() }
        .safeAreaInset(edge: .bottom) { panel(w) }
        .task { await follow() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; OpenWalk.save(open) }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .alert("No way home found on the map here", isPresented: $lost) { Button("OK") {} }
    }

    private func panel(_ w: Around.Walk) -> some View {
        let s = w.street(at: open.done), left = max(0, w.length - open.done), back = Date().addingTimeInterval(left / Around.pace)
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(off > 60 ? "Off the line" : s.next.map { "Next: \($0)" } ?? (open.goingHome ? "On your way home" : "Back where you began"))
                    .font(.display(22, relativeTo: .title2)).foregroundStyle(Color.ink)
                Text(off > 60 ? "That's fine, pick it up anywhere." : s.distance < 20 ? "Right here" : "in \(ExploreDetail.metres(s.distance))").font(.subheadline).foregroundStyle(Color.muted)
            }
            ProgressView(value: min(open.done / max(w.length, 1), 1)).tint(Color.satsuma)
            HStack {
                Text("\(Format.distance(left)) to go")
                Spacer()
                Text("back about \(back.formatted(date: .omitted, time: .shortened))")
            }
            .font(.subheadline.monospacedDigit()).foregroundStyle(Color.ink)
            HStack(spacing: 10) {
                if !open.goingHome { Button("Bring me home", action: home).buttonStyle(PillButton(main: true)) }
                Button("Stop") { OpenWalk.save(nil); if open.done > 100 { finished = true } else { dismiss() } }
                    .buttonStyle(PillButton(main: false))
            }
        }
        .padding(18)
        .background(Color.card, in: .rect(cornerRadius: 26, style: .continuous))
        .padding(10)
    }

    /// Follows you while this screen is open; the walk itself is recorded by the recorder.
    private func follow() async {
        if DemoData.active { move(open.walk.coords[open.walk.coords.count / 3]); return }
        do {
            for try await u in CLLocationUpdate.liveUpdates(.fitness) {
                guard let l = u.location, l.horizontalAccuracy < 60 else { continue }
                move((l.coordinate.latitude, l.coordinate.longitude))
            }
        } catch { Recorder.shared.log("walk", "no location: \(error.localizedDescription)") }
    }

    private func move(_ p: (lat: Double, lon: Double)) {
        here = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)
        let was = open.done, at = walk.progress(lat: p.lat, lon: p.lon, after: DemoData.active ? walk.length / 3 : was)
        off = at.off
        guard at.off <= 60 else { return }
        open.done = max(was, at.done)
        if open.done - was > 5 { OpenWalk.save(open) }
        if open.done > walk.length - 25 { OpenWalk.save(nil); finished = true }
    }

    private func home() {
        guard let c = here, let diary = Recorder.shared.readDiary else { lost = true; return }
        let to = (lat: open.home[0], lon: open.home[1]), at = (lat: c.latitude, lon: c.longitude)
        Task {
            let far = Geo.distance(at.lat, at.lon, to.lat, to.lon), mid = (lat: (at.lat + to.lat) / 2, lon: (at.lon + to.lon) / 2)
            let way = await Task.detached(priority: .userInitiated) { try? diary.around(lat: mid.lat, lon: mid.lon, radius: far / 2 + 600)?.way(from: at, to: to) }.value
            guard let way else { lost = true; return }
            open = OpenWalk(way, home: to); open.goingHome = true
            OpenWalk.save(open)
        }
    }

    /// Before and now, side by side.
    private var after: some View {
        let done = min(open.done, open.length), new = open.new * done / max(open.length, 1), line = Self.split(open.walk, done).map { (lat: $0.latitude, lon: $0.longitude) }
        return VStack(alignment: .leading, spacing: 20) {
            Spacer()
            Text("\(Format.distance(done)) walked").font(.display(30, relativeTo: .title)).foregroundStyle(Color.ink)
            if !open.goingHome { Text("About \(Format.distance(new)) of it somewhere new").foregroundStyle(Color.muted) }
            if let a = around, !open.goingHome {
                HStack(spacing: 12) {
                    ForEach([false, true], id: \.self) { now in
                        VStack(spacing: 8) {
                            AroundPicture(around: a, look: .door, radius: 1300, walked: now ? line : []).aspectRatio(1, contentMode: .fit)
                                .background(Color.card).clipShape(.circle)
                            Text(now ? "Now" : "Before").font(.subheadline.weight(now ? .semibold : .regular)).foregroundStyle(now ? Color.ink : Color.muted)
                        }
                    }
                }
            }
            Spacer()
            Button("Done") { dismiss() }.buttonStyle(PillButton(main: true))
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color.page)
    }

    /// The line up to `done` m.
    private static func split(_ w: Around.Walk, _ done: Double) -> [CLLocationCoordinate2D] {
        var out: [CLLocationCoordinate2D] = [], m = 0.0
        for (a, b) in zip(w.coords, w.coords.dropFirst()) {
            if out.isEmpty { out.append(CLLocationCoordinate2D(latitude: a.lat, longitude: a.lon)) }
            let d = Geo.distance(a.lat, a.lon, b.lat, b.lon), f = d > 0 ? min(1, (done - m) / d) : 1
            guard f > 0 else { break }
            out.append(CLLocationCoordinate2D(latitude: a.lat + (b.lat - a.lat) * f, longitude: a.lon + (b.lon - a.lon) * f))
            m += d
            if m >= done { break }
        }
        return out
    }
}
