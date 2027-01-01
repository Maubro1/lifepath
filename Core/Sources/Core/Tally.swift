/// How far a long job is, over all the runs it takes: a run cut off goes on with the total it began with, not with what is left.
public struct Tally: Equatable, Sendable {
    public let done: Int, total: Int

    /// `stored`: `text` of an earlier run; one of another `job` doesn't count.
    public init(left: Int, job: String, stored: String?) {
        let before = stored.flatMap { $0.hasPrefix(job + " ") ? Int($0.dropFirst(job.count + 1)) : nil } ?? 0
        total = max(left, before); done = total - left
    }
    public func text(_ job: String) -> String { "\(job) \(total)" }
    public func share(_ i: Int) -> Double { total > 0 ? Double(done + i) / Double(total) : 1 }
}
