import Foundation

/// What a pass over the journal folder found.
public struct JournalScan: Sendable {
    public var entries: [Entry] = []
    /// Entry files that iCloud has not downloaded to this device yet (real paths, not the `.icloud` placeholders).
    public var entriesToDownload: [URL] = []
    /// Media files that iCloud has not downloaded yet.
    public var attachmentsToDownload: [URL] = []
    /// Relative paths of entry files with unresolved iCloud conflict versions.
    public var unresolvedConflicts: [String] = []
}

public enum ConflictChoice: Sendable {
    /// Keep the entry as it is and discard the conflict copy.
    case original
    /// Replace the entry with the conflict copy's text and details.
    case copy
}

extension JournalStore {
    /// Reads the whole folder: entries, iCloud placeholders still to download, and conflicts.
    ///
    /// Entries that share an `id` (sync tools such as Dropbox or Obsidian Sync make "conflicted copy"
    /// files) are kept apart: the first file stays the entry, the others become conflict copies.
    public func scan() throws -> JournalScan {
        let fm = FileManager.default
        var result = JournalScan()
        guard fm.fileExists(atPath: root.path) else { return result }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .creationDateKey, .contentModificationDateKey,
                                         .ubiquitousItemHasUnresolvedConflictsKey]
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                             options: [.skipsPackageDescendants]) else { return result }
        let rootComponents = root.standardizedFileURL.pathComponents.count
        var insideAttachments = Set<String>()

        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: keys)
            let components = Array(url.standardizedFileURL.pathComponents.dropFirst(rootComponents))

            if values?.isDirectory == true {
                if name.hasPrefix(".") || name == "Templates" {
                    enumerator.skipDescendants()
                } else if name == "attachments" {
                    insideAttachments.insert(components.joined(separator: "/"))
                }
                continue
            }

            let parent = components.dropLast().joined(separator: "/")
            let inAttachments = insideAttachments.contains(parent)

            // iCloud placeholder: ".Name.md.icloud" stands for "Name.md".
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                let realName = String(name.dropFirst().dropLast(".icloud".count))
                let realURL = url.deletingLastPathComponent().appending(path: realName, directoryHint: .notDirectory)
                if inAttachments {
                    result.attachmentsToDownload.append(realURL)
                } else if realName.lowercased().hasSuffix(".md"), components.count >= 2 {
                    result.entriesToDownload.append(realURL)
                }
                continue
            }
            guard !name.hasPrefix("."), !inAttachments, url.pathExtension.lowercased() == "md",
                  components.count >= 2, let journal = components.first else { continue }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let relativePath = components.joined(separator: "/")
            if values?.ubiquitousItemHasUnresolvedConflicts == true {
                result.unresolvedConflicts.append(relativePath)
            }
            result.entries.append(EntryCodec.decode(text, relativePath: relativePath, journal: journal,
                                                    fileCreated: values?.creationDate,
                                                    fileModified: values?.contentModificationDate))
        }
        result.entries = Self.separateDuplicateIDs(result.entries)
        return result
    }

    /// When two files claim the same id, keep the most "original-looking" one and mark the rest as
    /// conflict copies with an id of their own, so neither is hidden or overwritten.
    static func separateDuplicateIDs(_ entries: [Entry]) -> [Entry] {
        var byID: [String: [Int]] = [:]
        for (index, entry) in entries.enumerated() { byID[entry.id, default: []].append(index) }
        var result = entries
        for (id, indexes) in byID where indexes.count > 1 {
            let ranked = indexes.sorted { a, b in
                let pa = entries[a].relativePath ?? "", pb = entries[b].relativePath ?? ""
                let ca = pa.localizedCaseInsensitiveContains("conflict"), cb = pb.localizedCaseInsensitiveContains("conflict")
                if ca != cb { return !ca }
                if pa.count != pb.count { return pa.count < pb.count }
                return pa < pb
            }
            for index in ranked.dropFirst() {
                result[index].conflictOf = id
                result[index].id = EntryCodec.stableID(for: result[index].relativePath ?? "\(id)-\(index)")
            }
        }
        return result
    }

    /// Asks iCloud to download files that are only placeholders on this device.
    public func startDownloading(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
    }

    /// Turns every unresolved iCloud conflict version of an entry into a separate conflict-copy file
    /// beside it, then marks the conflict resolved. The current file stays in place untouched.
    /// Returns the relative paths of the copies written.
    @discardableResult
    public func preserveConflictVersions(of relativePath: String) throws -> [String] {
        let url = url(for: relativePath)
        guard let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !versions.isEmpty else { return [] }
        let journal = relativePath.split(separator: "/").first.map(String.init) ?? "Journal"
        let current = try loadEntry(atRelativePath: relativePath)
        var written: [String] = []
        for version in versions {
            let text = try String(contentsOf: version.url, encoding: .utf8)
            let device = version.localizedNameOfSavingComputer ?? "another device"
            let path = try writeConflictCopy(text: text, of: current, journal: journal,
                                             device: device, savedAt: version.modificationDate ?? .now)
            written.append(path)
            version.isResolved = true
        }
        try NSFileVersion.removeOtherVersionsOfItem(at: url)
        return written
    }

    /// Writes `text` (another device's version of `original`) as a conflict copy next to it.
    @discardableResult
    public func writeConflictCopy(text: String, of original: Entry, journal: String,
                                  device: String, savedAt: Date) throws -> String {
        guard let originalPath = original.relativePath else { throw JournalStoreError.entryHasNoPath }
        var copy = EntryCodec.decode(text, relativePath: originalPath, journal: journal)
        copy.id = Entry.newID()
        copy.conflictOf = original.id
        copy.journal = original.journal
        let stamp = savedAt.formatted(Date.VerbatimFormatStyle(
            format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)",
            timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let base = ((originalPath as NSString).lastPathComponent as NSString).deletingPathExtension
        let name = EntryFileNaming.sanitize("\(base) (conflict \(device) \(stamp))") + ".md"
        let path = uniquePath(directory: (originalPath as NSString).deletingLastPathComponent, fileName: name)
        copy.relativePath = path
        try write(copy, to: path)
        return path
    }

    /// Settles a conflict: keeps one version as the entry and moves the conflict copy to the trash.
    /// Returns the entry as it now stands.
    @discardableResult
    public func resolveConflict(copy: Entry, original: Entry, keep choice: ConflictChoice) throws -> Entry {
        var winner = original
        if choice == .copy {
            guard let originalPath = original.relativePath else { throw JournalStoreError.entryHasNoPath }
            winner = copy
            winner.id = original.id
            winner.conflictOf = nil
            winner.journal = original.journal
            winner.relativePath = originalPath
            winner.modified = .now
            try write(winner, to: originalPath)
        }
        try trash(copy, includingAttachments: false)
        return winner
    }
}
