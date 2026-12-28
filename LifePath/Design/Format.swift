import Foundation

enum Format {
    static func distance(_ m: Double) -> String {
        Measurement(value: m / 1000, unit: UnitLength.kilometers)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))))
    }

    /// Under a minute but moving still reads "< 1 min", never "0 min" or nothing.
    static func duration(_ s: TimeInterval) -> String {
        if s < 60 { return "< 1 min" }
        return Duration.seconds(Int(s)).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
    }

    /// "15 min", "1 hr 10 min": for places where the short "15m" could be read as metres.
    static func time(_ s: TimeInterval) -> String {
        if s < 60 { return "< 1 min" }
        return Duration.seconds(Int(s)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)).replacing(",", with: "")
    }

    /// 15.25 as "15:15", the way the phone writes times.
    static func clock(_ hours: Double) -> String {
        let m = Int((hours * 60).rounded())
        return (Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: m / 60 % 24, minute: m % 60)) ?? Date()).formatted(date: .omitted, time: .shortened)
    }
    /// The short one beside a chart: "0", "6", "12"; "6 AM" where the phone writes that.
    static func hour(_ h: Int) -> String {
        let t = clock(Double(h % 24))
        return t.hasSuffix("M") || t.contains("\u{202F}") ? t.replacing(":00", with: "") : "\(h):00"
    }
    static func hours(_ h: Int) -> String { "\(clock(Double(h))) to \(clock(Double(h + 1)))" }

    /// "yyyy-MM-dd" keys are Gregorian; the date is that day's start in the current calendar.
    static func date(_ key: String) -> Date? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        var g = Calendar(identifier: .gregorian)
        g.timeZone = Calendar.current.timeZone
        return g.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    /// "Today", "Yesterday", else "Mon 16 Nov".
    static func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}
