import Core
import CoreLocation
import MapKit
import SwiftUI

extension OpenWalk: Identifiable { var id: Date { started } }

/// A walk on the map: dots become a line, one corner at a time on top, when you are back below. Leaving the line does nothing; the recorder goes on as always.
struct WalkScreen: View {
    @State var open: OpenWalk
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var here: CLLocationCoordinate2D?
    @State private var seen = Date()
    @State private var off = 0.0
    @State private var camera: MapCameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
    @State private var finished = false
    @State private var lost = false
    @State private var before: OpenWalk?                 // the walk itself, while you are being brought back
    @State private var streets: (around: Around, paths: ReachPaths)?
    @State private var replay = 0.0
    @State private var size = CGSize.zero

    private var walk: Around.Walk { open.walk }

    var body: some View {
        if finished { after } else { during }
    }

    private var during: some View {
        let w = walk, line = w.coords.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        let split = Self.split(w, open.done).map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        return Map(position: $camera) {
            MapPolyline(coordinates: line).stroke(Color.page, style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
            MapPolyline(coordinates: line).stroke(Color.satsuma, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round, dash: [0.1, 10]))
            if split.count > 1 { MapPolyline(coordinates: split).stroke(Color.satsuma, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)) }
            UserAnnotation()
        }
        .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControls { MapUserLocationButton(); MapCompass() }
        .safeAreaInset(edge: .top) { TimelineView(.periodic(from: .now, by: 10)) { t in corner(w, t.date) } }
        .safeAreaInset(edge: .bottom) { panel(w) }
        .task { await follow() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; OpenWalk.save(open) }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .sensoryFeedback(.impact, trigger: w.street(at: open.done).now)
        .alert("No way back found on the map here", isPresented: $lost) { Button("OK") {} }
    }

    /// The next corner, and nothing else.
    private func corner(_ w: Around.Walk, _ now: Date) -> some View {
        let s = w.street(at: open.done), a = w.turn(at: open.done), waiting = !DemoData.active && now.timeIntervalSince(seen) > 60
        var icon = "arrow.up", title = "Straight on", line = "Back where you began"
        if waiting { icon = "location.slash"; title = "Waiting for your position"; line = "Last seen at \(seen.formatted(date: .omitted, time: .shortened))" }
        else if off > 60 { icon = "arrow.triangle.swap"; title = "Off the line"; line = "That's fine, pick it up anywhere." }
        else if let next = s.next {
            if a > 30 { icon = "arrow.turn.up.right"; title = "Right" } else if a < -30 { icon = "arrow.turn.up.left"; title = "Left" }
            title += s.distance < 20 ? " here" : " in \(Self.metres(s.distance))"
            line = "into \(next)"
        } else { title = "\(Self.metres(max(0, w.length - open.done))) to go"; line = open.goingHome ? "On your way back" : line }
        return HStack(spacing: 16) {
            Image(systemName: icon).font(.title.weight(.semibold)).frame(width: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.display(22, relativeTo: .title2))
                Text(line).font(.callout).opacity(0.8).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color.page).padding(18)
        .background(Color.ink, in: .rect(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 12).padding(.top, 4)
        .accessibilityElement(children: .combine)
    }

    private func panel(_ w: Around.Walk) -> some View {
        let left = max(0, w.length - open.done), back = Date().addingTimeInterval(left / Around.pace)
        return VStack(spacing: 16) {
            HStack {
                fact("Back about", back.formatted(date: .omitted, time: .shortened))
                Spacer()
                fact("To go", Format.distance(left))
                Spacer()
            }
            HStack(spacing: 10) {
                if let was = before {
                    Button("Back to the walk") { open = was; before = nil; OpenWalk.save(open) }.buttonStyle(PillButton(main: true))
                } else if !open.goingHome { Button("Bring me back", action: home).buttonStyle(PillButton(main: true)) }
                Button("Stop") { OpenWalk.save(nil); if open.done > 100 { replay = open.done; finished = true } else { dismiss() } }.buttonStyle(PillButton(main: false))
            }
        }
        .padding(18)
        .background(Color.card, in: .rect(cornerRadius: 26, style: .continuous))
        .padding(10)
    }

    private func fact(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.subheadline).foregroundStyle(Color.muted)
            Text(value).font(.display(22, relativeTo: .title2)).monospacedDigit().foregroundStyle(Color.ink)
        }
        .accessibilityElement(children: .combine)
    }

    static func metres(_ m: Double) -> String { m < 950 ? "\(max(10, Int((m / 10).rounded()) * 10)) m" : Format.distance(m) }

    /// Follows you while this screen is open; the walk itself is recorded by the recorder.
    private func follow() async {
        if DemoData.argument("-done") != nil { open.done = walk.length * 0.8; replay = open.done; finished = true; return }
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
        off = at.off; seen = Date()
        guard at.off <= 60 else { return }
        open.done = max(was, at.done)
        if open.done - was > 5 { OpenWalk.save(open) }
        if open.done > walk.length - 25 { OpenWalk.save(nil); replay = open.done; finished = true }
    }

    private func home() {
        guard let c = here, let diary = Recorder.shared.readDiary else { lost = true; return }
        let to = (lat: open.home[0], lon: open.home[1]), at = (lat: c.latitude, lon: c.longitude)
        Task {
            let far = Geo.distance(at.lat, at.lon, to.lat, to.lon), mid = (lat: (at.lat + to.lat) / 2, lon: (at.lon + to.lon) / 2)
            let way = await Task.detached(priority: .userInitiated) { try? diary.around(lat: mid.lat, lon: mid.lon, radius: far / 2 + 600)?.way(from: at, to: to) }.value
            guard let way else { lost = true; return }
            before = open
            open = OpenWalk(way, home: to); open.goingHome = true
            OpenWalk.save(open)
        }
    }

    /// The walk among your streets. The slider goes through it again; all the way left is before you went.
    private var after: some View {
        let done = min(open.done, open.length), found = walk.found(at: done), whole = done > walk.length - 30
        return VStack(alignment: .leading, spacing: 18) {
            GeometryReader { g in
                if let s = streets {
                    let all = walk.coords.map { ReachPaths.at($0, s.around) }, part = Self.split(walk, replay).map { ReachPaths.at($0, s.around) }
                    let frame = StreetMap.fit(all, CGSize(width: g.size.width - 70, height: g.size.height - 110)), middle = CGPoint(x: g.size.width / 2, y: g.size.height / 2 + 20)
                    ZStack {
                        StreetMap(paths: s.paths, done: part, frame: frame, middle: middle)
                        if let p = part.last ?? all.first { Handle().position(StreetMap.point(p, frame, middle)) }
                    }
                } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .ignoresSafeArea(edges: .top)
            VStack(alignment: .leading, spacing: 6) {
                Text(open.goingHome || found.metres < 50 ? "\(Format.distance(done)) walked" : "\(Format.distance(found.metres)) you had never walked")
                    .font(.display(28, relativeTo: .title)).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
                if !open.goingHome, found.streets > 0 { Text("In \(found.streets) \(found.streets == 1 ? "street" : "streets") new to you").font(.callout).foregroundStyle(Color.muted) }
            }
            .padding(.horizontal, 20)
            Slider(value: $replay, in: 0...max(done, 1)).tint(Color.satsuma).padding(.horizontal, 20).accessibilityLabel("Go through the walk again")
            HStack(spacing: 10) {
                Button("Done") { OpenWalk.save(nil); dismiss() }.buttonStyle(PillButton(main: true))
                if !whole { Button("Keep walking") { OpenWalk.save(open); finished = false }.buttonStyle(PillButton(main: false)) }
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
        }
        .background(Color.page)
        .task {
            guard streets == nil, let diary = Recorder.shared.readDiary, let a = walk.coords.first else { return }
            streets = await Task.detached(priority: .userInitiated) { (try? diary.around(lat: a.lat, lon: a.lon, radius: 2400)).map { ($0, ReachPaths($0, whole: false)) } }.value
        }
    }

    /// The line up to `done` m.
    private static func split(_ w: Around.Walk, _ done: Double) -> [(lat: Double, lon: Double)] {
        var out: [(lat: Double, lon: Double)] = [], m = 0.0
        for (a, b) in zip(w.coords, w.coords.dropFirst()) {
            if out.isEmpty { out.append(a) }
            let d = Geo.distance(a.lat, a.lon, b.lat, b.lon), f = d > 0 ? min(1, (done - m) / d) : 1
            guard f > 0 else { break }
            out.append((a.lat + (b.lat - a.lat) * f, a.lon + (b.lon - a.lon) * f))
            m += d
            if m >= done { break }
        }
        return out
    }
}
