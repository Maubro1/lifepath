import Core
import Foundation
import Observation
import UIKit

/// Makes backups, by hand and by itself, and keeps the folder they are in. The files are the truth: what the screens show is read from them.
@MainActor @Observable final class BackupStore {
    static let shared = BackupStore()

    private(set) var items: [BackupItem] = []
    private(set) var trash: [BackupItem] = []
    private(set) var folder = BackupFolder(url: BackupFolder.home, kind: .app)
    private(set) var appVersion: String?   // of the installer and source code in the folder
    private(set) var saving = false
    private(set) var moving = false
    private(set) var fetchingApp = false
    var problem: String?

    private static let lost = "Your folder can't be reached, so new backups are kept on this iPhone. Choose the folder again."
    @ObservationIgnored private let settings = UserDefaults.standard
    // The same keys and standards as the switches in `BackupsScreen` and `SettingsView`.
    private var automatic: Bool { settings.object(forKey: "autoBackup") as? Bool ?? true }
    private var everyDays: Int { settings.object(forKey: "autoBackupDays") as? Int ?? 7 }
    private var keep: Int { settings.object(forKey: "autoBackupKeep") as? Int ?? 8 }
    private var trashDays: Int { settings.object(forKey: "trashDays") as? Int ?? 1 }
    private var keepsApp: Bool { settings.object(forKey: "backupApp") as? Bool ?? true }

    private init() { if DemoData.active { sample() } }

    /// Reads the folder again, after what was in the trashcan long enough is gone.
    func refresh() async {
        let days = trashDays
        let (folder, found, app) = await Task.detached(priority: .userInitiated) {
            let folder = BackupFolder.current()
            folder.emptyOld(days: days)
            return (folder, folder.items(), AppCopy.stored(in: folder))
        }.value
        self.folder = folder
        items = found.items; trash = found.trash; appVersion = app
        if folder.lost { problem = Self.lost }
    }

    /// Makes a backup and puts it in the folder. If the owner's folder can't take it, LifePath's own one does: a backup is never lost for that.
    func save(automatic: Bool = false) async throws {
        guard !saving, !ImportService.shared.merging else { return }
        saving = true
        defer { saving = false }
        // Time to finish when LifePath is closed right after opening it.
        extra = UIApplication.shared.beginBackgroundTask { BackupStore.shared.endExtra() }
        defer { endExtra() }

        let name = Backups.Name(date: Date(), automatic: automatic), keep = keep
        let file = try await Recorder.shared.backup(name)
        let (bytes, fellBack) = try await Task.detached(priority: .utility) {
            defer { try? FileManager.default.removeItem(at: file) }
            let folder = BackupFolder.current(), bytes = BackupFolder.bytes(file)
            var fellBack = folder.lost
            do { try folder.add(file, as: file.lastPathComponent) } catch {
                guard folder.kind != .app else { throw error }
                try BackupFolder(url: BackupFolder.home, kind: .app).add(file, as: file.lastPathComponent)
                fellBack = true
            }
            let all = folder.items().items, surplus = Backups.surplus(all.map(\.name), keep: keep)
            try? folder.throwAway(all.filter { surplus.contains($0.name) })
            return (bytes, fellBack)
        }.value
        settings.set(name.date.timeIntervalSince1970, forKey: "backupSaved")
        settings.set(name.date.timeIntervalSince1970, forKey: "lastBackup"); settings.set(Int(bytes), forKey: "lastBackupSize")
        problem = fellBack ? Self.lost : nil
        Recorder.shared.log("backup", "saved bytes=\(bytes) auto=\(automatic) fell=\(fellBack)")
        await refresh()
        updateApp()
        Task { await DriveStore.shared.upload() }
    }

    @ObservationIgnored private var extra = UIBackgroundTaskIdentifier.invalid
    private func endExtra() {
        guard extra != .invalid else { return }
        UIApplication.shared.endBackgroundTask(extra)
        extra = .invalid
    }

