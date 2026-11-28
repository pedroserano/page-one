import Foundation

public enum JournalSort: String, Codable, CaseIterable, Sendable, Identifiable {
    case entryDateNewest = "Entry Date (Newest First)"
    case entryDateOldest = "Entry Date (Oldest First)"
    case modified = "Date Modified"
    case title = "Title"
    public var id: String { rawValue }
}

/// How a journal looks and behaves in the app. Kept in `.pageone/journals.json`; losing it only loses these choices.
public struct JournalStyle: Codable, Hashable, Sendable {
    public var color: String
    public var icon: String
    public var summary: String = ""
    public var sort: JournalSort = .entryDateNewest
    public var showInAllEntries = true
    public var showInOnThisDay = true
    public var showInCalendar = true
    public var defaultTemplate: String?
    public var concealContent = false

    public init(color: String = "blue", icon: String = "book.closed") {
        self.color = color
        self.icon = icon
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "blue"
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "book.closed"
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        sort = try c.decodeIfPresent(JournalSort.self, forKey: .sort) ?? .entryDateNewest
        showInAllEntries = try c.decodeIfPresent(Bool.self, forKey: .showInAllEntries) ?? true
        showInOnThisDay = try c.decodeIfPresent(Bool.self, forKey: .showInOnThisDay) ?? true
        showInCalendar = try c.decodeIfPresent(Bool.self, forKey: .showInCalendar) ?? true
        defaultTemplate = try c.decodeIfPresent(String.self, forKey: .defaultTemplate)
        concealContent = try c.decodeIfPresent(Bool.self, forKey: .concealContent) ?? false
    }

    public static let colors = ["blue", "yellow", "red", "green", "purple", "orange", "teal", "pink", "indigo", "brown", "gray"]
    public static let icons = ["book.closed", "heart", "star", "airplane", "leaf", "briefcase", "house", "figure.run",
                               "fork.knife", "music.note", "moon", "sun.max", "camera", "pawprint", "graduationcap"]
}

extension JournalStore {
    var stylesURL: URL { metadataDirectory.appending(path: "journals.json", directoryHint: .notDirectory) }

    public func journalStyles() -> [String: JournalStyle] {
        guard let data = try? Data(contentsOf: stylesURL) else { return [:] }
        return (try? JSONDecoder().decode([String: JournalStyle].self, from: data)) ?? [:]
    }

    public func setStyle(_ style: JournalStyle, for journal: String) throws {
        var styles = journalStyles()
        styles[journal] = style
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try coordinatedWrite(try encoder.encode(styles), to: stylesURL)
    }

    // MARK: Order and deletion

    var orderURL: URL { metadataDirectory.appending(path: "journal-order.json", directoryHint: .notDirectory) }

    /// The order the user dragged journals into (names not listed go after, alphabetically).
    public func journalOrder() -> [String] {
        guard let data = try? Data(contentsOf: orderURL) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    public func setJournalOrder(_ names: [String]) throws {
        try coordinatedWrite(try JSONEncoder().encode(names), to: orderURL)
    }

    /// Applies a saved order to journal names.
    public static func ordered(_ names: [String], by order: [String]) -> [String] {
        let known = order.filter(names.contains)
        let rest = names.filter { !order.contains($0) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return known + rest
    }

    /// Moves a whole journal folder to the Trash (recoverable from there).
    public func deleteJournal(named name: String) throws {
        var styles = journalStyles()
        styles.removeValue(forKey: name)
        try? coordinatedWrite(try JSONEncoder().encode(styles), to: stylesURL)
        try FileManager.default.trashItem(at: root.appending(path: name, directoryHint: .isDirectory), resultingItemURL: nil)
    }

    /// Renames a journal folder (and keeps its style).
    public func renameJournal(_ name: String, to newName: String) throws -> String {
        let clean = EntryFileNaming.sanitize(newName)
        guard !clean.isEmpty, !Self.ignoredFolders.contains(clean) else { throw JournalStoreError.invalidJournalName(newName) }
        let from = root.appending(path: name, directoryHint: .isDirectory)
        let to = root.appending(path: clean, directoryHint: .isDirectory)
        guard !FileManager.default.fileExists(atPath: to.path) else { throw JournalStoreError.invalidJournalName(newName) }
        try FileManager.default.moveItem(at: from, to: to)
        var styles = journalStyles()
        if let style = styles.removeValue(forKey: name) {
            styles[clean] = style
            try? setStyle(style, for: clean)
        }
        return clean
    }

    // MARK: Trash

    /// Permanently removes files that have sat in a journal's `.trash` for longer than `days`.
    /// Returns how many files were removed.
    @discardableResult
    public func purgeTrash(olderThan days: Int = 30, now: Date = .now) -> Int {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        var removed = 0
        for journal in (try? journals()) ?? [] {
            let trash = root.appending(path: "\(journal)/.trash", directoryHint: .isDirectory)
            guard let enumerator = fm.enumerator(at: trash, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]) else { continue }
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
                guard values?.isDirectory != true, let date = values?.contentModificationDate, date < cutoff else { continue }
                if (try? fm.removeItem(at: url)) != nil { removed += 1 }
            }
        }
        return removed
    }

    /// Entries in every journal's `.trash`, newest deletion first.
    public func trashedEntries() -> [Entry] {
        let fm = FileManager.default
        var result: [(Entry, Date)] = []
        for journal in (try? journals()) ?? [] {
            let trash = root.appending(path: "\(journal)/.trash", directoryHint: .isDirectory)
            let files = (try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where file.pathExtension.lowercased() == "md" {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let deleted = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .now
                let entry = EntryCodec.decode(text, relativePath: "\(journal)/.trash/\(file.lastPathComponent)", journal: journal)
                result.append((entry, deleted))
            }
        }
        return result.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Puts a trashed entry (and its media) back in its journal. Returns it as restored.
    @discardableResult
    public func restore(_ entry: Entry) throws -> Entry {
        guard let trashPath = entry.relativePath else { throw JournalStoreError.entryHasNoPath }
        var restored = entry
        restored.relativePath = nil
        let path = plannedRelativePath(for: restored)
        try moveAttachments(of: entry, from: trashPath, to: path)
        try FileManager.default.createDirectory(at: url(for: path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url(for: trashPath), to: url(for: path))
        restored.relativePath = path
        return restored
    }

    /// Permanently deletes everything in every journal's trash.
    public func emptyTrash() throws {
        for journal in try journals() {
            let trash = root.appending(path: "\(journal)/.trash", directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: trash.path) { try FileManager.default.removeItem(at: trash) }
        }
    }

    /// Copies the whole journal folder to `destination` and checks every file arrived.
    /// The original is left in place; the caller switches to the new folder.
    public func copyJournalFolder(to destination: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let items = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for item in items {
            let target = destination.appending(path: item.lastPathComponent)
            if fm.fileExists(atPath: target.path) { throw JournalStoreError.invalidJournalName(item.lastPathComponent) }
            try fm.copyItem(at: item, to: target)
        }
        func count(_ url: URL) -> Int {
            (fm.enumerator(at: url, includingPropertiesForKeys: nil)?.allObjects.count) ?? 0
        }
        guard count(root) <= count(destination) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Some files did not copy. The original folder is unchanged."])
        }
    }
}
