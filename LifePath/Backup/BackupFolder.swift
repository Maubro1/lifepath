import Core
import Foundation

/// A backup in the folder, or in its trashcan (then `deleted` says since when).
struct BackupItem: Identifiable, Equatable, Sendable {
    let url: URL, name: Backups.Name, bytes: Int64
    var deleted: Date?
    var id: String { url.lastPathComponent }
}

/// The folder on this iPhone backups live in, which the Files app shows. Everything here reads or writes files, so never on the main thread.
struct BackupFolder: Sendable {
    let url: URL

    static var home: URL {
        let base = DemoData.active ? FileManager.default.temporaryDirectory : URL.documentsDirectory
        return base.appendingPathComponent("Backups", isDirectory: true)
    }

    /// Up to 0.9.69 the owner could pick another folder, such as one in iCloud Drive (kept as a bookmark): what is in there comes home.
    /// If that folder can't be reached now its files stay as they are, and the next time tries again.
    static func current() -> BackupFolder {
        let folder = BackupFolder(url: home), key = "backupFolder"
        if let data = UserDefaults.standard.data(forKey: key) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) {
                let old = BackupFolder(url: url)
                do {
                    try old.open { _ = try $0.checkResourceIsReachable() }
                    // Never onto itself: a moved file is removed where it came from.
                    if url.resolvingSymlinksInPath().path != home.resolvingSymlinksInPath().path { try old.move(to: folder) }
                    UserDefaults.standard.removeObject(forKey: key)
                } catch {}
            }
        }
        return folder
    }

    private var trash: URL { url.appendingPathComponent("Trashcan", isDirectory: true) }

    /// Access to a folder picked earlier lasts only as long as this call.
    func open<T>(_ body: (URL) throws -> T) throws -> T {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try body(url)
    }

    func items() -> (items: [BackupItem], trash: [BackupItem]) {
        var items: [BackupItem] = [], thrown: [BackupItem] = []
        try? open { url in
            for f in Self.files(url) {
                if let name = Backups.parse(f.lastPathComponent) { items.append(BackupItem(url: f, name: name, bytes: Self.bytes(f))) }
            }
            for f in Self.files(trash) {
                guard let t = Backups.untrash(f.lastPathComponent), let name = Backups.parse(t.file) else { continue }
                thrown.append(BackupItem(url: f, name: name, bytes: Self.bytes(f), deleted: t.deleted))
            }
        }
        return (items.sorted { $0.name.date > $1.name.date }, thrown.sorted { $0.deleted! > $1.deleted! })
    }

    static func files(_ dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    }
    static func bytes(_ url: URL) -> Int64 { Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }

    /// Moves a finished file in, whole: it is copied beside its place first, so a cut-off copy never looks like a backup.
    func add(_ file: URL, as name: String) throws {
        let fm = FileManager.default
        try open { url in
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            let part = url.appendingPathComponent(".\(name).part"), place = url.appendingPathComponent(name)
            try? fm.removeItem(at: part)
            defer { try? fm.removeItem(at: part) }
            var problem: (any Error)?, refused: NSError?
            // Coordinated, so another app that reads this folder never sees a file halfway.
            NSFileCoordinator().coordinate(writingItemAt: place, options: .forReplacing, error: &refused) { place in
                do {
                    try fm.copyItem(at: file, to: part)
                    if fm.fileExists(atPath: place.path) { _ = try fm.replaceItemAt(place, withItemAt: part) } else { try fm.moveItem(at: part, to: place) }
                } catch { problem = error }
            }
            if let error = problem ?? refused { throw error }
        }
        try? fm.removeItem(at: file)
    }

    func throwAway(_ items: [BackupItem], now: Date = Date()) throws {
        guard !items.isEmpty else { return }
        try open { _ in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            for i in items { try FileManager.default.moveItem(at: i.url, to: trash.appendingPathComponent(Backups.trashed(i.url.lastPathComponent, at: now))) }
        }
    }

    func putBack(_ item: BackupItem) throws {
        guard let file = Backups.untrash(item.url.lastPathComponent)?.file else { return }
        try open { url in try FileManager.default.moveItem(at: item.url, to: url.appendingPathComponent(file)) }
    }

    func deleteForGood(_ items: [BackupItem]) throws {
        try open { _ in for i in items { try FileManager.default.removeItem(at: i.url) } }
    }

    /// What has been in the trashcan long enough goes for good.
    func emptyOld(days: Int, now: Date = Date()) {
        try? deleteForGood(items().trash.filter { Backups.left(deleted: $0.deleted!, days: days, now: now) == 0 })
    }

    /// Everything LifePath keeps in this folder, moved to another one; a file is only removed here once it is there.
    func move(to other: BackupFolder) throws {
        try open { _ in
            for file in Self.files(url) where Backups.parse(file.lastPathComponent) != nil || AppCopy.isOurs(file.lastPathComponent) {
                try other.add(file, as: file.lastPathComponent)
            }
            for file in Self.files(trash) where Backups.untrash(file.lastPathComponent) != nil {
                try other.open { _ in try FileManager.default.createDirectory(at: other.trash, withIntermediateDirectories: true) }
                let place = other.trash.appendingPathComponent(file.lastPathComponent)
                try? FileManager.default.removeItem(at: place)   // half a copy, from a move that was cut off
                try FileManager.default.copyItem(at: file, to: place)
                try FileManager.default.removeItem(at: file)
            }
        }
    }
}
