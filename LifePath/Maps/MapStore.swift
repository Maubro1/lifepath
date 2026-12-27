import Core
import CryptoKit
import Diary
import Foundation
import Observation
import UIKit

/// Downloads whole maps (one file per country) so trips get their streets from the phone instead of the slow public servers.
/// iOS itself runs the download, so it goes on while LifePath is closed and waits for Wi-Fi by itself. A file is used only after its size,
/// checksum and contents are right; until then the older one stays. `StreetService` reads the files, a diary keeps the tiles its trips need.
@MainActor @Observable final class MapStore {
    static let shared = MapStore()
    enum State: Equatable { case offered, waiting, downloading(Int64), checking, ready(String), failed(String) }

    private(set) var regions: [MapRegion] = []
    private(set) var installed: [String: String] = [:]   // region id: map date
    private(set) var near: Set<String> = []              // regions with trips in them
    private(set) var mobile: Set<String> = []            // downloads allowed on mobile data
    private(set) var looking = false
    private(set) var problem: String?                    // why there is no list of maps
    private var busyStates: [String: State] = [:]
    @ObservationIgnored private var starting = false
    @ObservationIgnored private let settings = UserDefaults.standard

    // Set by hand in Settings: "yes" downloads wherever your trips are, "no" (deleted or stopped) never by itself.
    private func choiceKey(_ id: String) -> String { "map-\(id)" }
    private nonisolated static let base = URL(string: "https://github.com/Maubro1/lifepath/releases/download/maps/")!

