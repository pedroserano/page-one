import Foundation

/// Folder layout: `<Journal>/YYYY/MM/YYYY-MM-DD HHmm <title>.md`, media in `attachments/` beside it.
public enum EntryFileNaming {
    struct Stamp {
        let year: String, month: String, day: String, hourMinute: String
    }

    static func stamp(_ date: Date, _ timeZone: TimeZone) -> Stamp {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return Stamp(year: String(format: "%04d", c.year ?? 0),
                     month: String(format: "%02d", c.month ?? 0),
                     day: String(format: "%02d", c.day ?? 0),
                     hourMinute: String(format: "%02d%02d", c.hour ?? 0, c.minute ?? 0))
    }

    /// `YYYY/MM` inside the journal folder.
    public static func monthDirectory(for date: Date, timeZone: TimeZone) -> String {
        let s = stamp(date, timeZone)
        return "\(s.year)/\(s.month)"
    }

    /// `YYYY-MM-DD HHmm Title.md`, at most 80 characters.
    public static func fileName(for date: Date, timeZone: TimeZone, title: String) -> String {
        let s = stamp(date, timeZone)
        let prefix = "\(s.year)-\(s.month)-\(s.day) \(s.hourMinute)"
        let slug = String(sanitize(title).prefix(80 - prefix.count - 4))
            .trimmingCharacters(in: .whitespaces)
        return slug.isEmpty ? "\(prefix).md" : "\(prefix) \(slug).md"
    }

    /// `YYYY-MM-DD-HHmm-<index>.<ext>`
    public static func attachmentName(for date: Date, timeZone: TimeZone, index: Int, ext: String) -> String {
        let s = stamp(date, timeZone)
        let cleanExt = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return "\(s.year)-\(s.month)-\(s.day)-\(s.hourMinute)-\(index).\(cleanExt.isEmpty ? "bin" : cleanExt)"
    }

    /// Removes characters that break file systems or Obsidian links.
    public static func sanitize(_ name: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|#^[]\n\r\t")
        let cleaned = name.unicodeScalars.map { illegal.contains($0) ? " " : String($0) }.joined()
        return cleaned
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }
}
