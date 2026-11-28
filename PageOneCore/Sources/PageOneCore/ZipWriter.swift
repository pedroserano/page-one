import Foundation

/// Writes a zip archive with stored (uncompressed) entries. Photos and videos are already compressed,
/// so storing them costs little and keeps the writer simple. Files over 4 GB are rejected (no Zip64).
public final class ZipWriter {
    private let handle: FileHandle
    private var central = Data()
    private var count = 0
    private var offset: UInt64 = 0

    public init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
    }

    public func add(path: String, data: Data) throws {
        guard data.count < 0xFFFF_FFFF, offset < 0xFFFF_FFFF else { throw ZipError.unsupported("files over 4 GB") }
        let name = Data(path.utf8)
        let crc = CRC32.checksum(data)
        let (time, date) = Self.dosTimestamp(.now)

        var local = Data()
        local.append(le32: 0x04034b50)
        local.append(le16: 20)             // version needed
        local.append(le16: 0x0800)         // UTF-8 names
        local.append(le16: 0)              // stored
        local.append(le16: time)
        local.append(le16: date)
        local.append(le32: crc)
        local.append(le32: UInt32(data.count))
        local.append(le32: UInt32(data.count))
        local.append(le16: UInt16(name.count))
        local.append(le16: 0)
        local.append(name)
        try handle.write(contentsOf: local)
        try handle.write(contentsOf: data)

        central.append(le32: 0x02014b50)
        central.append(le16: 0x031E)       // made by: Unix, 3.0
        central.append(le16: 20)
        central.append(le16: 0x0800)
        central.append(le16: 0)
        central.append(le16: time)
        central.append(le16: date)
        central.append(le32: crc)
        central.append(le32: UInt32(data.count))
        central.append(le32: UInt32(data.count))
        central.append(le16: UInt16(name.count))
        central.append(le16: 0)            // extra
        central.append(le16: 0)            // comment
        central.append(le16: 0)            // disk
        central.append(le16: 0)            // internal attrs
        central.append(le32: 0o100644 << 16)
        central.append(le32: UInt32(offset))
        central.append(name)

        offset += UInt64(local.count + data.count)
        count += 1
    }

    public func add(path: String, file: URL) throws {
        try add(path: path, data: try Data(contentsOf: file, options: .alwaysMapped))
    }

    public func finish() throws {
        var end = Data()
        end.append(le32: 0x06054b50)
        end.append(le16: 0)
        end.append(le16: 0)
        end.append(le16: UInt16(min(count, 0xFFFF)))
        end.append(le16: UInt16(min(count, 0xFFFF)))
        end.append(le32: UInt32(central.count))
        end.append(le32: UInt32(offset))
        end.append(le16: 0)
        try handle.write(contentsOf: central)
        try handle.write(contentsOf: end)
        try handle.close()
    }

    static func dosTimestamp(_ date: Date) -> (UInt16, UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | ((c.second ?? 0) / 2))
        let day = UInt16(max(0, (c.year ?? 1980) - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, day)
    }
}

enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { bytes in
            for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

extension Data {
    mutating func append(le16 value: UInt16) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func append(le32 value: UInt32) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
