import Core
import CoreLocation
import Diary
import Observation
import os
import UIKit

/// Thin glue: feeds CoreLocation/CoreMotion into the pure MotionEngine and TrackFilter, executes the commands, writes the Diary.
@MainActor @Observable final class Recorder {
    static let shared = Recorder()
    static let pointsSaved = Notification.Name("app.lifepath.pointsSaved")   // posted on the main actor after a flush that wrote points

    private(set) var state: MotionState = .moving
    /// Time of the last transition into Still; nil otherwise.
    private(set) var stillSince: Date?
    private(set) var lastPoint: Date?
    private(set) var lastCheckIn: Date?
    private(set) var authorization: Authorization = .notDetermined
    private(set) var preciseLocation = false
    /// Effective deep sleep: the manual setting or thermal (fair counts only off the charger)/low power/battery.
    private(set) var deepSleep = false
    /// The Pause switch: GPS, keep-alive, significant-change and visit monitoring all off; every input ignored.
    private(set) var paused = false

    @ObservationIgnored let settings = AppSettings()
    @ObservationIgnored private var location: LocationService!
    @ObservationIgnored private var motion: MotionService!
    @ObservationIgnored private var engine = MotionEngine(deepSleep: false)
    @ObservationIgnored private var filter = TrackFilter(quality: .balanced)
    @ObservationIgnored private var buffer = PointBuffer()
    @ObservationIgnored private var clock = SafeClock()
    @ObservationIgnored private let steady = ContinuousClock.now
    @ObservationIgnored private var diary: Diary?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var recordingWanted = true   // the engine starts in Moving without a command
    @ObservationIgnored private var spotChecking = false
    @ObservationIgnored private var gpsOn = false
    @ObservationIgnored private var gpsSpot = false          // GPS is on for a spot check only
    @ObservationIgnored private var spotTimer: Timer?        // the only Timer in the app
    @ObservationIgnored private var lastActivity = Activity.unknown
    @ObservationIgnored private var lastStill: FilteredPoint?
    @ObservationIgnored private var deepSleepReason = ""
    @ObservationIgnored private var thermal: String?
    @ObservationIgnored private var lowPower: Bool?
    @ObservationIgnored private var charging: Bool?
    @ObservationIgnored private var flushFailedAt: Date?     // last failed write; nil while writes succeed
    /// First failed write of the current failure run; the status box shows it.
    private(set) var notSavingSince: Date?
    @ObservationIgnored private var diaryError: String?      // why the diary didn't open, for the health report
    @ObservationIgnored private var resumed = false          // the relaunch work that needs the diary has run
    @ObservationIgnored private var lastWakeReason = ""
    @ObservationIgnored private var struggle = false         // vehicle with only rough fixes: hundred-metre GPS
    @ObservationIgnored private var probing = false          // a 20 s full-accuracy probe during struggle
    @ObservationIgnored private var lastStationCheck = Date.distantPast
    @ObservationIgnored private var nearStation = false
    @ObservationIgnored private var lastStreetCheck = Date.distantPast
    @ObservationIgnored private var streets = 0              // streets and paths around the last checked fix
    @ObservationIgnored private var mapTile: (tile: Tile, ways: [Way])?   // from the downloaded map, where the diary has no streets yet
    @ObservationIgnored private var silence = (since: Date.distantFuture, seen: 0, stale: 0, best: -1.0)   // keep-alive positions since the last recording fix
    @ObservationIgnored private lazy var stations = Stations(Bundle.main.url(forResource: "Stations", withExtension: "bin")
        .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) } ?? Data())

    private static let log = Logger(subsystem: "app.lifepath.LifePath", category: "recorder")
    private static let version: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
    }()

    private init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        location = LocationService(recorder: self)
        motion = MotionService(recorder: self)
    }

    /// The time the diary goes by: the phone's clock, unless it was set within the last hour (`SafeClock`).
    private func time() -> Date {
        let before = clock.offset, now = clock.read(wall: Date(), steady: (ContinuousClock.now - steady) / .seconds(1))
        if clock.offset != before { buffer.add(LoggedEvent(t: now, kind: "clock", detail: "ahead \(Int(clock.offset)) s")) }
        return now
    }

    /// The phone's clock was set a short while ago: places, trips and days wait, they would count time that never passed.
    var clockChanged: Bool { _ = time(); return clock.offset != 0 }

    /// A changed clock that stayed: rest, filter and timers start over as after a launch, and nothing marked as done lies in the future.
    private func followClock() {
        _ = time()
        guard let change = clock.follow() else { return }
        let now = time()
        buffer.add(LoggedEvent(t: now, kind: "clock", detail: "followed \(Int(change)) s"))
        buffer.add(LoggedEvent(t: now, kind: "state", detail: "moving"))
        engine = MotionEngine(deepSleep: deepSleep); filter.reset(); motion.stopSteps(); spotTimer?.invalidate()
        state = .moving; stillSince = nil; lastStill = nil; recordingWanted = true; spotChecking = false; struggle = false; probing = false
        lastStationCheck = .distantPast; lastStreetCheck = .distantPast; nearStation = false; flushFailedAt = nil
        guard change < 0 else { return }
        for key in ["placesProcessedUntil", "activityUntil"] { try? diary?.rewindMeta(key, to: now) }
        try? diary?.setMeta("smoothingVersion", "")   // trips saved ahead of time would hide the ones before them
    }

    /// Idempotent. Called from `LifePathApp.init` once onboarded (so every background relaunch re-arms everything),
    /// otherwise from the last onboarding page; nothing prompts before it.
    func start() {
        guard !started else { return }
        started = true
        let now = time()
        buffer.add(LoggedEvent(t: now, kind: "launch", detail: Self.version))
        buffer.add(LoggedEvent(t: now, kind: "state", detail: "moving"))   // the engine starts in Moving
        buffer.add(LoggedEvent(t: now, kind: "struggle", detail: "off"))   // a killed app may have left it on in the report
        for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange,
                     UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification, UserDefaults.didChangeNotification] {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { self.refreshConditions() }
            }
        }
        // Launched before the first unlock after a reboot: the diary opens, and the relaunch backfill runs, once data is available.
        _ = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.flushFailedAt = nil; self.flush() }
        }
        _ = NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.noteZone() }
        }
        // Swiped away while running: save what is in memory and tell the owner it stopped.
        _ = NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.flush(); StoppedReminder.closing() }
        }
        location.start()
        location.setKeepAlive(true)
        motion.startActivity()
        refreshConditions()
        applyGPS()
        // A restore during onboarding opened it already; its resume() ran on the empty diary, so a restored last still point
        // never triggers a relaunch backfill up to now.
        if diary == nil { openDiary() }
    }

    /// Runs once, when the diary first opens (at launch, or after the first unlock).
    private func resume() {
        guard let diary, !resumed else { return }
        resumed = true
        let now = time()
        // A background relaunch runs no places pass: load the stored places so resting at a known place works before the app is opened.
        if PlaceService.shared.places.isEmpty { PlaceService.shared.places = (try? diary.places()) ?? [] }
        let last = try? diary.lastPoint()
        try? diary.pruneEvents(olderThan: min(now, last?.t ?? now).addingTimeInterval(-14 * 86400))   // a clock set far ahead never empties the log
        if lastPoint == nil { lastPoint = last?.t }
        // Relaunched after a rest (swiped away, phone off, a fence exit while suspended): backfill it up to the departure,
        // at most 30 min past the last still point, the longest any reading can have confirmed it.
        if let p = last, p.kind == .still, lastStill == nil {
            lastStill = p
            lastWakeReason = "relaunch"
            execute(.resolveDeparture(stillSince: p.t, until: min(now, p.t.addingTimeInterval(1800))), now)
        }
    }

    func requestWhenInUse() { location.requestWhenInUse() }
    func requestAlways() { location.requestAlways() }

    // MARK: Inputs from the services

    func send(_ e: MotionEvent) {
        guard !paused else { return }   // paused: nothing reaches the engine, nothing is recorded
        followClock()
        let now = time()
        lastCheckIn = now
        StoppedReminder.push()
        if nearStation, isNight(now) { nearStation = false; _ = engine.handle(.nearStation(false), at: now) }   // also when no fix comes in to check
        let before = engine.state
        let commands = engine.handle(e, at: now)
        // The wake log follows resolveDeparture in the same batch; take its reason before executing.
        for case .log(let l) in commands where l.kind == "wake" { lastWakeReason = l.detail }
        for c in commands { execute(c, now) }
        if engine.state != before {
            state = engine.state
            if state == .still { stillSince = now; motion.startSteps(from: Date()) }
            else if before == .still { stillSince = nil }
            // shortcut: a no-fix fallback (Moving → Still) learns its place after writing its first point at the fence; send it
            // before handling if that first point must sit on the pin too.
            if state == .settling || (state == .still && before == .moving) { _ = engine.handle(.enteredPlace(knownPlace(now)), at: now) }
        }
        if engine.state != .still, !engine.wandering, motion.counting { motion.stopSteps() }   // steps run through a wander check
        configureRecording()
        applyGPS()
        if engine.state != before || buffer.isDue(at: now) { flush() }
        if !settings.deepSleep, nightRest(now) != (deepSleepReason == "night") { refreshConditions() }   // 01:00 and 05:30 pass, a rest starts or ends
    }

    /// 01:00-05:30 at rest on a pinned place: save extra battery (owner, 2026-11-24).
    private func nightRest(_ now: Date) -> Bool {
        isNight(now) && engine.state == .still && knownPlace(now) != nil
    }

    private func isNight(_ t: Date) -> Bool {
        let c = Calendar.current.dateComponents([.hour, .minute], from: t), m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return (60..<330).contains(m)
    }

    /// The visible pin whose shape holds the rest's centre, from the places last loaded; nil elsewhere.
    // shortcut: rebuilds every visible place's region once per rest (a few ms); cache the shapes on placesChanged if places reach thousands.
    private func knownPlace(_ now: Date) -> PlaceShape? {
        guard let f = engine.fence else { return nil }
        return PlaceService.shared.places.lazy.compactMap { PlaceShape($0, at: now) }.first { $0.contains(lat: f.lat, lon: f.lon, hAcc: 0) }
    }

    func recordingFix(_ s: Sample) {
        if spotChecking {
            guard wakeFix(s, reason: "spotcheck") else { return }
            if s.hAcc >= 0 && s.hAcc <= 50 { endSpotCheck() }
        } else if recordingWanted {
            followClock()
            let now = time()
            endSilence(now)
            var s = s; s.t -= clock.offset
            guard let p = filter.process(s, receivedAt: now, activity: lastActivity) else { return send(.tick) }
            buffer.add(p, at: now)
            stationCheck(p)
            streetCheck(p)
            guard p.kind != .rough else { return send(.roughFix(s)) }   // stored for later judging; the engine decides on precise fixes
            lastPoint = p.t
            send(.fix(p))
        }
    }

    /// Every 30 s: a train station within 400 m (mapped as one point, while platforms run 200 m and more) keeps the engine recording
    /// through the wait. Europe's stations come with the app, others from the streets downloaded around past trips. Not where you
    /// usually stay long, or from 01:00 to 05:30: sleeping beside a station would keep GPS on all night. Under a station roof often
    /// only cell positions arrive: too vague to say you left the station, close enough to say you reached one.
    private func stationCheck(_ p: FilteredPoint) {
        guard p.hAcc <= 1500, p.t.timeIntervalSince(lastStationCheck) >= 30 else { return }
        lastStationCheck = p.t
        let r = 400.0, dLat = r / 111_320, dLon = r / (111_320 * cos(p.lat * .pi / 180))
        var near = stations.distance(lat: p.lat, lon: p.lon, within: r) != nil
            || ((try? diary?.stops(minLat: p.lat - dLat, maxLat: p.lat + dLat, minLon: p.lon - dLon, maxLon: p.lon + dLon)) ?? [])
                .contains { $0.kind == .rail && Geo.distance($0.lat, $0.lon, p.lat, p.lon) <= r }
        if near, isNight(p.t) || PlaceService.shared.places.contains(where: { place in
            place.isLongStay && place.pin.map { Geo.distance($0.lat, $0.lon, p.lat, p.lon) <= 150 } == true
        }) { near = false }
        guard near || p.hAcc <= 200 else { return }
        if near != nearStation { nearStation = near; log("station", near ? "near" : "away") }
        _ = engine.handle(.nearStation(near), at: time())
    }

    /// Every 30 s on foot or a bike: how many streets and paths are around, for the spacing of the points. The diary knows them where you
    /// have been, the downloaded map elsewhere (read once per tile); without either the spacing stays as it is.
    private func streetCheck(_ p: FilteredPoint) {
        guard onStreets, p.hAcc <= 50, p.t.timeIntervalSince(lastStreetCheck) >= 30 else { return }
        lastStreetCheck = p.t
        let b = Quality.around(lat: p.lat, lon: p.lon), before = quality.spacing(streets: streets)
        streets = (try? diary?.streetCount(minLat: b.minLat, maxLat: b.maxLat, minLon: b.minLon, maxLon: b.maxLon)) ?? 0
        if streets == 0 {
            let tile = Tile(lat: p.lat, lon: p.lon)
            if mapTile?.tile != tile {
                var ways: [Way] = []
                for map in MapStore.files() { if let found = try? map.tile(tile) { ways = found.ways; break } }
                mapTile = (tile, ways.filter { [.road, .foot, .cycle].contains($0.kind) })
            }
            streets = mapTile!.ways.filter { w in
                let lat = w.coords.map(\.lat), lon = w.coords.map(\.lon)
                return lat.max()! >= b.minLat && lat.min()! <= b.maxLat && lon.max()! >= b.minLon && lon.min()! <= b.maxLon
            }.count
        }
        let after = quality.spacing(streets: streets)
        if after != before { log("spacing", "\(after) m") }
    }

    private var onStreets: Bool { [.walking, .running, .cycling].contains(lastActivity) }

    /// Spot-check and significant-change positions; a fix older than 10 s is dropped. Returns whether it was sent.
    @discardableResult func wakeFix(_ s: Sample, reason: String) -> Bool {
        guard Date().timeIntervalSince(s.t) <= 10 else { return false }
        send(.wakeFix(s, reason: reason))
        return true
    }

    /// Over a minute without a recording fix is logged with what the keep-alive received meanwhile: was iOS silent, or only our recorder?
    private func endSilence(_ now: Date) {
        let s = Int(now.timeIntervalSince(silence.since))
        if s > 60 { log("silence", "\(s) s, keep-alive \(silence.seen), stale \(silence.stale), best \(Int(silence.best)) m") }
        silence = (now, 0, 0, -1)
    }

    /// Keep-alive positions confirm presence while Still; a stale one (> 10 s) is only a tick.
    func confirmFix(_ s: Sample) {
        if recordingWanted {
            silence.seen += 1
            if Date().timeIntervalSince(s.t) > 10 { silence.stale += 1 }
            else if s.hAcc >= 0 { silence.best = silence.best < 0 ? s.hAcc : min(silence.best, s.hAcc) }
        }
        send(Date().timeIntervalSince(s.t) <= 10 ? .confirmFix(s) : .tick)
    }

    func activityChanged(_ a: Activity, confident: Bool) {
        lastActivity = a
        send(.activity(a, confident: confident))
    }

    func authorizationChanged(_ a: Authorization, precise: Bool) {
        guard a != authorization || precise != preciseLocation else { return }
        authorization = a
        preciseLocation = precise
        buffer.add(LoggedEvent(t: time(), kind: "permission", detail: precise ? a.rawValue : "\(a.rawValue) approximate"))
        flush()   // a downgrade can end background running
    }

    func log(_ kind: String, _ detail: String) { buffer.add(LoggedEvent(t: time(), kind: kind, detail: detail)) }

    // MARK: Commands

    private func execute(_ c: Command, _ now: Date) {
        switch c {
        case .startRecording: recordingWanted = true; filter.reset(); silence = (now, 0, 0, -1)
        case .stopRecording: endSilence(now); recordingWanted = false
        case .startSpotCheck:
            spotChecking = true
            setSpotTimer(20) { self.endSpotCheck() }
        case .stopSpotCheck: endSpotCheck()
        case .scheduleSpotCheck(let after): setSpotTimer(after) { self.send(.spotCheckDue) }
        case .setKeepAlive(let on): location.setKeepAlive(on && !paused)
        case .armGeofence(let f): location.arm(f)
        case .disarmGeofence: location.disarm()
        case .writeStillPoint(let p):
            buffer.add(p, at: now)
            lastPoint = p.t
            lastStill = p
        case .resolveDeparture(let since, let until):
            guard clock.offset == 0, let still = lastStill else { break }   // iOS's motion history goes by the phone's clock
            let fence = Fence(lat: still.lat, lon: still.lon, radius: still.hAcc)
            let reason = lastWakeReason
            Task {
                let departure = await motion.departure(stillSince: since, until: now)
                // Unknown departure after a position-based wake: the walked stretch stays a gap, not still points.
                if departure == nil, ["geofence", "slc", "relaunch", "spotcheck", "keepalive"].contains(reason) { return }
                for p in Backfill.stillPoints(fence: fence, from: still.t, to: min(departure ?? now, until)) { buffer.add(p, at: time()) }
                flush()
                rewindPlaces(to: still.t)
            }
        case .fillUnconfirmed(let from, let to):
            guard let still = lastStill else { break }
            let fence = Fence(lat: still.lat, lon: still.lon, radius: still.hAcc)
            Task {
                // No motion permission, a step burst or moving activity in between: the stretch stays a gap.
                guard clock.offset == 0, MotionService.available, await motion.departure(stillSince: from, until: to) == nil else {
                    return log("gap", "unconfirmed")
                }
                // The engine writes the point at `to` itself.
                for p in Backfill.stillPoints(fence: fence, from: from, to: to) where p.t < to { buffer.add(p, at: time()) }
                flush()
                rewindPlaces(to: from)
            }
        case .setStruggle(let on): struggle = on; probing = false
        case .probe:
            probing = true
            Task {
                try? await Task.sleep(for: .seconds(20))
                probing = false
                configureRecording()
            }
        case .log(var e):
            if e.kind == "deepSleep", e.detail == "on" { e.detail = "on \(deepSleepReason)" }
            buffer.add(e)
        }
    }

    /// Replaces any pending spot-check timer.
    private func setSpotTimer(_ after: TimeInterval, _ fire: @escaping @MainActor @Sendable () -> Void) {
        spotTimer?.invalidate()
        spotTimer = Timer.scheduledTimer(withTimeInterval: after, repeats: false) { _ in MainActor.assumeIsolated { fire() } }
    }

    /// Every spot check, however it ends, is answered with `.spotCheckEnded`.
    private func endSpotCheck() {
        guard spotChecking else { return }
        spotChecking = false
        spotTimer?.invalidate()
        Task { self.send(.spotCheckEnded) }   // deferred: may be called while executing commands
    }

    private func applyGPS() {
        let on = !paused && (recordingWanted || spotChecking)
        if recordingWanted { gpsSpot = false }
        guard on != gpsOn else { return }
        gpsOn = on
        location.setGPS(on)
        if on && !recordingWanted { gpsSpot = true }
        buffer.add(LoggedEvent(t: time(), kind: "gps", detail: (on ? "on" : "off") + (gpsSpot ? " spotcheck" : "")))
    }

    // MARK: Conditions

    private var quality: Quality {
        let p = ProcessInfo.processInfo
        return p.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue || p.isLowPowerModeEnabled
            ? settings.quality.lower : settings.quality
    }

    private func configureRecording() {
        let q = quality
        filter.quality = q
        // Settling and spot checks need every fix; spacing applies only while Moving.
        location.configure(quality: q, spotCheck: spotChecking,
                           distanceFilter: state == .moving && !spotChecking ? q.spacing(streets: onStreets ? streets : 0) : kCLDistanceFilterNone,
                           automotive: lastActivity == .automotive, struggle: struggle && !probing, showsIndicator: settings.showsIndicator)
    }

    private func setPaused(_ on: Bool) {
        paused = on
        buffer.add(LoggedEvent(t: time(), kind: "pause", detail: on ? "on" : "off"))
        if on { spotTimer?.invalidate(); spotChecking = false; StoppedReminder.cancel() }
        location.setPaused(on)
        silence = (time(), 0, 0, -1)
        applyGPS()
        flush()
    }

    private func refreshConditions() {
        if settings.paused != paused { setPaused(settings.paused) }   // UserDefaults changes land here
        let now = time(), p = ProcessInfo.processInfo
        let t = p.thermalState, low = p.isLowPowerModeEnabled
        let name = switch t {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        default: "critical"
        }
        if name != thermal { thermal = name; buffer.add(LoggedEvent(t: now, kind: "thermal", detail: name)) }
        if low != lowPower { lowPower = low; buffer.add(LoggedEvent(t: now, kind: "lowPower", detail: low ? "on" : "off")) }
        let state = UIDevice.current.batteryState
        let onCharge = state == .charging || state == .full
        if onCharge != charging { charging = onCharge; buffer.add(LoggedEvent(t: now, kind: "charging", detail: onCharge ? "on" : "off")) }
        let battery = UIDevice.current.batteryLevel   // -1 when unknown
        let reason: String? = settings.deepSleep ? "manual"
            : nightRest(now) ? "night"
            : t.rawValue >= ProcessInfo.ThermalState.serious.rawValue || (t == .fair && !onCharge) ? "thermal"
            : low ? "lowPower"
            : battery >= 0 && battery < 0.2 && !onCharge ? "battery" : nil   // on the charger a low battery costs nothing
        deepSleepReason = reason ?? ""
        if (reason != nil) != deepSleep {
            deepSleep = reason != nil
            send(.deepSleepChanged(deepSleep))   // the engine's "deepSleep on" log gets the reason in execute
        } else {
            configureRecording()
        }
    }

    // MARK: Diary

    /// The open diary (nil before first unlock) for the map and the smoothing service (which writes only the derived cache).
    var readDiary: Diary? { diary }

    /// Screenshot mode: a generated diary, no recording, no services.
    func openDemo() {
        diary = try? DemoData.make()
        PlaceService.shared.places = (try? diary?.places()) ?? []
    }

    private func openDiary() {
        do { diary = try Diary(path: Diary.defaultPath()); diaryError = nil; noteZone(); resume() } catch {
            diaryError = error.localizedDescription
            Self.log.error("diary open failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Remembers the time zone, so a day abroad keeps its own clock.
    private func noteZone() { try? diary?.note(zone: TimeZone.current.identifier, at: time()) }

    /// Filled points older than the places cursor would never become visits otherwise.
    // shortcut: a places run saving its cursor at the same moment can win the race; the next fill or a rebuild catches it.
    private func rewindPlaces(to t: Date) {
        guard notSavingSince == nil else { return }   // the fill is still in memory
        // shortcut: a fill during a restore's merge skips this rewind (the merge rewinds to the backup's start); queue it if the log shows missed visits
        guard !holdWrites else { return }
        try? diary?.rewindMeta("placesProcessedUntil", to: t)
    }

    /// A small copy of the diary in the temporary folder, checked by opening it again; off the main thread.
    func backup(_ name: Backups.Name) async throws -> URL {
        flush()
        guard let diary else { throw CocoaError(.fileReadNoPermission) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(Backups.file(name))
        try? FileManager.default.removeItem(at: url)
        try await Task.detached(priority: name.automatic ? .utility : .userInitiated) { try diary.packedBackup(to: url) }.value
        return url
    }

    /// The diary, opened if needed, so a restore can run during onboarding before `start()`.
    func diaryForImport() -> Diary? {
        if diary == nil { openDiary() }
        return diary
    }

    /// While true (a restore is merging), points and events stay in the buffer; the merge flushes them when it ends.
    @ObservationIgnored var holdWrites = false

    func flush() {
        guard !holdWrites else { return }
        if let f = flushFailedAt, time().timeIntervalSince(f) < 30 { return }   // after a failure, retry at most every 30 s
        if diary == nil { openDiary() }   // before first unlock the protected file can't open yet
        let drops = filter.takeDropCounts()
        if !drops.isEmpty {
            buffer.add(LoggedEvent(t: time(), kind: "drops", detail: drops.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")))
        }
        if let d = filter.takeDopplerSummary() { buffer.add(LoggedEvent(t: time(), kind: "doppler", detail: d)) }
        let (points, events) = buffer.take()
        guard !points.isEmpty || !events.isEmpty else { return }
        do {
            guard let diary else { throw CocoaError(.fileNoSuchFile) }
            try diary.append(points)
            try diary.log(events)
            flushFailedAt = nil
            notSavingSince = nil
            if !points.isEmpty { NotificationCenter.default.post(name: Self.pointsSaved, object: nil) }   // the map redraws if visible
        } catch {
            buffer.putBack(points: points, events: events)
            if notSavingSince == nil { buffer.add(LoggedEvent(t: time(), kind: "flush", detail: "failed")); notSavingSince = time() }
            flushFailedAt = time()
        }
    }

    /// Points stored for the local day so far; read on demand, only while the screen is visible.
    func pointsToday() -> Int {
        flush()
        let now = Date()
        return (try? diary?.points(from: Calendar.current.startOfDay(for: now), to: now).count) ?? 0
    }

    func healthReport() -> String {
        flush()
        let now = Date(), from = now.addingTimeInterval(-3 * 86400)
        let points = (try? diary?.points(from: from, to: now)) ?? []
        // Raw fixes of confident walking stretches against their street: the phone's own accuracy, no ground truth needed.
        var offsets: [[(t: Date, d: Double)]] = []
        for trip in Trips.split(points) {
            guard let matches = try? diary?.matches(tripStart: trip.start), !matches.isEmpty,
                  let ways = try? diary?.ways(ids: Array(Set(matches.map(\.wayId)))) else { continue }
            offsets += Residuals.offsets(trip.points, matches: matches, ways: Dictionary(ways.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }))
        }
        let info: [String: String] = [
            "version": Self.version, "quality": settings.quality.rawValue, "effectiveQuality": quality.rawValue,
            "showsIndicator": "\(settings.showsIndicator)", "deepSleep": deepSleep ? "on \(deepSleepReason)" : "off",
            "authorization": authorization.rawValue, "preciseLocation": "\(preciseLocation)",
            "motion": "\(MotionService.available)", "state": state.rawValue,
            "diary": diary == nil ? "failed \(diaryError ?? "not opened")" : notSavingSince.map { "write failed since \($0)" } ?? "open",
        ]
        return HealthReport.render(HealthInput(now: now, events: (try? diary?.events(from: from, to: now)) ?? [],
                                               points: points, settings: info, streetOffsets: offsets))
    }
}
