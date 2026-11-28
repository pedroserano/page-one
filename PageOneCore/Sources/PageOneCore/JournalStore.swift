import Foundation

public enum JournalStoreError: LocalizedError {
    case entryHasNoPath
    case invalidJournalName(String)

    public var errorDescription: String? {
        switch self {
        case .entryHasNoPath: return "The entry has not been saved yet."
        case .invalidJournalName(let name): return "\u{201C}\(name)\u{201D} can't be used as a journal name."
        }
    }
}

/// Reads and writes a journal folder. The folder is the source of truth; nothing else is required.
///
/// Layout:
/// ```
/// <root>/<Journal>/YYYY/MM/YYYY-MM-DD HHmm Title.md
/// <root>/<Journal>/YYYY/MM/attachments/YYYY-MM-DD-HHmm-1.heic
/// <root>/<Journal>/.trash/...
/// <root>/.pageone/          (caches and reports, safe to delete)
/// ```
public struct JournalStore: Sendable {
    public let root: URL

    /// Folder names inside a journal that never hold entries.
    static let ignoredFolders: Set<String> = ["attachments", "Templates"]

    public init(root: URL) {
        self.root = root
    }

    public var metadataDirectory: URL { root.appending(path: ".pageone", directoryHint: .isDirectory) }

    public func url(for relativePath: String) -> URL {
        root.appending(path: relativePath, directoryHint: .notDirectory)
    }

    // MARK: Journals

    public func journals() throws -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        return try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
            .filter { !Self.ignoredFolders.contains($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    @discardableResult
    public func createJournal(named name: String) throws -> String {
        let clean = EntryFileNaming.sanitize(name)
        guard !clean.isEmpty, !Self.ignoredFolders.contains(clean) else { throw JournalStoreError.invalidJournalName(name) }
        try FileManager.default.createDirectory(at: root.appending(path: clean, directoryHint: .isDirectory),
                                                withIntermediateDirectories: true)
        return clean
    }

    // MARK: Loading

    /// Loads every entry in every journal. Files in the root folder itself are ignored.
    public func loadEntries() throws -> [Entry] {
        try scan().entries
    }

    public func loadEntry(atRelativePath path: String) throws -> Entry {
        let url = url(for: path)
        let text = try String(contentsOf: url, encoding: .utf8)
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let journal = path.split(separator: "/").first.map(String.init) ?? ""
        return EntryCodec.decode(text, relativePath: path, journal: journal,
                                 fileCreated: values?.creationDate, fileModified: values?.contentModificationDate)
    }

    // MARK: Saving

    /// A free relative path for a new entry file in its journal's month folder.
    public func plannedRelativePath(for entry: Entry) -> String {
        let dir = "\(entry.journal)/\(EntryFileNaming.monthDirectory(for: entry.date, timeZone: entry.timeZone))"
        let name = EntryFileNaming.fileName(for: entry.date, timeZone: entry.timeZone, title: entry.title)
        return uniquePath(directory: dir, fileName: name)
    }

    /// Saves an entry, choosing a path for new entries and moving it when its journal changed.
    /// Returns the entry as saved (with `relativePath` set).
    @discardableResult
    public func save(_ entry: Entry) throws -> Entry {
        var entry = entry
        entry.journal = EntryFileNaming.sanitize(entry.journal).isEmpty ? "Journal" : EntryFileNaming.sanitize(entry.journal)
        if let current = entry.relativePath {
            let currentJournal = current.split(separator: "/").first.map(String.init)
            if currentJournal != entry.journal {
                let newPath = plannedRelativePath(for: entry)
                try moveAttachments(of: entry, from: current, to: newPath)
                try write(entry, to: newPath)
                try? FileManager.default.removeItem(at: url(for: current))
                entry.relativePath = newPath
                entry.hasFrontMatter = true
                return entry
            }
            // A new entry is created before it has words; give its file the title once it has one.
            if Self.isUntitledFileName(current), !entry.title.isEmpty {
                let newPath = plannedRelativePath(for: entry)
                try moveAttachments(of: entry, from: current, to: newPath)
                try write(entry, to: newPath)
                try? FileManager.default.removeItem(at: url(for: current))
                entry.relativePath = newPath
                entry.hasFrontMatter = true
                return entry
            }
        } else {
            entry.relativePath = plannedRelativePath(for: entry)
        }
        try write(entry, to: entry.relativePath!)
        entry.hasFrontMatter = true
        return entry
    }

    /// True for `YYYY-MM-DD HHmm.md` (or `… 2.md`): a file named before its entry had a title.
    static func isUntitledFileName(_ relativePath: String) -> Bool {
        let name = ((relativePath as NSString).lastPathComponent as NSString).deletingPathExtension
        return name.range(of: #"^\d{4}-\d{2}-\d{2} \d{4}( \d+)?$"#, options: .regularExpression) != nil
    }

    /// Writes an entry to an exact relative path, through file coordination.
    public func write(_ entry: Entry, to relativePath: String) throws {
        try coordinatedWrite(Data(EntryCodec.encode(entry).utf8), to: url(for: relativePath))
    }

    // MARK: Attachments

    /// Copies a media file next to the entry and returns the link path to use in Markdown.
    public func addAttachment(copying source: URL, to entryRelativePath: String,
                              date: Date, timeZone: TimeZone, ext: String? = nil) throws -> String {
        let (dest, link) = nextAttachmentURL(for: entryRelativePath, date: date, timeZone: timeZone,
                                             ext: ext ?? source.pathExtension)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: dest)
        return link
    }

    /// Writes media data next to the entry and returns the link path to use in Markdown.
    public func addAttachment(data: Data, to entryRelativePath: String,
                              date: Date, timeZone: TimeZone, ext: String) throws -> String {
        let (dest, link) = nextAttachmentURL(for: entryRelativePath, date: date, timeZone: timeZone, ext: ext)
        try coordinatedWrite(data, to: dest)
        return link
    }

    /// Absolute URL of an attachment link such as `attachments/2024-03-14-0812-1.heic`.
    public func attachmentURL(_ link: String, forEntryAt entryRelativePath: String) -> URL {
        url(for: entryRelativePath).deletingLastPathComponent().appending(path: link, directoryHint: .notDirectory)
    }

    func nextAttachmentURL(for entryRelativePath: String, date: Date, timeZone: TimeZone, ext: String) -> (URL, String) {
        let folder = url(for: entryRelativePath).deletingLastPathComponent().appending(path: "attachments", directoryHint: .isDirectory)
        var index = 1
        while true {
            let name = EntryFileNaming.attachmentName(for: date, timeZone: timeZone, index: index, ext: ext)
            let candidate = folder.appending(path: name, directoryHint: .notDirectory)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return (candidate, "attachments/\(name)")
            }
            index += 1
        }
    }

    func moveAttachments(of entry: Entry, from oldPath: String, to newPath: String) throws {
        let fm = FileManager.default
        for link in entry.attachmentPaths {
            let source = attachmentURL(link, forEntryAt: oldPath)
            let dest = attachmentURL(link, forEntryAt: newPath)
            guard fm.fileExists(atPath: source.path), source != dest else { continue }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: dest.path) { try fm.moveItem(at: source, to: dest) }
        }
    }

