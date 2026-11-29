import Foundation

/// A saved copy of every entry's parsed details, so launching doesn't re-read thousands of files.
/// A file is re-read only when its size or modification time changed. It lives in Caches, outside the
/// journal folder, and is rebuilt from the files whenever it is missing or out of date.
public struct EntryCache: Codable, Sendable {
    static let currentVersion = 2

    public struct Cached: Codable, Sendable {
        public var size: Int64
        public var modified: TimeInterval
        public var entry: Entry
    }

    public var version = EntryCache.currentVersion
    public var files: [String: Cached] = [:]

    public init() {}

    /// `…/Caches/PageOne/<key>/` for a journal folder.
    public static func directory(for root: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let key = String(EntryCodec.stableID(for: root.standardizedFileURL.path).dropFirst(5))
        return caches.appending(path: "PageOne/\(key)", directoryHint: .isDirectory)
    }

    public static func fileURL(for root: URL) -> URL {
        directory(for: root).appending(path: "entries.cache", directoryHint: .notDirectory)
    }

    public static func load(for root: URL) -> EntryCache? {
        guard let data = try? Data(contentsOf: fileURL(for: root), options: .mappedIfSafe),
              let cache = try? PropertyListDecoder().decode(EntryCache.self, from: data),
              cache.version == currentVersion else { return nil }
        return cache
    }

    public func save(for root: URL) {
        let url = Self.fileURL(for: root)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        if let data = try? encoder.encode(self) { try? data.write(to: url, options: .atomic) }
    }

    /// The cached entries as they were last seen, newest first. Used to show something right away at launch.
    public var entries: [Entry] {
        files.values.map(\.entry).sorted { $0.date > $1.date }
    }
}

public enum ScanError: LocalizedError {
    case missing(URL)
    case unreadable(URL, String)

    public var errorDescription: String? {
        switch self {
        case .missing(let url): return "The journal folder \u{201C}\(url.lastPathComponent)\u{201D} can't be found. It may have been moved or renamed."
        case .unreadable(let url, _): return "Page One doesn't have permission to open \u{201C}\(url.lastPathComponent)\u{201D}."
        }
    }
}

/// What a pass over the journal folder found.
public struct JournalScan: Sendable {
    public var entries: [Entry] = []
    /// Top-level journal folders, including empty ones.
    public var journals: [String] = []
    /// Entry files that iCloud has not downloaded to this device yet (real paths, not the `.icloud` placeholders).
    public var entriesToDownload: [URL] = []
    /// Media files that iCloud has not downloaded yet.
    public var attachmentsToDownload: [URL] = []
    /// Relative paths of entry files with unresolved iCloud conflict versions.
    public var unresolvedConflicts: [String] = []
    /// The cache to save for next time.
    public var cache = EntryCache()
    /// How many files were read this time (the rest came from the cache).
    public var filesRead = 0

    public init() {}
}

public enum ConflictChoice: Sendable {
    /// Keep the entry as it is and discard the conflict copy.
    case original
    /// Replace the entry with the conflict copy's text and details.
    case copy
}

/// Fills result slots from several threads.
private final class Slots: @unchecked Sendable {
    private var items: [Entry?]
    private let lock = NSLock()

    init(count: Int) { items = Array(repeating: nil, count: count) }

    func set(_ index: Int, _ entry: Entry?) {
        lock.lock(); items[index] = entry; lock.unlock()
    }

    func get(_ index: Int) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        return items[index]
    }
}

extension JournalStore {
    struct Candidate: Sendable {
        let url: URL
        let relativePath: String
        let journal: String
        let size: Int64
        let modified: TimeInterval
        let created: Date?
        /// iCloud has the file but not its contents on this device; reading it would block until it downloads.
        let isDataless: Bool
    }

    /// Reads the whole folder: entries, iCloud placeholders still to download, and conflicts.
    ///
    /// Pass the previous scan's `cache` to skip re-reading unchanged files. Throws if the folder is missing
    /// or can't be opened, so callers can keep showing what they had instead of showing an empty journal.
    ///
    /// Entries that share an `id` (sync tools such as Dropbox or Obsidian Sync make "conflicted copy"
    /// files) are kept apart: the first file stays the entry, the others become conflict copies.
    public func scan(using previous: EntryCache? = nil) throws -> JournalScan {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw ScanError.missing(root) }
        do { _ = try fm.contentsOfDirectory(atPath: root.path) } catch { throw ScanError.unreadable(root, error.localizedDescription) }

