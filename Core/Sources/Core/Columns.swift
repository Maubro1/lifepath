import Foundation

/// A column of numbers as small as it packs: whole steps, each as the difference to the row before (or to another column),
/// their bytes in planes, so a compressor sees long runs of the same byte. GPS points become about a tenth of their size.
public enum Columns {
    /// `perUnit` steps in one unit, or nil to keep every value exactly. `against` is another column's steps that these values lie close to.
    /// Returns the packed bytes and this column's own steps, for a next column to lie against.
    public static func pack(_ values: [Double?], perUnit: Double?, against: [Int64]? = nil) -> (data: Data, steps: [Int64]) {
        var steps: [Int64] = [], differences: [UInt64] = [], before: Int64 = 0, largest: UInt64 = 0
        steps.reserveCapacity(values.count); differences.reserveCapacity(values.count)
        for (i, value) in values.enumerated() {
            let near = against?[i] ?? before
            // An empty value costs nothing: no difference.
            let step = value.map { v in perUnit.map { Int64(min(max((v * $0).rounded(), -9e18), 9e18)) } ?? Int64(bitPattern: v.bitPattern) } ?? near
            let d = step &- near, folded = UInt64(bitPattern: (d << 1) ^ (d >> 63))   // small either way: 0, -1, 1, -2, 2 …
            steps.append(step); differences.append(folded)
            before = step; largest = max(largest, folded)
        }
        let planes = (64 - largest.leadingZeroBitCount + 7) / 8, empty = values.contains { $0 == nil }
        var data = Data([empty ? 1 : 0, UInt8(planes)])
        data.reserveCapacity(2 + values.count * (planes + 1))
        if empty { data.append(contentsOf: values.map { $0 == nil ? 1 : 0 }) }
        for p in 0..<planes { data.append(contentsOf: differences.map { UInt8(truncatingIfNeeded: $0 >> UInt64(8 * p)) }) }
        return (data, steps)
    }

    /// The values back, or nil when the bytes are not `count` packed values.
    public static func unpack(_ data: Data, count: Int, perUnit: Double?, against: [Int64]? = nil) -> (values: [Double?], steps: [Int64])? {
        let bytes = [UInt8](data)
        guard count >= 0, bytes.count >= 2, bytes[0] <= 1, bytes[1] <= 8, against.map({ $0.count == count }) ?? true else { return nil }
        let empty = bytes[0] == 1, planes = Int(bytes[1]), start = 2 + (empty ? count : 0)
        guard bytes.count == start + planes * count else { return nil }
        var values: [Double?] = [], steps: [Int64] = [], before: Int64 = 0
        values.reserveCapacity(count); steps.reserveCapacity(count)
        for i in 0..<count {
            var folded: UInt64 = 0
            for p in 0..<planes { folded |= UInt64(bytes[start + p * count + i]) << UInt64(8 * p) }
            let step = (against?[i] ?? before) &+ (Int64(bitPattern: folded >> 1) ^ -Int64(bitPattern: folded & 1))
            steps.append(step); before = step
            values.append(empty && bytes[2 + i] == 1 ? nil : perUnit.map { Double(step) / $0 } ?? Double(bitPattern: UInt64(bitPattern: step)))
        }
        return (values, steps)
    }
}
