import Foundation

extension JournalStore {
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
