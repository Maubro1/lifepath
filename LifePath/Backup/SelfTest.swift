import Core
import Diary
import Foundation

/// Probe only: everything a backup goes through, for real, on the demo diary in the simulator.
@MainActor enum SelfTest {
    static func run() async {
        var out: [String] = []
        func say(_ name: String, _ ok: Bool, _ more: String = "") { out.append("\(ok ? "ok  " : "FAIL") \(name) \(more)") }
        let s = BackupStore.shared, fm = FileManager.default, tmp = fm.temporaryDirectory
        let result = URL.documentsDirectory.appendingPathComponent("selftest.txt")
        do {
            await s.refresh()
            let n = s.items.count, t = s.trash.count
            say("list", n == 4 && t == 2, "\(n) and \(t)")
            let clock = ContinuousClock.now
            try await s.save()
            say("save", s.items.count == n + 1 && s.items[0].bytes > 1000, "\(s.items[0].bytes) bytes in \(ContinuousClock.now - clock)")
            let made = s.items[0], copy = tmp.appendingPathComponent("check.lifepath")
            try? fm.removeItem(at: copy)
            try fm.copyItem(at: made.url, to: copy)
            let old = Recorder.shared.readDiary!, new = try Diary(path: tmp.appendingPathComponent("new-\(UUID().uuidString).sqlite").path)
            let sum = try Diary.backupSummary(at: copy.path), merged = try new.merge(backupAt: copy.path)
            let far = Date.distantPast, end = Date.distantFuture
            let a = try old.points(from: far, to: end), b = try new.points(from: far, to: end)
            say("restore points", sum.points == a.count && a.count == b.count && merged.fresh, "\(a.count) \(b.count)")
            say("restore positions", zip(a, b).allSatisfy { $0.t == $1.t && abs($0.lat - $1.lat) < 1e-7 && abs($0.lon - $1.lon) < 1e-7 && $0.kind == $1.kind })
            let x = try old.tripLines(from: far, to: end), y = try new.tripLines(from: far, to: end)
            say("restore lines", x.count == y.count && zip(x, y).allSatisfy { $0.coords.map(\.lat) == $1.coords.map(\.lat) && $0.coords.map(\.lon) == $1.coords.map(\.lon) }, "\(x.count)")
            await s.throwAway(made)
            say("delete", s.items.count == n && s.trash.count == t + 1 && !s.items.contains(made))
            if let gone = s.trash.first(where: { $0.name == made.name }) { await s.putBack(gone) }
            say("put back", s.items.first?.name == made.name && s.trash.count == t && s.problem == nil)
            UserDefaults.standard.set(2, forKey: "autoBackupKeep")
            try await Task.sleep(for: .seconds(61))   // another minute, another name
            try await s.save(automatic: true)
            say("keep the last 2", s.items.filter(\.name.automatic).count == 2 && s.items.contains { !$0.name.automatic }, "\(s.items.count) left, \(s.trash.count) in the trashcan")
            let count = s.items.count, thrown = s.trash.count, own = tmp.appendingPathComponent("Own folder")
            try? fm.removeItem(at: own)
            try fm.createDirectory(at: own, withIntermediateDirectories: true)
            await s.choose(own)
            say("another folder", s.folder.kind == .own && s.items.count == count && s.trash.count == thrown && s.problem == nil, "\(s.folder.name) \(s.items.count) \(s.problem ?? "")")
            say("old folder is empty", BackupFolder.files(BackupFolder.home).filter { Backups.parse($0.lastPathComponent) != nil }.isEmpty)
            do {
                try AppCopy.remove(from: s.folder)   // the made-up ones
                try await AppCopy.update(in: s.folder)
                await s.refresh()
                let files = BackupFolder.files(own).filter { AppCopy.isOurs($0.lastPathComponent) }
                say("app and source code", files.count == 2 && s.appVersion == AppCopy.version, files.map { "\($0.lastPathComponent) \(BackupFolder.bytes($0))" }.joined(separator: ", "))
                try AppCopy.remove(from: s.folder)
                say("app files gone", BackupFolder.files(own).filter { AppCopy.isOurs($0.lastPathComponent) }.isEmpty)
            } catch { say("app and source code", false, "\(error)") }
            try fm.removeItem(at: own)
            await s.refresh()
            say("folder lost", s.folder.lost && s.folder.kind == .app && s.problem != nil, s.problem ?? "")
            try await s.save()
            say("saved all the same", !s.items.isEmpty)
            if let i = s.items.first { await s.throwAway(i) }
            await s.emptyTrash()
            say("empty the trashcan", s.trash.isEmpty)
        } catch { say("stopped", false, "\(error)") }
        for key in ["backupFolder", "autoBackupKeep"] { UserDefaults.standard.removeObject(forKey: key) }
        try? (out.joined(separator: "\n") + "\ndone\n").write(to: result, atomically: true, encoding: .utf8)
    }
}
