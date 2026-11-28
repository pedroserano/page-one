import Foundation

/// Year-at-a-glance numbers and streaks.
public struct JournalStats: Sendable, Equatable {
    public var entries = 0
    public var words = 0
    public var media = 0
    public var daysJournaled = 0
    public var currentStreak = 0
    public var longestStreak = 0
    /// Entries per month of `year`, January first.
    public var entriesByMonth = Array(repeating: 0, count: 12)
    public var year = 0

    public init() {}
}

public enum StatsCalculator {
    /// Stats for one year (counts) plus streaks across all entries.
    /// A streak counts consecutive days with at least one entry, ending today (or yesterday, if today is still blank).
    public static func stats(_ entries: [Entry], year: Int, today: Date = .now, calendar: Calendar = .current) -> JournalStats {
        var stats = JournalStats()
        stats.year = year
        var allDays = Set<Date>()
        var yearDays = Set<Date>()
        var calendars: [String: Calendar] = [:]
        for entry in entries where !entry.isConflictCopy {
            let zone = entry.timeZone.identifier
            var cal = calendars[zone] ?? calendar
            if calendars[zone] == nil { cal.timeZone = entry.timeZone; calendars[zone] = cal }
            let parts = cal.dateComponents([.year, .month, .day], from: entry.date)
            // Re-express the entry's own calendar day in the user's calendar so days line up.
            guard let day = calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day)) else { continue }
            allDays.insert(day)
            guard parts.year == year else { continue }
            yearDays.insert(day)
            stats.entries += 1
            stats.words += entry.body.split(whereSeparator: \.isWhitespace).filter { !$0.hasPrefix("![") }.count
            stats.media += entry.attachmentPaths.count
            if let month = parts.month { stats.entriesByMonth[month - 1] += 1 }
        }
        stats.daysJournaled = yearDays.count

        let sorted = allDays.sorted()
        var run = 0
        var previous: Date?
        for day in sorted {
            if let previous, calendar.date(byAdding: .day, value: 1, to: previous) == day { run += 1 } else { run = 1 }
            stats.longestStreak = max(stats.longestStreak, run)
            previous = day
        }

        var cursor = calendar.startOfDay(for: today)
        if !allDays.contains(cursor) { cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor }
        while allDays.contains(cursor) {
            stats.currentStreak += 1
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }
        return stats
    }
}

/// Headline numbers for one journal (or all of them), shown when no entry is selected.
public struct JournalSummary: Sendable, Equatable {
    public var entries = 0
    public var media = 0
    public var days = 0
    public var firstYear: Int?
    public var lastYear: Int?
    public var currentStreak = 0
    public var onThisDay = 0

    public init() {}
}

extension StatsCalculator {
    public static func summary(_ entries: [Entry], today: Date = .now, calendar: Calendar = .current) -> JournalSummary {
        var summary = JournalSummary()
        var calendars: [String: Calendar] = [:]
        var days = Set<Date>()
        let todayParts = calendar.dateComponents([.month, .day, .year], from: today)
        for entry in entries where !entry.isConflictCopy {
            let zone = entry.timeZone.identifier
            var cal = calendars[zone] ?? Calendar(identifier: .gregorian)
            if calendars[zone] == nil { cal.timeZone = entry.timeZone; calendars[zone] = cal }
            let p = cal.dateComponents([.year, .month, .day], from: entry.date)
            summary.entries += 1
            summary.media += entry.attachmentPaths.count
            if let y = p.year {
                summary.firstYear = min(summary.firstYear ?? y, y)
                summary.lastYear = max(summary.lastYear ?? y, y)
                if p.month == todayParts.month, p.day == todayParts.day, y < (todayParts.year ?? 0) { summary.onThisDay += 1 }
            }
            if let day = calendar.date(from: DateComponents(year: p.year, month: p.month, day: p.day)) { days.insert(day) }
        }
        summary.days = days.count
        var cursor = calendar.startOfDay(for: today)
        if !days.contains(cursor) { cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor }
        while days.contains(cursor) {
            summary.currentStreak += 1
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }
        return summary
    }
}
