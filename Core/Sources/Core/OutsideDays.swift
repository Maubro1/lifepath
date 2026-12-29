import Foundation

/// The days of Time outside, worked out once: which hours you were out, and weeks and months for when days get too thin to draw.
public struct OutsideDays: Sendable {
    public struct Group: Sendable {
        public var days: Range<Int>
        public var quarters: [Double?]            // per quarter of an hour: on which share of its days you were out, nil: nothing recorded
        public var sun: ClosedRange<Double>?
        public var full: Int                      // days recorded nearly whole
        public var usual: Double?                 // hours outside on the middle one of those
        public var most: Double                   // the share that gets the full colour
    }

    public struct Facts: Sendable, Equatable {
        public var hours: [(out: Int, of: Int)]   // per hour of the clock: days outside, of days recorded then
        public var peak: Range<Int>?              // the usual hours, three at most
        public var usual: Double?
        public var daylight: Double?              // share
        public var full: Int
        public func share(_ h: Int) -> Double { hours[h].of > 0 ? Double(hours[h].out) / Double(hours[h].of) : 0 }
        public static func == (a: Facts, b: Facts) -> Bool { a.hours.map(\.out) == b.hours.map(\.out) && a.hours.map(\.of) == b.hours.map(\.of) && a.usual == b.usual && a.peak == b.peak && a.daylight == b.daylight }
    }

    static let whole = 20.0   // hours recorded that make a day count
    public let days: [OutsideDay]
    public let weeks, months: [Group]
    private let out: [[Bool?]]    // per day and hour; nil: under half an hour recorded
    private let full: [Bool]

    /// Nearly whole days so far; from a week on the usual hours mean something.
    public var ready: Bool { full.lazy.filter { $0 }.count >= 7 }

    public init(_ days: [OutsideDay], firstWeekday: Int = 2) {
        self.days = days
        func overlap(_ r: [ClosedRange<Double>], _ a: Double, _ b: Double) -> Double { r.reduce(0) { $0 + max(0, min($1.upperBound, b) - max($1.lowerBound, a)) } }
        out = days.map { d -> [Bool?] in
            let walks = d.light + d.dark
            return (0..<24).map { h -> Bool? in
                let a = Double(h), b = a + 1
                guard overlap(d.recorded, a, b) >= 0.5 else { return nil }
                return overlap(walks, a, b) >= 1.0 / 30
            }
        }
        let full = days.map { overlap($0.recorded, 0, 24) >= Self.whole }
        self.full = full
        var week: [Int] = [], month: [Int] = []
        for d in days {
            var c = Calendar(identifier: .gregorian); c.timeZone = d.day.zone; c.firstWeekday = firstWeekday
            let n = c.dateComponents([.year, .month, .weekday], from: d.day.start.addingTimeInterval(43_200))
            // A new week starts on its first day; numbering them would break at new year.
            week.append((week.last ?? 0) + (n.weekday == firstWeekday && !week.isEmpty ? 1 : 0))
            month.append(n.year! * 12 + n.month!)
        }
        func groups(_ key: [Int]) -> [Group] {
            var out: [Group] = [], a = 0
            while a < days.count {
                var b = a + 1
                while b < days.count, key[b] == key[a] { b += 1 }
                var seen = [Double](repeating: 0, count: 96), hit = seen
                for d in days[a..<b] {
                    for r in d.recorded {
                        let from = Int((r.lowerBound * 4).rounded(.up)), to = min(96, Int((r.upperBound * 4).rounded(.up)))
                        if from < to { for q in from..<to { seen[q] += 1 } }
                    }
                    var quarters = Set<Int>()
                    for r in d.light + d.dark {
                        let from = Int(r.lowerBound * 4), to = min(96, Int((r.upperBound * 4).rounded(.up)))
                        if from < to { quarters.formUnion(from..<to) }
                    }
                    for q in quarters { hit[q] += 1 }
                }
                func share(_ q: Int) -> Double { (0..<96).contains(q) && seen[q] > 0 ? min(1, hit[q] / seen[q]) : 0 }
                let smooth = (0..<96).map { q -> Double? in seen[q] > 0 ? (share(q - 1) + 2 * share(q) + share(q + 1)) / 4 : nil }
                let suns = days[a..<b].compactMap(\.sun), n = Double(max(suns.count, 1))
                let low = suns.reduce(0) { $0 + $1.lowerBound } / n, high = suns.reduce(0) { $0 + $1.upperBound } / n
                let whole = (a..<b).filter { full[$0] }
                out.append(Group(days: a..<b, quarters: smooth, sun: suns.isEmpty ? nil : low...max(low, high), full: whole.count, usual: Self.middle(whole.map { days[$0].outside }), most: 1))
                a = b
            }
            // Against the busiest quarters of all of them, so one odd one doesn't fade the rest.
            let all = out.filter { $0.full >= 4 }.flatMap { $0.quarters.compactMap { $0 } }.filter { $0 > 0 }.sorted()
            let most = all.isEmpty ? 1 : max(0.02, all[min(all.count - 1, all.count * 97 / 100)])
            for i in out.indices { out[i].most = most }
            return out
        }
        weeks = groups(week); months = groups(month)
    }

    /// What the days in view say.
    public func facts(_ range: Range<Int>) -> Facts {
        let range = range.clamped(to: days.indices)
        var hours = [(out: Int, of: Int)](repeating: (0, 0), count: 24), usual: [Double] = [], light = 0.0, all = 0.0
        for i in range {
            for h in 0..<24 { if let o = out[i][h] { hours[h].of += 1; if o { hours[h].out += 1 } } }
            if full[i] { usual.append(days[i].outside) }
            all += days[i].outside; light += days[i].light.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        }
        var f = Facts(hours: hours, peak: nil, usual: usual.count >= 5 ? Self.middle(usual) : nil, daylight: all >= 1 ? light / all : nil, full: usual.count)
        if let top = (0..<24).max(by: { f.share($0) < f.share($1) }), usual.count >= 7, hours[top].out >= 3 {
            var a = top, b = top + 1
            let near = 0.9 * f.share(top)
            while b - a < 3 {
                if b < 24, f.share(b) >= near { b += 1 } else if a > 0, f.share(a - 1) >= near { a -= 1 } else { break }
            }
            f.peak = a..<b
        }
        return f
    }

    /// Was that hour spent outside on that day, in part?
    public func wasOut(_ day: Int, _ hour: Int) -> Bool { days.indices.contains(day) && out[day][hour] == true }
    public func isFull(_ day: Int) -> Bool { full[day] }

    static func middle(_ x: [Double]) -> Double? {
        guard !x.isEmpty else { return nil }
        let s = x.sorted(), i = s.count / 2
        return s.count % 2 == 1 ? s[i] : (s[i - 1] + s[i]) / 2
    }
}
