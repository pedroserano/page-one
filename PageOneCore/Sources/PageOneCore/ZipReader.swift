import Foundation
import Compression

public enum ZipError: LocalizedError {
    case notAZip
    case corrupt(String)
    case unsupported(String)
    case unsafePath(String)

    public var errorDescription: String? {
        switch self {
        case .notAZip: return "The file is not a zip archive."
        case .corrupt(let detail): return "The zip archive is damaged (\(detail))."
        case .unsupported(let detail): return "The zip archive uses an unsupported feature (\(detail))."
        case .unsafePath(let path): return "The zip archive contains an unsafe path: \(path)"
        }
    }
}

public struct ZipEntry: Sendable, Hashable {
    public let path: String
    public let method: UInt16
    public let flags: UInt16
    public let compressedSize: UInt64
    public let uncompressedSize: UInt64
    public let localHeaderOffset: UInt64

    public var isDirectory: Bool { path.hasSuffix("/") }
}

/// Minimal zip reader (stored + deflate, Zip64) with no third-party dependencies.
/// The archive is memory-mapped, and entries are inflated in chunks straight to disk,
/// so multi-gigabyte Day One exports do not load into memory.
public struct ZipReader {
    let data: Data
    public let entries: [ZipEntry]

    public init(url: URL) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        entries = try Self.readCentralDirectory(data)
    }

    /// Extracts every file into `directory`, skipping macOS resource-fork folders.
    public func extractAll(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for entry in entries where !entry.isDirectory {
            if entry.path.hasPrefix("__MACOSX/") || entry.path.contains("/._") || entry.path.hasPrefix("._") { continue }
            try extract(entry, to: directory.appending(path: try Self.safeRelativePath(entry.path), directoryHint: .notDirectory))
        }
    }

    public func extract(_ entry: ZipEntry, to destination: URL) throws {
        if entry.flags & 0x1 != 0 { throw ZipError.unsupported("encrypted entry \(entry.path)") }
        let header = Int(entry.localHeaderOffset)
        guard header + 30 <= data.count, u32(header) == 0x04034b50 else { throw ZipError.corrupt("local header for \(entry.path)") }
        let start = header + 30 + Int(u16(header + 26)) + Int(u16(header + 28))
        let end = start + Int(entry.compressedSize)
        guard end <= data.count else { throw ZipError.corrupt("data for \(entry.path)") }

        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        switch entry.method {
        case 0:
            var offset = start
            while offset < end {
                let chunkEnd = min(offset + (1 << 20), end)
                try handle.write(contentsOf: data[offset..<chunkEnd])
                offset = chunkEnd
            }
        case 8:
            try inflate(range: start..<end, into: handle)
        default:
            throw ZipError.unsupported("compression method \(entry.method)")
        }
    }

    // MARK: - Inflate

    private func inflate(range: Range<Int>, into handle: FileHandle) throws {
        guard !range.isEmpty else { return }
        let bufferSize = 1 << 16
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZipError.corrupt("could not start decompression")
        }
        defer { compression_stream_destroy(stream) }

        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            stream.pointee.src_ptr = UnsafePointer(base.advanced(by: range.lowerBound))
            stream.pointee.src_size = range.count
            var status: compression_status
            repeat {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = bufferSize
                status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                if status == COMPRESSION_STATUS_ERROR { throw ZipError.corrupt("deflate stream") }
                let produced = bufferSize - stream.pointee.dst_size
                if produced > 0 { try handle.write(contentsOf: Data(bytes: buffer, count: produced)) }
            } while status == COMPRESSION_STATUS_OK
        }
    }

    // MARK: - Central directory

    static func readCentralDirectory(_ data: Data) throws -> [ZipEntry] {
        let reader = ByteReader(data: data)
        let n = data.count
        guard n >= 22 else { throw ZipError.notAZip }
        var eocd = -1
        var i = n - 22
        let lowest = max(0, n - 65_557)
        while i >= lowest {
            if reader.u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }

        var count = UInt64(reader.u16(eocd + 10))
        var offset = UInt64(reader.u32(eocd + 16))
        if (count == 0xFFFF || offset == 0xFFFF_FFFF), eocd >= 20, reader.u32(eocd - 20) == 0x07064b50 {
            let zip64 = Int(reader.u64(eocd - 20 + 8))
            guard zip64 + 56 <= n, reader.u32(zip64) == 0x06064b50 else { throw ZipError.corrupt("zip64 directory") }
            count = reader.u64(zip64 + 32)
            offset = reader.u64(zip64 + 48)
        }

        var entries: [ZipEntry] = []
        entries.reserveCapacity(Int(min(count, 100_000)))
        var p = Int(offset)
        for _ in 0..<count {
            guard p + 46 <= n, reader.u32(p) == 0x02014b50 else { throw ZipError.corrupt("central directory") }
            let flags = reader.u16(p + 8)
            let method = reader.u16(p + 10)
            var compressed = UInt64(reader.u32(p + 20))
            var uncompressed = UInt64(reader.u32(p + 24))
            let nameLength = Int(reader.u16(p + 28))
            let extraLength = Int(reader.u16(p + 30))
            let commentLength = Int(reader.u16(p + 32))
            var local = UInt64(reader.u32(p + 42))
            guard p + 46 + nameLength + extraLength <= n else { throw ZipError.corrupt("central directory entry") }
            let nameBytes = data[(p + 46)..<(p + 46 + nameLength)]
            let name = String(data: nameBytes, encoding: .utf8) ?? String(data: nameBytes, encoding: .isoLatin1) ?? ""

            var e = p + 46 + nameLength
            let extraEnd = e + extraLength
            while e + 4 <= extraEnd {
                let id = reader.u16(e)
                let size = Int(reader.u16(e + 2))
                if id == 0x0001 {
                    var q = e + 4
                    if uncompressed == 0xFFFF_FFFF { uncompressed = reader.u64(q); q += 8 }
                    if compressed == 0xFFFF_FFFF { compressed = reader.u64(q); q += 8 }
                    if local == 0xFFFF_FFFF { local = reader.u64(q) }
                }
                e += 4 + size
            }
            entries.append(ZipEntry(path: name, method: method, flags: flags, compressedSize: compressed,
                                    uncompressedSize: uncompressed, localHeaderOffset: local))
            p = extraEnd + commentLength
        }
        return entries
    }

    static func safeRelativePath(_ path: String) throws -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true)
        guard !normalized.hasPrefix("/"), !parts.contains(".."), !parts.isEmpty else { throw ZipError.unsafePath(path) }
        return parts.joined(separator: "/")
    }

    private func u16(_ o: Int) -> UInt16 { ByteReader(data: data).u16(o) }
    private func u32(_ o: Int) -> UInt32 { ByteReader(data: data).u32(o) }
}

/// Little-endian reads from a Data buffer.
struct ByteReader {
    let data: Data

    func u16(_ offset: Int) -> UInt16 {
        data.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }

    func u32(_ offset: Int) -> UInt32 {
        data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    func u64(_ offset: Int) -> UInt64 {
        data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
    }
}
