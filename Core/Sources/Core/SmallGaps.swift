/// Fills gaps between lines that are too small to be worth seeing: slits, dots and the thin tip where two lines part (owner, 25 Dec).
public enum SmallGaps {
    /// Works on a mask of the lines (0 empty, 255 line), in place. Every gap that a disc of `radius` pixels cannot enter is filled
    /// (a morphological closing), and so is every hole that fits in a square of 4.5 x `radius`. Wider gaps and the outside of the lines stay
    /// as they are. What a pixel becomes depends only on what lies within 5 x `radius`, so neighbouring tiles agree. `radius` is at most 10 pixels.
    public static func fill(_ mask: UnsafeMutablePointer<UInt8>, width w: Int, height h: Int, radius: Double) {
        let reach = UInt8(min(10, radius) * 5), n = w * h   // distances in fifths of a pixel: 5 straight, 7 diagonal
        guard radius >= 1, w > 8, h > 8 else { return }
        let toLine = UnsafeMutablePointer<UInt8>.allocate(capacity: n), toOpen = UnsafeMutablePointer<UInt8>.allocate(capacity: n)
        defer { toLine.deallocate(); toOpen.deallocate() }
        for i in 0..<n { toLine[i] = mask[i] >= 128 ? 0 : 255 }
        spread(toLine, w, h)
        for i in 0..<n { toOpen[i] = toLine[i] > reach ? 0 : 255 }
        spread(toOpen, w, h)
        // Two kinds of pixel, so the soft edge of a slanted line, whose steps are no gaps, stays as it is: around one that lies two pixels
        // from any line, and one in a hairline slit, with full line within four pixels on opposite sides.
        var full: [Int] = []
        for y in 4..<(h - 4) {
            for i in (y * w + 4)..<(y * w + w - 4) where mask[i] != 255 && toOpen[i] > reach {
                if toLine[i] >= 10 {
                    for dy in -2...2 { for j in (i + dy * w - 2)...(i + dy * w + 2) where toOpen[j] > reach { full.append(j) } }
                } else if [1, w, w + 1, w - 1].contains(where: { s in (1...4).contains { mask[i + $0 * s] == 255 } && (1...4).contains { mask[i - $0 * s] == 255 } }) {
                    full.append(i)
                }
            }
        }
        for i in full { mask[i] = 255 }
        holes(mask, w, h, most: Int(4.5 * min(10, radius)))
    }

    /// Cuts `by` pixels off every edge of a mask, in place (at most 45).
    public static func inset(_ mask: UnsafeMutablePointer<UInt8>, width w: Int, height h: Int, by: Double) {
        guard w > 8, h > 8 else { return }
        let depth = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h)
        defer { depth.deallocate() }
        for i in 0..<(w * h) { depth[i] = mask[i] >= 128 ? 255 : 0 }
        spread(depth, w, h)
        for i in 0..<(w * h) { mask[i] = UInt8(255 * max(0, min(1, Double(depth[i]) / 5 - by))) }
    }

    /// Shrinks a mask `times` in both directions, in place: every new pixel is the average of the old ones it covers, so edges stay soft.
    public static func shrink(_ mask: UnsafeMutablePointer<UInt8>, width w: Int, height h: Int, by times: Int) {
        guard times > 1 else { return }
        let across = w / times, all = times * times
        for y in 0..<(h / times) {
            for x in 0..<across {
                var sum = all / 2
                for row in 0..<times { for i in 0..<times { sum += Int(mask[(y * times + row) * w + x * times + i]) } }
                mask[y * across + x] = UInt8(sum / all)   // never past what is still to be read
            }
        }
    }

    /// Fills holes at most `most` pixels wide and high. Each is found from the first pixel of its top row, which has line above and to the left.
    static func holes(_ mask: UnsafeMutablePointer<UInt8>, _ w: Int, _ h: Int, most: Int) {
        for y in 1..<(h - 1) {
            for start in (y * w + 1)..<(y * w + w - 1) where mask[start] < 128 && mask[start - 1] >= 128 && mask[start - w] >= 128 {
                var hole = [start], seen: Set<Int> = [start], x0 = start % w, x1 = x0, at = 0, small = true
                while small, at < hole.count {
                    let i = hole[at], x = i % w, row = i / w
                    at += 1; x0 = min(x0, x); x1 = max(x1, x)
                    small = row >= y && row - y < most && x1 - x0 < most && row < h - 1 && x > 0 && x < w - 1
                    if small { for j in [i - 1, i + 1, i - w, i + w] where mask[j] < 128 && seen.insert(j).inserted { hole.append(j) } }
                }
                guard small else { continue }
                for i in hole { for dy in -1...1 { for j in (i + dy * w - 1)...(i + dy * w + 1) { mask[j] = 255 } } }   // with its soft edge
            }
        }
    }

    /// Distance to the nearest 0, two passes over the image, at most 250. The outermost pixels are only read.
    static func spread(_ d: UnsafeMutablePointer<UInt8>, _ w: Int, _ h: Int) {
        func pass(_ i: Int, _ row: Int, _ side: Int) {
            let v = d[i]
            if v == 0 { return }
            let straight = min(d[i - side], d[i - row]), slanted = min(d[i - row - side], d[i - row + side])
            d[i] = min(v, min(min(straight, 245) + 5, min(slanted, 243) + 7))
        }
        for y in 1..<(h - 1) { for x in 1..<(w - 1) { pass(y * w + x, w, 1) } }
        for y in (1..<(h - 1)).reversed() { for x in (1..<(w - 1)).reversed() { pass(y * w + x, -w, -1) } }
    }
}
