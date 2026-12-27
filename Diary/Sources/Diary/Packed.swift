import Compression
import Foundation

/// A backup file packed as small as iOS can, as a stream, so a diary of many years never has to fit in memory.
enum Packed {
    // Then the unpacked size in 8 bytes, then the packed diary: LZMA since 0.9.66, deflate from 0.9.57 to 0.9.65.
    private static let mark = Data("LifePat2".utf8), older = Data("LifePath".utf8)

    static func pack(_ from: URL, to: URL) throws {
        let source = try FileHandle(forReadingFrom: from)
        defer { try? source.close() }
        let size = try source.seekToEnd()
        try source.seek(toOffset: 0)
        try write(to) { target in
            try target.write(contentsOf: mark + withUnsafeBytes(of: size.littleEndian) { Data($0) })
            try stream(.compress, .lzma, source, target)
        }
    }

    /// Unpacks the file in place. One that isn't packed, like every backup up to 0.9.56, stays as it is; a cut-off one throws.
    static func unpack(_ url: URL) throws {
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        guard let head = try source.read(upToCount: 16), head.count == 16, [mark, older].contains(head.prefix(8)) else { return }
        let size = head.suffix(8).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let whole = url.appendingPathExtension("unpacked")
        defer { try? FileManager.default.removeItem(at: whole) }
        try write(whole) { target in
            try stream(.decompress, head.prefix(8) == mark ? .lzma : .zlib, source, target)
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

    private static func stream(_ operation: FilterOperation, _ algorithm: Algorithm, _ source: FileHandle, _ target: FileHandle) throws {
        let filter = try OutputFilter(operation, using: algorithm) { if let d = $0 { try target.write(contentsOf: d) } }
        while try autoreleasepool(invoking: {
            guard let d = try source.read(upToCount: 1 << 20), !d.isEmpty else { return false }
            try filter.write(d)
            return true
        }) {}
        try filter.finalize()
    }
}