    @ObservationIgnored private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: "app.lifepath.LifePath.maps")
        c.sessionSendsLaunchEvents = false   // a finished file waits until LifePath runs anyway
        c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.urlCache = nil
        c.httpAdditionalHeaders = ["User-Agent": "LifePath"]
        return URLSession(configuration: c, delegate: MapDownloads(), delegateQueue: .main)
    }()

    private init() { if DemoData.active { sample() } }

    func state(_ r: MapRegion) -> State { busyStates[r.id] ?? installed[r.id].map { .ready($0) } ?? .offered }
    /// A map is on its way right now (not only waiting for Wi-Fi).
    var downloading: Bool {
        busyStates.values.contains { s in
            switch s { case .downloading, .checking: true; default: false }
        }
    }

    /// The areas whose map comes in one file soon: it is on its way, or starts by itself. Nobody asks the slow public servers for streets there.
    /// `having`: the regions whose map is on the phone.
    func coming(having: [String]) -> [[Double]] {
        regions.filter { r in
            guard !having.contains(r.id) else { return false }
            switch busyStates[r.id] {
            case .waiting, .downloading, .checking: return true
            case .failed: return false
            default: return automatic && settings.string(forKey: choiceKey(r.id)) != "no" && settings.string(forKey: "mapBad") != r.file
            }
        }.compactMap(\.bounds)
    }

    /// Each time LifePath opens: looks for new maps (once a week), picks up what finished meanwhile, starts what your trips need.
    func start(byHand: Bool = false) {
        guard !starting, !DemoData.active else { return }
        starting = true
        Task {
            await look(byHand: byHand)
            await go()
            starting = false
        }
    }

    // MARK: What there is

    private func look(byHand: Bool) async {
        if regions.isEmpty, let saved = settings.data(forKey: "mapIndex") { regions = (try? MapIndex.regions(saved)) ?? [] }
        let age = Date().timeIntervalSince1970 - settings.double(forKey: "mapLooked")
        guard byHand || (automatic && (age < 0 || age > (regions.isEmpty ? 86_400 : 7 * 86_400))) else { return }
        looking = true
        defer { looking = false }
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.allowsCellularAccess = byHand || settings.object(forKey: "streetsOnCellular") as? Bool ?? true
        let net = URLSession(configuration: c)
        defer { net.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await net.data(from: Self.base.appendingPathComponent("index.json"))
            settings.set(Date().timeIntervalSince1970, forKey: "mapLooked")   // no internet doesn't count: then the next opening looks again
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { problem = "There is no map to download yet."; return }
            guard code == 200 else { problem = "The list of maps can't be reached right now."; return }
            regions = try MapIndex.regions(data)
            settings.set(data, forKey: "mapIndex")
            problem = regions.isEmpty ? "There is no map to download yet." : nil
        } catch is MapIndex.NeedsUpdate { problem = "Update LifePath to download maps." }
        catch is URLError { problem = "No internet right now." }
        catch { problem = "The list of maps can't be read right now." }
    }

    private var automatic: Bool { settings.object(forKey: "downloadStreets") as? Bool ?? true }

    private func wanted(_ r: MapRegion) -> Bool {
        let choice = settings.string(forKey: choiceKey(r.id))
        guard choice != "no", settings.string(forKey: "mapBad") != r.file, MapIndex.due(installed: installed[r.id], offered: r.date) else { return false }
        return choice == "yes" || (automatic && near.contains(r.id))
    }

    private func go() async {
        let regions = regions, diary = Recorder.shared.readDiary
        let found = await Task.detached(priority: .utility) { () -> (installed: [String: String], near: Set<String>, arrived: Set<String>) in
            let near = regions.filter { r in
                guard let diary, let b = r.bounds else { return false }
                return (try? diary.hasTrips(minLat: b[0], maxLat: b[2], minLon: b[1], maxLon: b[3])) ?? false
            }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.folder().path)) ?? []
            return (Dictionary(uniqueKeysWithValues: Self.files().map { ($0.region, $0.date) }), Set(near.map(\.id)), Set(names.filter { $0.hasSuffix(".new") }))
        }.value
        installed = found.installed; near = found.near
        // Downloaded, but LifePath was closed before it was checked.
        for name in found.arrived {
            // Only what is still there and not being checked already.
            guard !busyStates.values.contains(.checking), let url = try? Self.folder().appendingPathComponent(name),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            if let r = regions.first(where: { $0.file + ".new" == name }) { await check(r) } else { try? FileManager.default.removeItem(at: url) }
        }
        let missing = regions.filter { wanted($0) && busyStates[$0.id] != .checking }
        guard settings.bool(forKey: "mapTask") || !missing.isEmpty else { return }
        var running = Set<String>()
        for task in await session.allTasks {
            guard task.state == .running, let r = MapDownloads.region(task) else { continue }
            running.insert(r.id)
            if task.originalRequest?.allowsCellularAccess == true { mobile.insert(r.id) }
            progress(r, task.countOfBytesReceived)
        }
        // Swiped away while downloading: iOS hands over what it had in the first moments.
        if running.isEmpty, settings.bool(forKey: "mapTask") { try? await Task.sleep(for: .seconds(1)) }
        settings.set(!running.isEmpty, forKey: "mapTask")
        for r in missing where !running.contains(r.id) && busyStates[r.id] != .checking && wanted(r) { begin(r, byHand: false, onMobile: false) }
    }

    // MARK: Buttons

    /// `onMobile`: the button that named the size on mobile data was tapped.
    func download(_ r: MapRegion, onMobile: Bool) {
        settings.set("yes", forKey: choiceKey(r.id))
        settings.removeObject(forKey: "mapBad")
        Task {
            await cancel(r)
            begin(r, byHand: true, onMobile: onMobile)
        }
    }

    func stop(_ r: MapRegion) {
        settings.set("no", forKey: choiceKey(r.id))
        Task { await cancel(r) }
    }

    /// Only the map file goes. The streets your trips use are kept in the diary.
    func delete(_ r: MapRegion) {
        settings.set("no", forKey: choiceKey(r.id))
        Task {
            await cancel(r)
            Self.remove(r.id, except: nil)
            installed[r.id] = nil
        }
    }

    // MARK: Downloading

    private func cancel(_ r: MapRegion) async {
        if settings.bool(forKey: "mapTask") {
            for task in await session.allTasks where MapDownloads.region(task)?.id == r.id { task.cancel() }
        }
        busyStates[r.id] = nil
        mobile.remove(r.id)
    }

    private func begin(_ r: MapRegion, byHand: Bool, onMobile: Bool) {
        guard let folder = try? Self.folder() else { return fail(r, "The map can't be saved right now. Try again later.") }
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if let free, free < r.bytes + 100_000_000 {
            return fail(r, "Not enough free space. The map needs \(Self.size(r.bytes + 100_000_000)), your iPhone has \(Self.size(free)).")
        }
        let kept = folder.appendingPathComponent(r.file + ".resume")
        let task: URLSessionDownloadTask
        if !onMobile, let data = try? Data(contentsOf: kept) { task = session.downloadTask(withResumeData: data) } else {
            var request = URLRequest(url: Self.base.appendingPathComponent(r.file))
            request.allowsCellularAccess = onMobile
            request.allowsExpensiveNetworkAccess = onMobile
            request.allowsConstrainedNetworkAccess = byHand   // Low Data Mode
            task = session.downloadTask(with: request)
        }
        try? FileManager.default.removeItem(at: kept)
        task.taskDescription = (try? JSONEncoder().encode(r)).map { String(decoding: $0, as: UTF8.self) }
        task.countOfBytesClientExpectsToReceive = r.bytes
        if onMobile { mobile.insert(r.id) }
        settings.set(true, forKey: "mapTask")
        busyStates[r.id] = .waiting
        task.resume()
    }

    fileprivate func progress(_ r: MapRegion, _ bytes: Int64) { busyStates[r.id] = bytes > 0 ? .downloading(min(bytes, r.bytes)) : .waiting }

    /// Called before iOS deletes its temporary file, so the move happens here and now.
    fileprivate func arrived(_ r: MapRegion, at url: URL, code: Int) {
        guard [200, 206].contains(code) else { return fail(r, "The map can't be downloaded right now. LifePath tries again later.") }
        do {
            let new = try Self.folder().appendingPathComponent(r.file + ".new")
            try? FileManager.default.removeItem(at: new)
            try FileManager.default.moveItem(at: url, to: new)
        } catch { return fail(r, "The map can't be saved right now. Try again later.") }
        busyStates[r.id] = .checking
        Task { await check(r) }
    }

    fileprivate func ended(_ r: MapRegion, _ error: URLError) {
        let resume = error.downloadTaskResumeData
        if let resume, let folder = try? Self.folder() { try? resume.write(to: folder.appendingPathComponent(r.file + ".resume"), options: .atomic) }
        if error.code == .cancelled { return }   // stopped by hand, or LifePath was swiped away: `go` starts it again
        fail(r, [.cannotWriteToFile, .cannotCreateFile].contains(error.code) ? "Not enough free space for the map."
            : "The download stopped. LifePath goes on with it the next time you open it.")
    }

    private func fail(_ r: MapRegion, _ message: String) {
        busyStates[r.id] = .failed(message)
        mobile.remove(r.id)
        Recorder.shared.log("map", "failed \(r.id): \(message)")
    }

    private func check(_ r: MapRegion) async {
        busyStates[r.id] = .checking
        let failed = await Task.detached(priority: .utility) { (try? Self.install(r)) == nil }.value
        mobile.remove(r.id)
        if failed {
            settings.set(r.file, forKey: "mapBad")   // not again by itself: it would use up data for the same bad file
            return fail(r, "The map arrived damaged.")
        }
        busyStates[r.id] = nil
        installed[r.id] = r.date
        settings.set(!busyStates.isEmpty, forKey: "mapTask")
        Recorder.shared.log("map", "ready \(r.id) \(r.date)")
        // Trips that wait for a map get it now; with LifePath closed they do the next time it opens.
        guard UIApplication.shared.applicationState == .active else { return }
        if ImportService.shared.merging || ImportService.shared.phase == .rebuilding { await SmoothingService.running?.value } else { await SmoothingService.stop() }
        SmoothingService.start()
    }

    // MARK: Files

    /// Not in the phone's backup: a map can always be downloaded again.
    private nonisolated static func folder() throws -> URL {
        let fm = FileManager.default
        var dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Maps", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        return dir
    }

    /// The downloaded maps, the newest one of each region.
    nonisolated static func files() -> [MapFile] {
        guard !DemoData.active, let dir = try? folder(), let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        let all = names.filter { $0.hasSuffix(".sqlite") }.compactMap { try? MapFile(path: dir.appendingPathComponent($0).path) }
        return Dictionary(grouping: all, by: \.region).values.compactMap { $0.max { $0.date < $1.date } }
    }

    private nonisolated static func install(_ r: MapRegion) throws {
        let fm = FileManager.default, dir = try folder()
        let new = dir.appendingPathComponent(r.file + ".new"), final = dir.appendingPathComponent(r.file)
        do {
            guard try fm.attributesOfItem(atPath: new.path)[.size] as? Int64 == r.bytes, try sha256(new) == r.sha256.lowercased() else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let map = try MapFile(path: new.path)
            guard map.region == r.id, map.date == r.date else { throw CocoaError(.fileReadCorruptFile) }
            try map.check()
        } catch {
            try? fm.removeItem(at: new)
            throw error
        }
        try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: new.path)   // read while charging, screen locked
        if fm.fileExists(atPath: final.path) { _ = try fm.replaceItemAt(final, withItemAt: new) } else { try fm.moveItem(at: new, to: final) }
        remove(r.id, except: r.file)
    }

    private nonisolated static func remove(_ id: String, except kept: String?) {
        guard let dir = try? folder(), let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix(id + "-") && name != kept { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
    }

    private nonisolated static func sha256(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let part = try file.read(upToCount: 1 << 20), !part.isEmpty else { return false }
            hash.update(data: part)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    /// For screenshots (`-map downloading`, `ready`, `failed`; otherwise on offer).
    private func sample() {
        let r = MapRegion(id: "nl", name: "Netherlands", date: "2026-12-01", file: "nl-2026-12-01.sqlite", bytes: 142_000_000, sha256: "")
        regions = [r]; near = [r.id]
        switch DemoData.argument("-map") {
        case "downloading": busyStates[r.id] = .downloading(61_000_000)
        case "failed": busyStates[r.id] = .failed("The download stopped. LifePath goes on with it the next time you open it.")
        case "ready": installed[r.id] = r.date
        default: break
        }
    }
}

/// iOS reports on the main queue, also for a download that ended while LifePath was closed.
private final class MapDownloads: NSObject, URLSessionDownloadDelegate {
    /// The region travels with the task, so a download is recognised after LifePath was closed.
    static func region(_ task: URLSessionTask) -> MapRegion? {
        task.taskDescription.flatMap { try? JSONDecoder().decode(MapRegion.self, from: Data($0.utf8)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let r = Self.region(downloadTask) else { return }
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        MainActor.assumeIsolated { MapStore.shared.arrived(r, at: location, code: code) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let step: Int64 = 1_000_000   // the picture changes once a megabyte, not thousands of times
        guard totalBytesWritten / step != (totalBytesWritten - bytesWritten) / step,
              downloadTask.state == .running, let r = Self.region(downloadTask) else { return }   // a stopped one may still report
        MainActor.assumeIsolated { MapStore.shared.progress(r, totalBytesWritten) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error = error as? URLError, let r = Self.region(task) else { return }
        MainActor.assumeIsolated { MapStore.shared.ended(r, error) }
    }
}