    /// Every time LifePath opens or charges: a backup when it is time for one.
    func saveIfDue() async {
        guard !DemoData.active else { return }
        await refresh()
        let saved = settings.object(forKey: "backupSaved") as? Double
        guard automatic, !saving, Backups.due(last: saved.map(Date.init(timeIntervalSince1970:)), days: everyDays, now: Date()),
              (try? Recorder.shared.readDiary?.lastPoint()) != nil else {
            if !items.isEmpty { updateApp(); await DriveStore.shared.upload() }
            return
        }
        do { try await save(automatic: true) } catch {
            Recorder.shared.log("backup", "failed auto")
            problem = "The automatic backup didn't work: \(error.localizedDescription) LifePath tries again the next time you open it."
        }
    }

    /// The installer and source code of this version, when they are wanted and not there yet, or gone when they are not wanted. Without Wi-Fi the next opening tries again.
    func updateApp() {
        guard !fetchingApp, keepsApp ? appVersion != AppCopy.version : appVersion != nil, !DemoData.active else { return }
        let folder = folder, wanted = keepsApp
        fetchingApp = wanted
        Task {
            do { if wanted { try await AppCopy.update(in: folder) } else { try AppCopy.remove(from: folder) } } catch { Recorder.shared.log("backup", "app copy failed") }
            fetchingApp = false
            await refresh()
        }
    }

    func choose(_ url: URL) async {
        moving = true
        defer { moving = false }
        let old = folder
        let outcome = await Task.detached(priority: .userInitiated) { () -> String? in
            let new: BackupFolder
            do { new = try BackupFolder.choose(url) } catch { return "LifePath can't save in that folder. Your backups stay where they are." }
            guard new.url.standardizedFileURL != old.url.standardizedFileURL else { return nil }
            do { try old.move(to: new) } catch { return "Some backups couldn't be moved. They are still in the old folder." }
            return nil
        }.value
        problem = outcome
        await refresh()
    }

    func throwAway(_ item: BackupItem) async {
        if await change("The backup couldn't be deleted.", { try $0.throwAway([item]) }) { DriveStore.shared.follow(Backups.file(item.name), trashed: true) }
    }
    func putBack(_ item: BackupItem) async {
        if await change("The backup couldn't be put back.", { try $0.putBack(item) }) { DriveStore.shared.follow(Backups.file(item.name), trashed: false) }
    }
    func emptyTrash() async {
        let all = trash
        await change("The trashcan couldn't be emptied.") { try $0.deleteForGood(all) }
    }

    @discardableResult private func change(_ failed: String, _ body: @escaping @Sendable (BackupFolder) throws -> Void) async -> Bool {
        let folder = folder
        let worked = await Task.detached(priority: .userInitiated) { (try? body(folder)) != nil }.value
        problem = worked ? nil : failed
        await refresh()
        // Only what is still there counts as your last backup.
        settings.set(items.first?.name.date.timeIntervalSince1970 ?? 0, forKey: "lastBackup"); settings.set(Int(items.first?.bytes ?? 0), forKey: "lastBackupSize")
        return worked
    }

    /// Screenshots: a folder with made-up backups, through the same code.
    private func sample() {
        let fm = FileManager.default, home = BackupFolder.home, now = Date()
        try? fm.removeItem(at: home)
        try? fm.createDirectory(at: home.appendingPathComponent("Trashcan"), withIntermediateDirectories: true)
        func put(_ name: String, _ bytes: UInt64) {
            let url = home.appendingPathComponent(name)
            fm.createFile(atPath: url.path, contents: nil)
            if let f = try? FileHandle(forWritingTo: url) { try? f.truncate(atOffset: bytes); try? f.close() }
        }
        for (days, auto, bytes) in [(0.1, true, 3_600_000), (7.1, true, 3_400_000), (10.3, false, 3_300_000), (14.1, true, 3_200_000)] as [(Double, Bool, UInt64)] {
            put(Backups.file(Backups.Name(date: now.addingTimeInterval(-days * 86_400), automatic: auto)), bytes)
        }
        for (days, hours) in [(21.1, 1.0), (28.1, 19.0)] {
            let name = Backups.file(Backups.Name(date: now.addingTimeInterval(-days * 86_400), automatic: true))
            put("Trashcan/" + Backups.trashed(name, at: now.addingTimeInterval(-hours * 3600)), 3_000_000)
        }
        put("LifePath \(AppCopy.version).ipa", 4_600_000); put("LifePath \(AppCopy.version) source code.zip", 3_000_000)
    }
}
