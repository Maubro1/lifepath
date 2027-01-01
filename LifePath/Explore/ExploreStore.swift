import Core
import CoreLocation
import Diary
import MapKit
import SwiftUI

/// The spot the Explore tab looks from, and what is around it.
@MainActor @Observable final class ExploreStore {
    static let shared = ExploreStore()

    struct Spot: Identifiable, Hashable, Sendable {
        var id: Int64        // 0: where you are now
        var name: String
        var lat, lon: Double
    }
    struct Look: Sendable {
        var around: Around
        var trips: [[MKMapPoint]]                    // your lines there
        var side: Around.Side? = nil
        var ground: Around.Ground? = nil
        var near: [(all: Int, unseen: [(name: String, away: Double)])] = []   // streets per minute on foot, 0 to 30
    }

    private(set) var spots: [Spot] = []
    private(set) var chosen: Spot?
    private(set) var view: Look?
    private(set) var loading = true
    @ObservationIgnored private var points = -1
    @ObservationIgnored private var work: Task<Void, Never>?

    nonisolated static let radius = 2400.0

    /// Looks again when the diary has grown.
    func refresh() {
        guard let diary = Recorder.shared.readDiary else { loading = false; return }
        let n = (try? diary.lifeStats().points) ?? 0
        if n != points || view == nil { points = n; load(chosen) }
    }

    func choose(_ s: Spot) { view = nil; load(s) }

    private func load(_ want: Spot?) {
        guard let diary = Recorder.shared.readDiary else { loading = false; return }
        let here = DemoData.active ? nil : CLLocationManager().location?.coordinate, spot = here.map { ($0.latitude, $0.longitude) }
        work?.cancel()
        loading = true
        work = Task {
            let found = await Task.detached(priority: .userInitiated) { () -> ([Spot], Spot?) in
                let spots = (try? Self.spots(diary, here: spot)) ?? []
                return (spots, spots.first { $0.id == want?.id } ?? spots.first { $0.id != 0 } ?? spots.first)
            }.value
            guard !Task.isCancelled else { return }
            spots = found.0; chosen = found.1
            guard let s = found.1 else { view = nil; loading = false; return }
            let v = await Task.detached(priority: .userInitiated) { try? Self.look(diary, s) }.value
            guard !Task.isCancelled else { return }
            view = v; loading = false
        }
    }

    /// Where you spent most of the last two months, at least a night's worth; and where you are now.
    nonisolated static func spots(_ diary: Diary, here: (Double, Double)?) throws -> [Spot] {
        let now = Date()
        var time: [Int64: TimeInterval] = [:]
        for v in try diary.stayVisits(from: now.addingTimeInterval(-60 * 86_400)) { if let id = v.placeId { time[id, default: 0] += v.end.timeIntervalSince(v.start) } }
        let long = try diary.places().filter { p in p.isVisible(at: now) && (time[p.id] ?? 0) > 8 * 3600 }
        let often = long.sorted { a, b in (time[a.id] ?? 0, b.id) > (time[b.id] ?? 0, a.id) }.prefix(6)
        var out = often.compactMap { p -> Spot? in
            guard let pin = p.pin else { return nil }
            return Spot(id: p.id, name: p.name ?? "No name", lat: pin.lat, lon: pin.lon)
        }
        if let here { out.append(Spot(id: 0, name: "Where you are now", lat: here.0, lon: here.1)) }
        return out
    }

    private nonisolated static func look(_ diary: Diary, _ s: Spot) throws -> Look? {
        guard let a = try diary.around(lat: s.lat, lon: s.lon, radius: radius) else { return nil }
        return Look(around: a, trips: trips(diary, s.lat, s.lon), side: a.side(), ground: a.ground(), near: (0...30).map { a.streets(minutes: Double($0)) })
    }

    nonisolated static func trips(_ diary: Diary, _ lat: Double, _ lon: Double) -> [[MKMapPoint]] {
        let d = 2 * radius / PlaceGrid.mPerLat, e = d / max(cos(lat * .pi / 180), 0.05)
        let lines = (try? diary.tripLines(minLat: lat - d, maxLat: lat + d, minLon: lon - e, maxLon: lon + e, from: .distantPast, to: .distantFuture)) ?? []
        return lines.filter { $0.coords.count > 1 }.map { $0.coords.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) } }
    }

    /// White spots around every place you are at often, for the map.
    nonisolated static func whiteSpots(_ diary: Diary) -> [WhiteSpot] {
        var out: [WhiteSpot] = []
        for s in (try? spots(diary, here: nil)) ?? [] {
            guard !Task.isCancelled else { return [] }
            let found = (try? diary.around(lat: s.lat, lon: s.lon, radius: radius))?.whiteSpots() ?? []
            // Two homes near each other see the same ones.
            out += found.filter { f in !out.contains { Geo.distance($0.spot.lat, $0.spot.lon, f.lat, f.lon) < 60 } }.map { WhiteSpot(spot: $0, from: s) }
        }
        return out
    }
}

/// A walk being walked, kept on disk so that closing the app loses nothing.
struct OpenWalk: Codable, Equatable {
    var lat: [Double], lon: [Double]
    var names: [String?], lengths: [Double]
    var fresh: [[Double]], freshNames: [String?]
    var length: Double, new: Double
    var home: [Double]
    var started = Date(), done = 0.0, goingHome = false

    init(_ w: Around.Walk, home: (lat: Double, lon: Double)) {
        lat = w.coords.map(\.lat); lon = w.coords.map(\.lon); names = w.streets.map(\.name); lengths = w.streets.map(\.length)
        fresh = w.fresh.map { [$0.from, $0.to] }; freshNames = w.fresh.map(\.name)
        length = w.length; new = w.new; self.home = [home.lat, home.lon]
    }
    var walk: Around.Walk {
        var w = Around.Walk(coords: Array(zip(lat, lon)).map { (lat: $0.0, lon: $0.1) }, length: length, new: new, streets: Array(zip(names, lengths)).map { (name: $0.0, length: $0.1) })
        w.fresh = Array(zip(fresh, freshNames)).map { (from: $0.0[0], to: $0.0[1], name: $0.1) }
        return w
    }

    private static let file = URL.applicationSupportDirectory.appending(path: "walk.json")
    static func load() -> OpenWalk? {
        guard let w = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode(OpenWalk.self, from: $0) }), w.started.timeIntervalSinceNow > -6 * 3600 else { return nil }
        return w
    }
    static func save(_ w: OpenWalk?) {
        guard let w else { try? FileManager.default.removeItem(at: file); return }
        try? JSONEncoder().encode(w).write(to: file, options: .atomic)
    }
}
