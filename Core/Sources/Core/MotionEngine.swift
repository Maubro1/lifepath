import Foundation

public enum MotionState: String, Sendable { case moving, settling, still }

public struct Fence: Sendable, Equatable {
    public var lat, lon, radius: Double
    public init(lat: Double, lon: Double, radius: Double) { self.lat = lat; self.lon = lon; self.radius = radius }
    func contains(_ p: FilteredPoint) -> Bool { Geo.distance(p.lat, p.lon, lat, lon) <= radius }
    func stillPoint(at t: Date) -> FilteredPoint {
        FilteredPoint(t: t, lat: lat, lon: lon, rawLat: lat, rawLon: lon, hAcc: radius, speed: 0, kind: .still)
    }
}

public enum MotionEvent: Sendable {
    case fix(FilteredPoint)                 // recording manager, after filter
    case tick                               // keep-alive update or any wake; drives time-based rules
    case steps(Int)                         // cumulative since Still began
    case walked(Double)                     // pedometer metres since Still began, sent with `.steps`
    case roughFix(Sample)                   // a fix above the accuracy ceiling was stored; drives time-based rules like a tick
    case activity(Activity, confident: Bool)
    case wakeFix(Sample, reason: String)    // spot check, significant change
    case confirmFix(Sample)                 // keep-alive position: confirms presence while Still, else a tick
    case geofenceExit
    case spotCheckDue, spotCheckEnded
    case deepSleepChanged(Bool)             // effective deep sleep (manual setting OR thermal/low power/battery)
    case enteredPlace(PlaceShape?)          // the visible pin around the rest area, from the app on Settling; nil: none
    case nearStation(Bool)                  // the newest precise fix lies within 250 m of a mapped train station (from the app)
}

public enum Command: Sendable, Equatable {
    case startRecording, stopRecording
    case startSpotCheck, stopSpotCheck, scheduleSpotCheck(after: TimeInterval)
    case setKeepAlive(Bool)                 // keep-alive stays on in deep sleep too, so the spot-check timer fires
    case armGeofence(Fence), disarmGeofence
    case writeStillPoint(FilteredPoint)
    case resolveDeparture(stillSince: Date, until: Date) // app queries CoreMotion history, then backfills up to `until` at most
    case fillUnconfirmed(from: Date, to: Date) // app backfills still points over (from, to) only if motion history is clean
    case log(LoggedEvent)
    case setStruggle(Bool)                  // GPS yields only rough fixes in a vehicle: hundred-metre accuracy, 50 m filter
    case probe                              // 20 s at full accuracy while struggling
}

extension Activity {
    var isMoving: Bool { self == .walking || self == .running || isVehicle }
}

