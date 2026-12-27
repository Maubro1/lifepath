import Foundation

/// The rules for the files in the backup folder: their names say when they were made, by whom, and when they were deleted, so nothing about
/// them is kept anywhere else and the folder can be moved, copied or shared freely.
public enum Backups {
    public struct Name: Equatable, Sendable {
        public let date: Date, automatic: Bool
        public init(date: Date, automatic: Bool) { self.date = date; self.automatic = automatic }
    }

    private static func format(_ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian); f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd-HHmm"; f.isLenient = false
        return f
    }

    public static func file(_ name: Name, zone: TimeZone = .current) -> String {
        "LifePath-backup-\(format(zone).string(from: name.date))\(name.automatic ? "-auto" : "").lifepath"
    }

    /// nil for any other file, which LifePath then never lists, moves or deletes.
    public static func parse(_ file: String, zone: TimeZone = .current) -> Name? {
        guard file.hasPrefix("LifePath-backup-"), file.hasSuffix(".lifepath") else { return nil }
        var middle = file.dropFirst(16).dropLast(9)
        let automatic = middle.hasSuffix("-auto")
        if automatic { middle = middle.dropLast(5) }
        guard middle.count == 15, let date = format(zone).date(from: String(middle)) else { return nil }
        return Name(date: date, automatic: automatic)
    }

    /// Whether an automatic backup is due: `days` after the last one. A last one in the future means the clock was changed: due too.
    /// An hour early, so a weekly one does not move to a later moment every week.
    public static func due(last: Date?, days: Int, now: Date) -> Bool {
        guard let last else { return true }
        let passed = now.timeIntervalSince(last)
        return passed >= Double(days) * 86_400 - 3600 || passed < -86_400
    }

    /// Of these automatic backups, the ones beyond the newest `keep`; 0 keeps all. Backups made by hand are never among them.
    public static func surplus(_ names: [Name], keep: Int) -> [Name] {
        keep <= 0 ? [] : Array(names.filter(\.automatic).sorted { $0.date > $1.date }.dropFirst(keep))
    }

    // MARK: Trashcan

    /// A deleted file's name in the trashcan: the moment it was deleted, then its own name.
    public static func trashed(_ file: String, at now: Date) -> String { "\(Int(now.timeIntervalSince1970))~\(file)" }

    /// nil for anything LifePath did not put there itself.
    public static func untrash(_ name: String, zone: TimeZone = .current) -> (file: String, deleted: Date)? {
        guard let cut = name.firstIndex(of: "~"), let t = TimeInterval(name[..<cut]) else { return nil }
        let file = String(name[name.index(after: cut)...])
        return parse(file, zone: zone) == nil ? nil : (file, Date(timeIntervalSince1970: t))
    }

    /// Seconds until a deleted file goes for good; nil when it stays until the trashcan is emptied (`days` 0). Never more than the whole
    /// period, also when the clock was changed.
    public static func left(deleted: Date, days: Int, now: Date) -> TimeInterval? {
        days <= 0 ? nil : min(Double(days) * 86_400, max(0, Double(days) * 86_400 - now.timeIntervalSince(deleted)))
    }
}
