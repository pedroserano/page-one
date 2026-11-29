import Foundation

/// A copy of the entry index kept inside the journal folder (`.pageone/index/`), so a device that has never
/// opened the journal can show it at once instead of reading every file.
///
/// It is split into one small file per journal and year, each written in one piece (never edited in place,
/// so a syncing service can't leave a half-written database). It is only ever a hint: every entry is checked
/// against its file's size and modified time before it is trusted, and the whole folder is safe to delete.
public enum SharedIndex {
    static let version = 1
    static let fileExtension = "idx"

    struct Shard: Codable {
        var version: Int
        var key: String
        var files: [String: EntryCache.Cached]
    }

    public static func directory(for root: URL) -> URL {
        root.appending(path: ".pageone", directoryHint: .isDirectory).appending(path: "index", directoryHint: .isDirectory)
    }

    /// `Journal~2024` for `Journal/2024/03/….md`.
    static func shardKey(forPath path: String) -> String {
        let parts = path.split(separator: "/")
        let journal = parts.first.map(String.init) ?? "Journal"
        let year = parts.count > 2 ? String(parts[1]) : "0"
        return (journal + "~" + year).replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
    }

    // MARK: Reading

    /// Every shard merged into one cache, or nil if there is no index here.
    public static func load(from root: URL) -> EntryCache? {
        let dir = directory(for: root)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        let urls = names.filter { $0.hasSuffix("." + fileExtension) }.map { dir.appending(path: $0) }
        guard !urls.isEmpty else { return nil }

        let results = Locked<[Shard]>([])
        DispatchQueue.concurrentPerform(iterations: urls.count) { i in
            let url = urls[i]
            // A shard that is still in iCloud: ask for it, use it next time (never wait on the network here).
            if JournalStore.isDataless(url) { try? FileManager.default.startDownloadingUbiquitousItem(at: url); return }
            guard let packed = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let data = try? (packed as NSData).decompressed(using: .lzfse) as Data,
                  let shard = try? PropertyListDecoder().decode(Shard.self, from: data),
                  shard.version == version else { return }
            results.withLock { $0.append(shard) }
        }
        var cache = EntryCache()
        for shard in results.value {
            for (path, cached) in shard.files {
                // Duplicates (an iCloud conflict copy of a shard): keep whichever was read from the newer file.
                if let existing = cache.files[path], existing.modified >= cached.modified { continue }
                cache.files[path] = cached
            }
        }
        return cache.files.isEmpty ? nil : cache
    }

    // MARK: Writing

    /// Writes the shards whose contents changed since this device last wrote them. Cheap when nothing changed.
    public static func save(_ cache: EntryCache, to root: URL) {
        let dir = directory(for: root)
        var groups: [String: [String: EntryCache.Cached]] = [:]
        for (path, cached) in cache.files { groups[shardKey(forPath: path), default: [:]][path] = cached }

        var written = loadSignatures(for: root)
        var changed = false
        for (key, files) in groups {
            let signature = fingerprint(of: files)
            let url = dir.appending(path: "\(key).\(fileExtension)")
            if written[key] == signature, FileManager.default.fileExists(atPath: url.path) { continue }
            let shard = Shard(version: version, key: key, files: files)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            guard let data = try? encoder.encode(shard), let packed = try? (data as NSData).compressed(using: .lzfse) as Data else { continue }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try packed.write(to: url, options: .atomic)
                written[key] = signature
                changed = true
            } catch { continue }
        }
        // Shards for journals or years whose folders are gone (never because a scan merely didn't see them).
        if let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
            for name in names where name.hasSuffix("." + fileExtension) {
                let key = String(name.dropLast(fileExtension.count + 1))
                guard groups[key] == nil, let split = key.lastIndex(of: "~") else { continue }
                let journal = String(key[..<split]), year = String(key[key.index(after: split)...])
                if !FileManager.default.fileExists(atPath: root.appending(path: journal).appending(path: year).path) {
                    try? FileManager.default.removeItem(at: dir.appending(path: name))
                }
            }
        }
        if changed { saveSignatures(written, for: root) }
    }

    /// An order-independent hash of what a shard says (paths, sizes, modified times).
    static func fingerprint(of files: [String: EntryCache.Cached]) -> UInt64 {
        var total: UInt64 = 0
        for (path, cached) in files {
            var h: UInt64 = 0xcbf29ce484222325
            for byte in path.utf8 { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
            h = (h ^ UInt64(bitPattern: cached.size)) &* 0x100000001b3
            h = (h ^ cached.modified.bitPattern) &* 0x100000001b3
            total = total &+ h
        }
        return total &+ UInt64(files.count)
    }

    // What this device last wrote, so unchanged shards aren't rewritten (and re-synced) on every launch.
    private static func signaturesURL(for root: URL) -> URL {
        EntryCache.directory(for: root).appending(path: "shared-written.json", directoryHint: .notDirectory)
    }

    private static func loadSignatures(for root: URL) -> [String: UInt64] {
        guard let data = try? Data(contentsOf: signaturesURL(for: root)) else { return [:] }
        return (try? JSONDecoder().decode([String: UInt64].self, from: data)) ?? [:]
    }

    private static func saveSignatures(_ signatures: [String: UInt64], for root: URL) {
        let url = signaturesURL(for: root)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(signatures) { try? data.write(to: url, options: .atomic) }
    }
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.lock(); defer { lock.unlock() }; return stored }
    func withLock(_ body: (inout Value) -> Void) { lock.lock(); body(&stored); lock.unlock() }
}