/// Decides moving / settling / still. Pure: all time comes from `now`; the app executes the returned commands.
public struct MotionEngine: Sendable {
    public private(set) var state: MotionState = .moving
    /// The settling fence (radius 20-100 m); while Still, wake fixes are judged against it.
    public private(set) var fence: Fence?
    private var deepSleep: Bool
    private var fixes: [FilteredPoint] = []   // last 7 min plus the newest older fix, so a full window can be proven
    private var quietSince: Date?             // last accepted fix, or entry into Moving
    private var lastVehicle: Date?            // any vehicle activity or a fix faster than 7 m/s
    private var lastConfidentVehicle: Date?   // blocks the indoor fallback: a ride through a tunnel
    private var lastKnown: Fence?             // last accepted fix or trusted wake fix, radius clamp(hAcc, 20, 100)
    private var stillSince: Date?
    private var lastStillPoint: Date?
    private var lastConfirmed = Date.distantPast   // Still entry on a fix or the last reading inside the rest area
    private var lastFixAt = Date.distantPast       // last accepted fix or trusted wake fix
    private var stopLogged = false                 // "still unconfirmed" logged for the current unconfirmed stretch
    private var spotDelay: TimeInterval = 30
    private var stopStart: Date?   // a real stop's start; a wander-return does not move it
    private var spotChecking = false
    private var stillByFallback = false       // the current/last Still came from the no-fix fallback
    private var needFixAfterWake = false      // woke from a fallback Still: no fix within 2 min returns to Still
    private var stepsThreshold = 15           // steps that wake from Still; 15, then 50, then 150 after each wander-return
    private var visitFence: Fence?            // the Still fence at the last wake; a Moving fix outside it resets the threshold
    private var wanderFence: Fence?           // same fence while a steps/walking wake could still be a wander
    private var wanderSince = Date.distantPast
    private var wanderFixed = false           // an accepted fix arrived since the wake
    private var stepLog: [(t: Date, n: Int)] = []   // step updates while Still: the last 40 s plus the newest older one
    private var walkedAt: Date?               // last confident walking/running while Still
    private var place: PlaceShape?            // the known place of this rest; kept through a wander, dropped on leaving
    private var walked = 0.0, walkedAtWake = 0.0   // pedometer metres since Still began; at the last wake
    private var lastDrift: (t: Date, d: Double, out: Bool)?   // the last 10 s drift window of a wander
    private var stepsPending = false          // a steps wake at a known place, waiting for keep-alive evidence
    private var paceSince: Date?              // steps at walking pace without a break since then (while Still)
    private var inVehicle = false             // the last telling activity was a vehicle; stationary/unknown keep it
    private var roughSince: Date?             // every fix since then was rough
    private var struggle = false
    private var lastProbe = Date.distantPast
    private var atStation = false             // near a train station, by the app's latest check
    private var rideMoved: (t: Date, lat: Double, lon: Double)?   // the last rough fix that showed the ride moving on
    private var adrift: Fence?                // the last rough fix, once far from the last precise one: that spot is behind you
    private var vagueWoke = false             // a vague reading woke GPS and no precise one has come since
    private var strayed: Double?              // Still: distance of the first keep-alive reading outside the rest area

    /// A steps/walking wake is still being checked for a wander; the app keeps counting steps meanwhile.
    public var wandering: Bool { wanderFence != nil }

    public init(deepSleep: Bool) {
        self.deepSleep = deepSleep
    }

    public mutating func handle(_ e: MotionEvent, at now: Date) -> [Command] {
        if quietSince == nil { quietSince = now }
        if case .deepSleepChanged(let on) = e { return setDeepSleep(on, now) }
        if case .enteredPlace(let p) = e {
            if p != nil || wanderFence == nil { place = p }   // a wander keeps its place
            guard state == .still, p != nil, let f = fence else { return [] }
            return [.armGeofence(departure(f))]                // a fallback Still learns its place after arming
        }
        if case .walked(let m) = e { walked = m; return [] }
        if case .nearStation(let on) = e { atStation = on; return [] }
        if case .activity(let a, let confident) = e, a.isVehicle || (confident && a != .unknown && a != .stationary) {
            inVehicle = a.isVehicle
        }
        if state == .still { return handleStill(e, now) }
        switch e {
        case .fix(let p):
            fixes.append(p)
            while fixes.count > 1, fixes[1].t <= now.addingTimeInterval(-Self.awake) { fixes.removeFirst() }
            var out = endStruggle(now)
            if wanderFence != nil { out += leaveCheck(now) } else { wanderOutside(p.lat, p.lon, p.hAcc) }
            wanderFixed = wanderFixed || (wanderFence != nil && now.timeIntervalSince(wanderSince) <= 60)
            return out + (wanderReturn(now) ?? onFix(p, now))
        case .tick, .confirmFix: return struggleCheck(now) + (wanderReturn(now) ?? onTick(now))
        case .roughFix(let s):
            // Far beyond its own error from the last precise fix: travelling, whatever CoreMotion says (trains often read as
            // stationary). Phones claim 1414 m for cell positions that were at most 700 m off (14-30 Nov 2026), hence the cap.
            // shortcut: this rules out most bad cell fixes at home; add a second consecutive fix if one slips through.
            let far = lastKnown.map { Geo.distance(s.lat, s.lon, $0.lat, $0.lon) > max(300, min(2 * s.hAcc, 1000)) } ?? false
            if far {
                inVehicle = true
                needFixAfterWake = false; visitFence = nil; wanderFence = nil; place = nil   // and the last rest: never back to it from here
                adrift = Self.pin(s.lat, s.lon, s.hAcc)
            }
            // One precise fix between two stretches of rough ones in a train started a stop, and 6 min later it counted as proven: a
            // rest 9 km behind the train cut the ride (19, 20 and 27 Nov 2026). A rough fix beyond its own error from it ends it.
            var out: [Command] = []
            if inVehicle, state == .settling, let f = fence, outside(s, f) {
                state = .moving; fixes = []; out = [log("state", "moving", now)]
            }
            // A train can bring only rough fixes for an hour: the ride goes on, unless they stay in one place for 30 min (a phone left
            // in a car in a garage).
            if inVehicle {
                if rideMoved.map({ Geo.distance(s.lat, s.lon, $0.lat, $0.lon) > max(300, s.hAcc) }) ?? true {
                    rideMoved = (now, s.lat, s.lon)
                    // The ride has left the station. Only while it moves on: waiting under the next station's roof is as far from the last
                    // precise fix, and there recording must go on however long the wait.
                    if far { atStation = false }
                }
                if let m = rideMoved { quietSince = max(quietSince ?? m.t, m.t) }
            }
            roughSince = roughSince ?? now
            return out + struggleCheck(now) + (wanderReturn(now) ?? onTick(now))
        case .steps(let n) where wanderFence != nil: logSteps(n, now)
        case .activity(let a, let confident) where a.isVehicle:
            lastVehicle = now
            if confident { lastConfidentVehicle = now; wanderFence = nil }   // backing out slowly is no wander
        case .activity: if !inVehicle { roughSince = nil; return endStruggle(now) }   // never on foot
        case .wakeFix(let s, _) where (0...100).contains(s.hAcc):   // a vague fix must not pin the place
            lastKnown = Self.pin(s.lat, s.lon, s.hAcc); lastFixAt = now; adrift = nil
            wanderOutside(s.lat, s.lon, s.hAcc)
        case .steps, .wakeFix, .geofenceExit, .spotCheckDue, .spotCheckEnded, .deepSleepChanged, .enteredPlace, .walked, .nearStation: break
        }
        return []
    }