    // MARK: Deleting

    /// Moves the entry and the attachments it links to into `<Journal>/.trash/`.
    /// Conflict copies share media with their original, so pass `includingAttachments: false` for them.
    public func trash(_ entry: Entry, includingAttachments: Bool = true) throws {
        guard let path = entry.relativePath else { throw JournalStoreError.entryHasNoPath }
        let fm = FileManager.default
        let trashDir = root.appending(path: "\(entry.journal)/.trash", directoryHint: .isDirectory)
        try fm.createDirectory(at: trashDir.appending(path: "attachments", directoryHint: .isDirectory),
                               withIntermediateDirectories: true)
        for link in entry.attachmentPaths where includingAttachments {
            let source = attachmentURL(link, forEntryAt: path)
            guard fm.fileExists(atPath: source.path) else { continue }
            let dest = trashDir.appending(path: link, directoryHint: .notDirectory)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: source, to: dest)
            // The trash is emptied 30 days after this date.
            try? fm.setAttributes([.modificationDate: Date.now], ofItemAtPath: dest.path)
        }
        let dest = trashDir.appending(path: (path as NSString).lastPathComponent, directoryHint: .notDirectory)
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: url(for: path), to: dest)
        try? fm.setAttributes([.modificationDate: Date.now], ofItemAtPath: dest.path)
    }

    // MARK: Helpers

    func uniquePath(directory: String, fileName: String) -> String {
        let fm = FileManager.default
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var candidate = "\(directory)/\(fileName)"
        var n = 2
        while fm.fileExists(atPath: url(for: candidate).path) {
            candidate = "\(directory)/\(base) \(n).\(ext)"
            n += 1
        }
        return candidate
    }

    func coordinatedWrite(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do { try data.write(to: target, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
    }

    /// Writes a Markdown report into `.pageone/` and returns its URL.
    @discardableResult
    public func writeReport(named name: String, contents: String) throws -> URL {
        let url = metadataDirectory.appending(path: name, directoryHint: .notDirectory)
        try coordinatedWrite(Data(contents.utf8), to: url)
        return url
    }
}
