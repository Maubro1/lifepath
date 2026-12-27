import Compression
import Foundation

/// A backup packed to about half its size, as a stream, so a diary of many years never has to fit in memory.
enum Packed {
    private static let mark = Data("LifePath".utf8)   // then the unpacked size in 8 bytes, then raw deflate

    static func pack(_ from: URL, to: URL) throws {
        let source = try FileHandle(forReadingFrom: from)
        defer { try? source.close() }
        let size = try source.seekToEnd()
        try source.seek(toOffset: 0)
        try write(to) { target in
            try target.write(contentsOf: mark + withUnsafeBytes(of: size.littleEndian) { Data($0) })
            try stream(.compress, source, target)
        }
    }

    /// Unpacks the file in place. One that isn't packed, like every backup up to 0.9.56, stays as it is; a cut-off one throws.
    static func unpack(_ url: URL) throws {
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        guard let head = try source.read(upToCount: 16), head.count == 16, head.prefix(8) == mark else { return }
        let size = head.suffix(8).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let whole = url.appendingPathExtension("unpacked")
        defer { try? FileManager.default.removeItem(at: whole) }
        try write(whole) { target in
            try stream(.decompress, source, target)
            guard try target.offset() == size else { throw CocoaError(.fileReadCorruptFile) }
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: whole)
    }

    private static func write(_ url: URL, _ body: (FileHandle) throws -> Void) throws {
        try Data().write(to: url)
        let target = try FileHandle(forWritingTo: url)
        defer { try? target.close() }
        try body(target)
    }

    private static func stream(_ operation: FilterOperation, _ source: FileHandle, _ target: FileHandle) throws {
        let filter = try OutputFilter(operation, using: .zlib) { if let d = $0 { try target.write(contentsOf: d) } }
        while try autoreleasepool(invoking: {
            guard let d = try source.read(upToCount: 1 << 20), !d.isEmpty else { return false }
            try filter.write(d)
            return true
        }) {}
        try filter.finalize()
    }
}