    /// Three minutes in a vehicle with only rough fixes: GPS drops to hundred-metre mode, with a 20 s full-accuracy probe every 5 min.
    private mutating func struggleCheck(_ now: Date) -> [Command] {
        if struggle {
            guard now.timeIntervalSince(lastProbe) >= 300 else { return [] }
            lastProbe = now
            return [.probe, log("probe", "start", now)]
        }
        guard inVehicle, let r = roughSince, now.timeIntervalSince(r) >= 180 else { return [] }
        struggle = true; lastProbe = now
        return [.setStruggle(true), log("struggle", "on", now)]
    }

    /// A precise fix, on foot or Still: struggle mode ends.
    private mutating func endStruggle(_ now: Date) -> [Command] {
        roughSince = nil; rideMoved = nil
        guard struggle else { return [] }
        struggle = false
        return [.setStruggle(false), log("struggle", "off", now)]
    }

    /// Distance from the rest centre to the median position of the last 20 s of fixes (d), their median hAcc (n), and whether
    /// that position lies beyond the rest area by more than n + 15 m.
    private func drift(_ now: Date) -> (d: Double, n: Double, out: Bool)? {
        guard let w = wanderFence else { return nil }
        let recent = fixes.filter { $0.t >= now.addingTimeInterval(-20) }
        guard !recent.isEmpty else { return nil }
        func median(_ v: [Double]) -> Double { let s = v.sorted(); return (s[(s.count - 1) / 2] + s[s.count / 2]) / 2 }
        let lat = median(recent.map(\.lat)), lon = median(recent.map(\.lon)), n = median(recent.map(\.hAcc))
        let d = Geo.distance(lat, lon, w.lat, w.lon)
        // shortcut: the shape's accuracy allowance caps at 50 m, so a very vague median can leave a big place sooner; fine for N <= 35 m.
        return (d, n, d > w.radius + n + 15 && place?.contains(lat: lat, lon: lon, hAcc: n + 15) != true)
    }

