import Foundation

public struct EntryQuery: Sendable, Hashable {
    public var text: String
    public var journal: String?
    public var tags: [String]
    public var starredOnly: Bool
    public var hasMedia: Bool
    public var from: Date?
    public var to: Date?

    public init(text: String = "", journal: String? = nil, tags: [String] = [], starredOnly: Bool = false,
                hasMedia: Bool = false, from: Date? = nil, to: Date? = nil) {
        self.text = text
        self.journal = journal
        self.tags = tags
        self.starredOnly = starredOnly
        self.hasMedia = hasMedia
        self.from = from
        self.to = to
    }
}

/// In-memory search and filters. A SQLite FTS5 index replaces the text match for large journals later;
/// the query shape stays the same.
public enum EntrySearch {
    public static func filter(_ entries: [Entry], _ query: EntryQuery) -> [Entry] {
        let tokens = query.text.split(whereSeparator: \.isWhitespace).map(String.init)
        let wantedTags = Set(query.tags.map { $0.lowercased() })
        return entries.filter { entry in
            if let journal = query.journal, entry.journal != journal { return false }
            if query.starredOnly && !entry.starred { return false }
            if query.hasMedia && entry.attachmentPaths.isEmpty { return false }
            if let from = query.from, entry.date < from { return false }
            if let to = query.to, entry.date > to { return false }
            if !wantedTags.isEmpty, !wantedTags.isSubset(of: Set(entry.tags.map { $0.lowercased() })) { return false }
            guard !tokens.isEmpty else { return true }
            let haystack = [entry.body, entry.tags.joined(separator: " "), entry.location?.displayName ?? "",
                            entry.location?.locality ?? "", entry.weather?.conditions ?? ""].joined(separator: "\n")
            return tokens.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// Entries written on this month and day in earlier years, newest first.
    public static func onThisDay(_ entries: [Entry], date: Date = .now, calendar: Calendar = .current) -> [Entry] {
        let today = calendar.dateComponents([.year, .month, .day], from: date)
        var calendars: [String: Calendar] = [:]
        return entries.filter { entry in
            let zone = entry.timeZone.identifier
            var cal = calendars[zone] ?? Calendar(identifier: .gregorian)
            if calendars[zone] == nil { cal.timeZone = entry.timeZone; calendars[zone] = cal }
            let c = cal.dateComponents([.year, .month, .day], from: entry.date)
            return c.month == today.month && c.day == today.day && (c.year ?? 0) < (today.year ?? 0)
        }
        .sorted { $0.date > $1.date }
    }
}
