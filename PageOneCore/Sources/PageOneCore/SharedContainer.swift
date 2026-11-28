import Foundation

/// What widgets show. The app writes it to the shared App Group container after every reload;
/// widgets never read the journal folder itself.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public struct Memory: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
        public var excerpt: String
        public var yearsAgo: Int
        public var date: Date

        public init(id: String, title: String, excerpt: String, yearsAgo: Int, date: Date) {
            self.id = id
            self.title = title
            self.excerpt = excerpt
            self.yearsAgo = yearsAgo
            self.date = date
        }
    }

    public var updated: Date
    public var currentStreak: Int
    public var entriesThisYear: Int
    public var wroteToday: Bool
    public var prompt: String
    public var onThisDay: [Memory]
    /// Hidden from widgets while the app lock is on.
    public var isPrivate: Bool

    public init(updated: Date = .now, currentStreak: Int = 0, entriesThisYear: Int = 0, wroteToday: Bool = false,
                prompt: String = Prompts.prompt(for: .now), onThisDay: [Memory] = [], isPrivate: Bool = false) {
        self.updated = updated
        self.currentStreak = currentStreak
        self.entriesThisYear = entriesThisYear
        self.wroteToday = wroteToday
        self.prompt = prompt
        self.onThisDay = onThisDay
        self.isPrivate = isPrivate
    }

    public static let placeholder = WidgetSnapshot(currentStreak: 4, entriesThisYear: 112, wroteToday: false,
                                                   prompt: "What made you smile today?",
                                                   onThisDay: [Memory(id: "x", title: "Morning walk", excerpt: "Fog lifted just as we reached the park.",
                                                                      yearsAgo: 2, date: .now)])
}

/// The App Group container shared by the app, its widgets and its share extension.
public enum SharedContainer {
    public static let groupID = "group.app.pageone.journal"

    public static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
    }

    static var snapshotURL: URL? { url?.appending(path: "widget-snapshot.json", directoryHint: .notDirectory) }

    /// Items saved by the share extension, waiting for the app to turn them into entries.
    public static var inboxURL: URL? { url?.appending(path: "Inbox", directoryHint: .isDirectory) }

    public static func writeSnapshot(_ snapshot: WidgetSnapshot) {
        guard let snapshotURL, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: snapshotURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: snapshotURL, options: .atomic)
    }

    public static func readSnapshot() -> WidgetSnapshot? {
        guard let snapshotURL, let data = try? Data(contentsOf: snapshotURL) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    /// Builds the snapshot from the journal.
    public static func snapshot(for entries: [Entry], today: Date = .now, isPrivate: Bool) -> WidgetSnapshot {
        let calendar = Calendar.current
        let stats = StatsCalculator.stats(entries, year: calendar.component(.year, from: today), today: today)
        let memories = EntrySearch.onThisDay(entries.filter { !$0.isConflictCopy }, date: today).prefix(5).map { entry in
            WidgetSnapshot.Memory(id: entry.id, title: entry.title.isEmpty ? "Untitled" : entry.title,
                                  excerpt: String(entry.excerpt.prefix(140)),
                                  yearsAgo: calendar.component(.year, from: today) - calendar.component(.year, from: entry.date),
                                  date: entry.date)
        }
        return WidgetSnapshot(updated: today, currentStreak: stats.currentStreak, entriesThisYear: stats.entries,
                              wroteToday: entries.contains { calendar.isDate($0.date, inSameDayAs: today) },
                              prompt: Prompts.prompt(for: today), onThisDay: Array(memories), isPrivate: isPrivate)
    }

    /// Saves shared text, links and files for the app to pick up. Used by the share extension.
    public static func addToInbox(text: String, files: [URL]) throws {
        guard let inboxURL else { throw CocoaError(.fileNoSuchFile) }
        let item = inboxURL.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: item.appending(path: "text.md"))
        for file in files {
            try FileManager.default.copyItem(at: file, to: item.appending(path: file.lastPathComponent))
        }
    }

    /// Turns every inbox item into a new entry in `journal`, then removes it from the inbox.
    @discardableResult
    public static func importInbox(into store: JournalStore, journal: String) -> [Entry] {
        let fm = FileManager.default
        guard let inboxURL, let items = try? fm.contentsOfDirectory(at: inboxURL, includingPropertiesForKeys: [.creationDateKey]) else { return [] }
        var created: [Entry] = []
        for item in items {
            let date = (try? item.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .now
            let text = (try? String(contentsOf: item.appending(path: "text.md"), encoding: .utf8)) ?? ""
            guard var entry = try? store.save(Entry(date: date, journal: journal, body: text)), let path = entry.relativePath else { continue }
            let files = ((try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent != "text.md" }
            for file in files {
                guard let link = try? store.addAttachment(copying: file, to: path, date: entry.date, timeZone: entry.timeZone) else { continue }
                let isVisual = ["jpg", "jpeg", "png", "heic", "gif", "mov", "mp4"].contains(file.pathExtension.lowercased())
                entry.body += (entry.body.isEmpty ? "" : "\n\n") + (isVisual ? "![](\(link))" : "[\(file.lastPathComponent)](\(link))")
            }
            if let saved = try? store.save(entry) { created.append(saved) }
            try? fm.removeItem(at: item)
        }
        return created
    }
}