    /// Leaving during a wander: the drift is beyond the rest area in two consecutive 10 s windows, and growing. One noisy fix never is.
    private mutating func leaveCheck(_ now: Date) -> [Command] {
        guard lastDrift.map({ now.timeIntervalSince($0.t) >= 10 }) ?? true, let d = drift(now) else { return [] }
        defer { lastDrift = (now, d.d, d.out) }
        guard d.out, let prev = lastDrift, prev.out, d.d > prev.d else { return [] }
        visitFence = nil; wanderFence = nil; stepsThreshold = 15; place = nil
        return [log("wake", "leave-drift", now)]
    }

    /// Departure fence: at a known place on its pin, reaching past the whole shape; otherwise 200 m around the rest.
    private func departure(_ f: Fence) -> Fence {
        guard let p = place else { return Fence(lat: f.lat, lon: f.lon, radius: 200) }
        let extent = p.region.map { c in let m = PlaceGrid.center(of: c); return Geo.distance(m.lat, m.lon, p.pin.lat, p.pin.lon) }.max() ?? 0
        return Fence(lat: p.pin.lat, lon: p.pin.lon, radius: max(200, extent + PlaceGrid.cellSize + 50))
    }

    private static func pin(_ lat: Double, _ lon: Double, _ hAcc: Double) -> Fence {
        Fence(lat: lat, lon: lon, radius: min(max(hAcc, 20), 100))
    }

    /// A position outside the visit fence (and the place's shape) ends the wander and resets the steps threshold.
    private mutating func wanderOutside(_ lat: Double, _ lon: Double, _ hAcc: Double) {
        guard let v = visitFence, Geo.distance(lat, lon, v.lat, v.lon) > v.radius,
              place?.contains(lat: lat, lon: lon, hAcc: hAcc) != true else { return }
        visitFence = nil; wanderFence = nil; stepsThreshold = 15; place = nil
    }

    /// At a known place pottering needs 50 steps; the wander backoff goes on from there.
    private var threshold: Int { place == nil ? stepsThreshold : max(stepsThreshold, 50) }

    /// A reading outside the rest area, allowing for accuracy: outside the fence circle and, at a known place, its shape.
    /// shortcut: the union keeps the circle's allowance for vague fixes (the shape caps it at 50 m), so leaving is caught exactly as
    /// fast as before but never faster; drop the circle if tiny places must wake sooner.
    private func outside(_ s: Sample, _ f: Fence) -> Bool {
        Geo.distance(s.lat, s.lon, f.lat, f.lon) - s.hAcc > f.radius && place?.contains(lat: s.lat, lon: s.lon, hAcc: s.hAcc) != true
    }

    /// The first 15 min of a stop away from a known place: check back every 15 s and wake on 15 steps, so a short wait
    /// (a platform, a queue) never leaves a gap when the walk resumes. Known places keep the slower checks and step backoff.
    private func fresh(_ now: Date) -> Bool {
        place == nil && stopStart.map { now.timeIntervalSince($0) < 900 } == true
    }

    /// Saving battery checks back every 15 min, but every minute while fresh: a short stop never sleeps through its departure.
    private func checkDelay(_ now: Date) -> TimeInterval { deepSleep ? (fresh(now) ? 60 : 900) : spotDelay }

    /// At a train station recording goes on instead of resting, however long the wait, so the ride is recorded from the platform
    /// and the trip split puts it on its own (owner, 30 Nov: "when my location is at or near a train station, don't stop tracking",
    /// "indefinitely"). Not on one of your pins; the app also reports no station at night and where you usually stay long, because a
    /// bed 190 m from a station would keep GPS on all night (29 Nov 2026).
    private var waitingForTrain: Bool { atStation && place == nil }

    /// Still points sit on the pin at a known place.
    private func stillPoint(_ f: Fence, _ now: Date) -> FilteredPoint {
        (place.map { Fence(lat: $0.pin.lat, lon: $0.pin.lon, radius: f.radius) } ?? f).stillPoint(at: now)
    }