        var result = JournalScan()
        let ubiquitous = (try? root.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true
        var keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        if ubiquitous { keys.append(.ubiquitousItemHasUnresolvedConflictsKey); keys.append(.ubiquitousItemDownloadingStatusKey) }
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants]) else {
            throw ScanError.unreadable(root, "The folder couldn't be listed.")
        }
        let rootCount = root.standardizedFileURL.pathComponents.count
        var candidates: [Candidate] = []

        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: Set(keys))
            let components = Array(url.standardizedFileURL.pathComponents.dropFirst(rootCount))

            if values?.isDirectory == true {
                if name.hasPrefix(".") || name == "Templates" {
                    enumerator.skipDescendants()
                } else if name == "attachments" {
                    // Only look for iCloud placeholders; never stat thousands of photos.
                    enumerator.skipDescendants()
                    for item in (try? fm.contentsOfDirectory(atPath: url.path)) ?? [] where item.hasPrefix(".") && item.hasSuffix(".icloud") {
                        result.attachmentsToDownload.append(url.appending(path: String(item.dropFirst().dropLast(".icloud".count))))
                    }
                } else if components.count == 1 {
                    result.journals.append(name)
                }
                continue
            }

            // iCloud placeholder: ".Name.md.icloud" stands for "Name.md".
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                let realName = String(name.dropFirst().dropLast(".icloud".count))
                if realName.lowercased().hasSuffix(".md"), components.count >= 2 {
                    result.entriesToDownload.append(url.deletingLastPathComponent().appending(path: realName, directoryHint: .notDirectory))
                }
                continue
            }
            guard !name.hasPrefix("."), url.pathExtension.lowercased() == "md", components.count >= 2, let journal = components.first else { continue }
            let relativePath = components.joined(separator: "/")
            if values?.ubiquitousItemHasUnresolvedConflicts == true { result.unresolvedConflicts.append(relativePath) }
            candidates.append(Candidate(url: url, relativePath: relativePath, journal: journal,
                                        size: Int64(values?.fileSize ?? 0),
                                        modified: values?.contentModificationDate?.timeIntervalSince1970 ?? 0,
                                        created: values?.creationDate,
                                        isDataless: ubiquitous && values?.ubiquitousItemDownloadingStatus == .notDownloaded))
        }

        // Reuse what we already parsed; read only new and changed files, several at a time.
        let slots = Slots(count: candidates.count)
        var misses: [Int] = []
        for (index, candidate) in candidates.enumerated() {
            if let cached = previous?.files[candidate.relativePath], cached.size == candidate.size, cached.modified == candidate.modified {
                slots.set(index, cached.entry)
            } else if candidate.isDataless {
                // Newer iOS and macOS leave evicted iCloud files in place without a ".icloud" stand-in.
                // Reading one would block on the network, once per file; ask for it and pick it up on a later scan.
                result.entriesToDownload.append(candidate.url)
            } else {
                misses.append(index)
            }
        }
        let missList = misses
        let all = candidates
        DispatchQueue.concurrentPerform(iterations: missList.count) { n in
            let index = missList[n]
            let c = all[index]
            guard let text = try? String(contentsOf: c.url, encoding: .utf8) else { return }
            slots.set(index, EntryCodec.decode(text, relativePath: c.relativePath, journal: c.journal,
                                               fileCreated: c.created, fileModified: Date(timeIntervalSince1970: c.modified)))
        }
        result.filesRead = missList.count

        var entries: [Entry] = []
        entries.reserveCapacity(candidates.count)
        for (index, candidate) in candidates.enumerated() {
            guard let entry = slots.get(index) else { continue }
            entries.append(entry)
            result.cache.files[candidate.relativePath] = EntryCache.Cached(size: candidate.size, modified: candidate.modified, entry: entry)
        }
        result.entries = Self.separateDuplicateIDs(entries)
        result.journals.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return result
    }
}
