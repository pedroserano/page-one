import Foundation
import OSLog
import PageOneCore

/// Preference keys (read with @AppStorage in views and UserDefaults in the model).
enum Pref {
    // General
    static let showMenuBarEntry = "showMenuBarEntry"
    static let globalShortcut = "globalShortcutEnabled"
    static let newEntryOpens = "newEntryOpens"          // "main" | "window"
    static let hashtagTags = "createTagsFromHashtags"
    static let useFahrenheit = "useFahrenheit"
    static let showTimezone = "showTimezone"
    static let showDailyPrompt = "showDailyPrompt"
    static let promptJournal = "dailyPromptJournal"
    static let defaultJournal = "defaultJournal"
    // Appearance
    static let fontFamily = "fontFamily"
    static let fontSize = "fontSize"
    static let autoTitle = "autoTitle"
    static let showFormattingBar = "showFormattingBar"
    static let showPhotosInCalendar = "showPhotosInCalendar"
    static let showWordCount = "showWordCount"
    static let showPinnedInAll = "showPinnedInAllEntries"
    static let theme = "theme"                          // "system" | "light" | "dark"
    // Security
    static let lockDelay = "lockDelaySeconds"
    // Support
    static let detailedLogging = "detailedLogging"
    // Labs
    static let labsHighlights = "labsEntryHighlights"
    static let labsSuggestions = "labsJournalingSuggestions"

    static func registerDefaults() {
        #if os(macOS)
        let size = 15.0
        #else
        let size = 17.0
        #endif
        UserDefaults.standard.register(defaults: [
            showMenuBarEntry: true, globalShortcut: true, newEntryOpens: "main", hashtagTags: true,
            useFahrenheit: Locale.current.measurementSystem == .us, showTimezone: true, showDailyPrompt: true,
            fontFamily: "System", fontSize: size, autoTitle: true, showFormattingBar: false,
            showPhotosInCalendar: true, showWordCount: true, showPinnedInAll: true, theme: "system",
            lockDelay: 0.0, detailedLogging: false, labsHighlights: true, labsSuggestions: true
        ])
    }

    static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }

    /// "14°C" or "57°F", following the Fahrenheit preference.
    static func temperature(_ celsius: Double) -> String {
        bool(useFahrenheit) ? "\(Int((celsius * 9 / 5 + 32).rounded()))°F" : "\(Int(celsius.rounded()))°C"
    }

    static let fontFamilies = ["System", "New York", "Rounded", "Monospaced", "Georgia", "Avenir Next",
                               "Helvetica Neue", "Palatino", "Charter", "Iowan Old Style"]
}

/// A small in-memory log for Export Diagnostics. Detailed lines are kept only when Detailed Logging is on.
/// Never records entry text.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog()
    private let lock = NSLock()
    private var lines: [String] = []
    private let logger = Logger(subsystem: "app.pageone.journal", category: "app")

    func info(_ message: String) { add("INFO  " + message); logger.info("\(message, privacy: .public)") }

    func debug(_ message: String) {
        guard Pref.bool(Pref.detailedLogging) else { return }
        add("DEBUG " + message)
        logger.debug("\(message, privacy: .public)")
    }

    func error(_ message: String) { add("ERROR " + message); logger.error("\(message, privacy: .public)") }

    var recent: [String] {
        lock.lock(); defer { lock.unlock() }
        return lines
    }

    private func add(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        lines.append("\(Date.now.formatted(.iso8601)) \(line)")
        if lines.count > 500 { lines.removeFirst(lines.count - 500) }
    }
}

extension Entry {
    /// Name of the template this entry was started from, if any (`template:` in front matter).
    var templateName: String? {
        guard let raw = extraFrontMatter.first(where: { $0.key == "template" })?.raw,
              let colon = raw.firstIndex(of: ":") else { return nil }
        let value = raw[raw.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        return value.isEmpty ? nil : value
    }

    /// `#hashtags` in the text (not Markdown headings, not inside links), lower-cased.
    var hashtags: [String] {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![\w#/(\[])#([\p{L}\p{N}][\p{L}\p{N}_-]*)"#) else { return [] }
        let ns = body as NSString
        return regex.matches(in: body, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range(at: 1)).lowercased()
        }
    }
}