    /// Back to Still after a steps/walking wake, no new still point, unless walking in the last 30 s (between buildings a resumed
    /// walk barely moves the fixes) or the drift lies outside: pottering (walked >= 40 m while the drift stays within its noise
    /// + 10 m), or 60 s with fixes. Away from your places only after `awake` (3 min once
    /// the stop has lasted 15 min).
    private mutating func wanderReturn(_ now: Date) -> [Command]? {
        guard let w = wanderFence, !walking(now), !waitingForTrain else { return nil }
        guard place != nil || now.timeIntervalSince(wanderSince) >= (fresh(now) ? Self.awake : 180) else { return nil }
        let d = drift(now)
        let potter = walked - walkedAtWake >= 40 && d.map { $0.d <= $0.n + 10 } == true
        guard potter || (wanderFixed && now.timeIntervalSince(wanderSince) >= 60 && d?.out != true) else { return nil }
        if !fresh(now) { stepsThreshold = threshold == 15 ? 50 : 150 }
        return goStill(w, now, writePoint: false) + [log("wake", potter ? "potter-return" : "wander-return", now)]
    }

    private mutating func onFix(_ p: FilteredPoint, _ now: Date) -> [Command] {
        quietSince = now; lastFixAt = now
        lastKnown = Self.pin(p.lat, p.lon, p.hAcc); adrift = nil; vagueWoke = false
        needFixAfterWake = false
        if p.speed > 7 { lastVehicle = now }
        let recent = fixes.filter { $0.t >= p.t.addingTimeInterval(-120) }
        var w = 0.0, lat = 0.0, lon = 0.0, acc = 0.0
        for f in recent {
            let wi = 1 / pow(max(f.hAcc, 1), 2)
            w += wi; lat += wi * f.lat; lon += wi * f.lon; acc += f.hAcc
        }
        let f = Fence(lat: lat / w, lon: lon / w, radius: min(max(acc / Double(recent.count), 20), 100))
        fence = f
        guard f.contains(p) else {
            guard state == .settling else { return [] }
            guard !tolerates(f, now) else { return settleCheck(now) }   // one outlier within the 10% allowance is no departure
            state = .moving
            if wanderFence == nil { place = nil }
            return [log("state", "moving", now)]
        }
        guard state == .moving else { return settleCheck(now) }
        state = .settling
        return [log("state", "settling", now)] + settleCheck(now)
    }

    /// Away from your places GPS stays on this long after the last movement. Most late starts were stops of under 7 min there, asleep
    /// a minute after the last step while the car or bus was about to leave (owner data, 15 Nov-25 Dec 2026).
    static let awake: TimeInterval = 420

    private func settleWindow(_ now: Date) -> TimeInterval {
        place == nil ? Self.awake : lastVehicle.map { now.timeIntervalSince($0) <= 600 } == true ? 360 : 120
    }

    /// The fixes of the settling window, from the newest one at or before its start.
    private func windowFixes(_ now: Date) -> ArraySlice<FilteredPoint> {
        let window = settleWindow(now)
        return fixes[(fixes.lastIndex(where: { $0.t <= now.addingTimeInterval(-window) }) ?? 0)...]
    }

    /// At most 10% of the window's fixes outside the fence; with fewer than 10 fixes, none.
    private func tolerates(_ f: Fence, _ now: Date) -> Bool {
        let w = windowFixes(now), outside = w.filter { !f.contains($0) }.count
        return w.count < 10 ? outside == 0 : outside * 10 <= w.count
    }

    /// Still once the window is proven by fixes (the oldest inside, so a walk-in is never tolerated) and the outlier
    /// tolerance holds, so one multipath outlier does not restart the clock.
    private mutating func settleCheck(_ now: Date) -> [Command] {
        // A newest fix that reports movement is a departure the positions don't show yet: after a minute without fixes a bus pulling
        // away at 5 m/s went to rest (18 Nov 2026).
        guard (fixes.last?.speed ?? -1) < 2 else { return [] }
        // Only fixes that go on prove a stop. One precise fix, then rough ones or none: 2 min later the train was 1.4 km on (27 Nov 2026).
        guard let newest = fixes.last?.t, now.timeIntervalSince(newest) <= 60, !(inVehicle && roughSince != nil) else { return [] }
        guard state == .settling, let f = fence, !(wanderFence != nil && walking(now)), !waitingForTrain else { return [] }   // a resumed walk is no stop
        let window = settleWindow(now)
        guard let oldest = windowFixes(now).first, oldest.t <= now.addingTimeInterval(-window),
              f.contains(oldest), tolerates(f, now) else { return [] }
        return goStill(f, now)
    }

    /// Settling without new fixes, or the indoor fallback: no fix for 5 min (2 min after waking from a fallback Still; 30 min in a
    /// vehicle, at riding speed or far from the last precise fix, for tunnels and carriages without signal), whatever steps or walking say, unless a confident vehicle was seen in the last 5 min.
    private mutating func onTick(_ now: Date) -> [Command] {
        let settled = settleCheck(now)
        if !settled.isEmpty { return settled }
        func quiet(_ d: Date?, _ limit: TimeInterval) -> Bool { d.map { now.timeIntervalSince($0) >= limit } ?? true }
        let riding = inVehicle || adrift != nil || (fixes.last?.speed ?? -1) >= 3
        guard quiet(quietSince, needFixAfterWake ? 120 : riding ? 1800 : 300), quiet(lastConfidentVehicle, 300), !waitingForTrain else { return [] }
        // The settling fence trails behind a walking arrival; pin to the last known position when it lies outside.
        var pinned = fence
        if let k = lastKnown, pinned.map({ Geo.distance(k.lat, k.lon, $0.lat, $0.lon) > $0.radius }) ?? true { pinned = k }
        // Arrived with only rough fixes: resting at the last precise spot put you back at the station you left, 18 km away.
        if let a = adrift { return goStill(a, now, fallback: true, writePoint: false) }
        let returning = needFixAfterWake
        if returning && !fresh(now) { stepsThreshold = threshold == 15 ? 50 : 150 }   // same backoff as a wander-return
        let out = goStill(pinned, now, fallback: true)
        return returning ? out + [log("wake", "indoor-nofix", now)] : out
    }

    /// A nil fence (nothing ever known) still stops GPS; the first wake fix then pins the place.
    private mutating func goStill(_ f: Fence?, _ now: Date, fallback: Bool = false, writePoint: Bool = true) -> [Command] {
        state = .still; wanderFence = nil; fence = f; stillSince = now; lastStillPoint = now
        lastConfirmed = fallback ? lastFixAt : now; stopLogged = false   // the no-fix fallback is confirmed only by its last fix
        stopStart = writePoint && !fallback ? now : (writePoint ? nil : stopStart)   // an indoor no-fix stop has no GPS to check back with
        fixes = []; spotDelay = fresh(now) ? 15 : 30; stillByFallback = fallback; needFixAfterWake = false; stepLog = []; walkedAt = nil
        walked = 0; stepsPending = false; paceSince = nil; strayed = nil; adrift = nil
        var out: [Command] = endStruggle(now) + [.stopRecording]
        if let f { out.append(.armGeofence(departure(f))) }
        out.append(.scheduleSpotCheck(after: checkDelay(now)))
        if let f, writePoint, confirmed(now) { out.append(.writeStillPoint(stillPoint(f, now))) }
        return out + [log("state", "still", now)]
    }

    private mutating func handleStill(_ e: MotionEvent, _ now: Date) -> [Command] {
        if stillSince.map({ now.timeIntervalSince($0) >= 1800 }) == true { stepsThreshold = 15 }   // a long rest forgets the backoff
        switch e {
        case .steps(let n):
            logSteps(n, now)
            let resumed = stepLog.count < 2 || now.timeIntervalSince(stepLog[stepLog.count - 2].t) > 30
            paceSince = !pace(now) ? nil : resumed ? now : paceSince ?? now
            if n >= threshold { return stepsWake("steps", now) }
            return stepsPending || walkCorroborated(now) ? stepsWake("activity", now) : []
        case .activity(let a, let confident):
            guard confident && a.isMoving else { return [] }
            if a.isVehicle {                              // a garage departure is no fix-less fallback
                lastVehicle = now; lastConfidentVehicle = now; stepsThreshold = 15
                return wake("activity", now)
            }
            walkedAt = now
            return walkCorroborated(now) ? stepsWake("activity", now) : []
        case .wakeFix(let s, let reason):
            guard s.hAcc >= 0 else { return [] }
            let k = Self.pin(s.lat, s.lon, s.hAcc)
            guard let f = fence else {                    // Still with no position yet: this fix pins the place
                guard s.hAcc <= 100 else { return [] }
                fence = k; lastKnown = k; lastStillPoint = now; lastConfirmed = now
                return [.armGeofence(Fence(lat: k.lat, lon: k.lon, radius: 200)), .writeStillPoint(stillPoint(k, now))]
            }
            guard outside(s, f) else { return confirm(s, now) ?? [] }
            lastKnown = k
            stepsThreshold = 15
            return wake(reason, now)
        case .geofenceExit:
            // Fixes just proved the rest: an exit in the same moment means the fence lies elsewhere, and waking on it loops all night.
            // It moves to the rest itself, so leaving still counts.
            if !stillByFallback, let s = stillSince, now.timeIntervalSince(s) < 10, let f = fence {
                return [.armGeofence(Fence(lat: f.lat, lon: f.lon, radius: 200)), log("still", "fence misplaced", now)]
            }
            return wake("geofence", now)
        case .spotCheckDue:
            guard !spotChecking else { return [] }
            spotChecking = true
            return [.startSpotCheck]
        case .spotCheckEnded:
            var out: [Command] = []
            if spotChecking {
                spotChecking = false
                let calm = place != nil && stillSince.map { now.timeIntervalSince($0) >= 1800 } == true   // 30 min at a known place
                spotDelay = fresh(now) ? 15 : min(max(spotDelay, 15) * 2, calm ? 900 : 300)
                out = [.stopSpotCheck, .scheduleSpotCheck(after: checkDelay(now))]
            }
            return out + stillPointIfDue(now)
        case .tick:
            return stillPointIfDue(now)
        case .confirmFix(let s):
            // Steps older than 5 min no longer count; the keep-alive wake is a wander, so positions can still send it back.
            if stepsPending, stepLog.last.map({ now.timeIntervalSince($0.t) <= 300 }) == true, s.hAcc >= 0, let f = fence, outside(s, f) {
                return wake("keepalive", now, wander: true)
            }
            // Away from your places readings moving away from the rest area are a departure by themselves: under a station roof a spot
            // check gets no GPS fix, and the train was 2 km on before anything else noticed (17 and 19 Nov 2026). One reading is not: they
            // come every ~10 s, and a wrong or repeated Wi-Fi position would switch GPS on many times an hour.
            // A cell position claims 1414 m but is usually within 100 m: waiting for its whole circle to clear the platform noticed
            // trains 1.4 to 2.4 km late, so at most 250 m of the claim counts here.
            // At a known place only precise readings count, outside its whole shape.
            if place == nil || s.hAcc <= 100, s.hAcc >= 0, let f = fence {
                // Only once until GPS or Wi-Fi confirms where you are: cell positions jumping around indoors would wake GPS all day.
                var near = s; near.hAcc = min(s.hAcc, vagueWoke ? s.hAcc : 250)
                if outside(near, f) {
                    let d = Geo.distance(s.lat, s.lon, f.lat, f.lon), first = strayed ?? d
                    strayed = first
                    if d > first + (s.hAcc <= 100 ? 30 : 100) { vagueWoke = vagueWoke || s.hAcc > 250; return wake("keepalive", now, wander: true) }
                } else if s.hAcc <= 100 { strayed = nil; vagueWoke = false }
            }
            return (confirm(s, now) ?? []) + stillPointIfDue(now)
        case .fix, .deepSleepChanged, .enteredPlace, .walked, .roughFix, .nearStation:
            return []
        }
    }

    /// A steps/walking wake. At a known place GPS stays off until a keep-alive reading lies outside the shape, the geofence
    /// fires, or steps keep walking pace for 3 min (Wi-Fi/cell readings typically move within 30-60 s of leaving).
    private mutating func stepsWake(_ reason: String, _ now: Date) -> [Command] {
        guard place != nil else { return wake(reason, now, wander: true) }
        if paceSince.map({ now.timeIntervalSince($0) >= 180 }) == true { return wake(reason, now, wander: true) }
        guard !stepsPending else { return [] }
        stepsPending = true
        return [log("still", "steps-pending", now)]
    }

    /// A pocket fidget can look like confident walking: it counts only with >= 8 steps arriving within 20 s of it (counted
    /// from the step updates logged since this Still began), and only at the base threshold: once a wander-return has
    /// raised it, steps alone decide.
    private func walkCorroborated(_ now: Date) -> Bool {
        guard threshold == 15, let w = walkedAt, now.timeIntervalSince(w) <= 20, let last = stepLog.last,
              last.t >= w.addingTimeInterval(-20) else { return false }
        let before = stepLog.last { $0.t < w.addingTimeInterval(-20) }?.n ?? 0
        return last.n - before >= 8
    }

    private mutating func logSteps(_ n: Int, _ now: Date) {
        stepLog.append((now, n))
        while stepLog.count > 1, stepLog[1].t < now.addingTimeInterval(-40) { stepLog.removeFirst() }
    }

    /// At least 35 steps in the last 30 s (walking pace is ~50), within 3 min of the wake: someone walking, not cooking or
    /// cleaning; after 3 min the positions decide alone, so busy pottering cannot hold GPS on.
    private func walking(_ now: Date) -> Bool { pace(now) && now.timeIntervalSince(wanderSince) <= 180 }

    private func pace(_ now: Date) -> Bool {
        guard let last = stepLog.last else { return false }
        let before = stepLog.last { $0.t <= now.addingTimeInterval(-30) }?.n ?? stepLog[0].n
        return last.n - before >= 35
    }

    private mutating func wake(_ reason: String, _ now: Date, wander: Bool = false) -> [Command] {
        var out: [Command] = spotChecking ? [.stopSpotCheck] : []
        out += [.startRecording, .disarmGeofence, .setKeepAlive(true)]
        // The departure backfill covers only confirmed time: nothing confirmed the place after that.
        if let s = stillSince { out.append(.resolveDeparture(stillSince: s, until: min(now, lastConfirmed.addingTimeInterval(1800)))) }
        state = .moving; spotChecking = false; stillSince = nil; quietSince = now; needFixAfterWake = stillByFallback
        visitFence = fence; wanderFence = wander ? fence : nil; wanderSince = now; wanderFixed = false
        walkedAtWake = walked; lastDrift = nil
        if !wander { place = nil }
        return out + [log("wake", reason, now), log("state", "moving", now)]
    }

    /// A still point at t needs a reading that confirmed presence at most 30 min before t (t - lastConfirmed <= 1800 s),
    /// in deep sleep too. The unconfirmed stretch starts at the last point written.
    private func confirmed(_ now: Date) -> Bool { now.timeIntervalSince(lastConfirmed) <= 1800 }

    /// A reading (hAcc <= 100 m) consistent with the rest area, allowing for its accuracy, confirms presence. After an
    /// unconfirmed stretch the app may fill it from motion history; a point is written for now.
    private mutating func confirm(_ s: Sample, _ now: Date) -> [Command]? {
        guard let f = fence, (0...100).contains(s.hAcc), !outside(s, f) else { return nil }
        defer { lastConfirmed = now; stopLogged = false }
        guard !confirmed(now), let from = lastStillPoint else { return [] }
        lastStillPoint = now
        return [.fillUnconfirmed(from: from, to: now), .writeStillPoint(stillPoint(f, now))]
    }

    private mutating func stillPointIfDue(_ now: Date) -> [Command] {
        guard let f = fence, let last = lastStillPoint, now.timeIntervalSince(last) >= 300 else { return [] }
        guard confirmed(now) else { defer { stopLogged = true }; return stopLogged ? [] : [log("still", "unconfirmed", now)] }
        lastStillPoint = now
        return [.writeStillPoint(stillPoint(f, now))]
    }

    private mutating func setDeepSleep(_ on: Bool, _ now: Date) -> [Command] {
        guard on != deepSleep else { return [] }
        deepSleep = on
        var out: [Command] = []
        if state == .still {
            if on {
                if spotChecking { spotChecking = false; out.append(.stopSpotCheck) }
                out.append(.scheduleSpotCheck(after: checkDelay(now)))
            } else {
                spotDelay = 30
                out += [.setKeepAlive(true), .scheduleSpotCheck(after: spotDelay)]
            }
        }
        return out + [log("deepSleep", on ? "on" : "off", now)]
    }

    private func log(_ kind: String, _ detail: String, _ t: Date) -> Command { .log(LoggedEvent(t: t, kind: kind, detail: detail)) }
}
