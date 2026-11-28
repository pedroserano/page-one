import Foundation
import PageOneCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import UserNotifications
#if canImport(WidgetKit)
import WidgetKit
#endif

// MARK: - Filters and saved searches

enum DateRangeFilter: String, Codable, CaseIterable, Identifiable {
    case any = "Any Time", week = "Past Week", month = "Past Month", year = "Past Year"
    var id: String { rawValue }

    var start: Date? {
        let cal = Calendar.current
        switch self {
        case .any: return nil
        case .week: return cal.date(byAdding: .day, value: -7, to: .now)
        case .month: return cal.date(byAdding: .month, value: -1, to: .now)
        case .year: return cal.date(byAdding: .year, value: -1, to: .now)
        }
    }
}

/// Day One–style filters. Each one narrows the list; tags and activities match any of those picked.
struct EntryFilter: Codable, Hashable {
    var photo = false
    var audio = false
    var video = false
    var pdf = false
    var place = false
    var favorite = false
    var tags: Set<String> = []
    var untagged = false
    var range: DateRangeFilter = .any
    var checklist = false
    var activities: Set<String> = []
    var music = false
    var onThisDay = false
    /// Entries started from this template (Settings > Templates > View Entries).
    var template: String?

    init() {}

    var isActive: Bool { self != EntryFilter() }

    func matches(_ entry: Entry, today: Date = .now) -> Bool {
        let kinds = Set(entry.attachmentPaths.map { MediaKind(link: $0) })
        if photo && !kinds.contains(.photo) { return false }
        if audio && !kinds.contains(.audio) { return false }
        if video && !kinds.contains(.video) { return false }
        if pdf && !kinds.contains(.pdf) { return false }
        if place && entry.location == nil { return false }
        if favorite && !entry.starred { return false }
        if !tags.isEmpty && tags.isDisjoint(with: entry.tags) { return false }
        if untagged && !entry.tags.isEmpty { return false }
        if let start = range.start, entry.date < start { return false }
        if checklist && !(entry.body.contains("- [ ]") || entry.body.contains("- [x]")) { return false }
        if !activities.isEmpty && !activities.contains(entry.dayOneValue("activity") ?? "") { return false }
        if music && entry.dayOneValue("music_track") == nil && entry.dayOneValue("music_artist") == nil { return false }
        if onThisDay && EntrySearch.onThisDay([entry], date: today).isEmpty { return false }
        if let template, entry.templateName != template { return false }
        return true
    }

    func merged(with other: EntryFilter) -> EntryFilter {
        var m = self
        m.photo = photo || other.photo; m.audio = audio || other.audio; m.video = video || other.video
        m.pdf = pdf || other.pdf; m.place = place || other.place; m.favorite = favorite || other.favorite
        m.tags = tags.union(other.tags); m.untagged = untagged || other.untagged
        m.range = other.range != .any ? other.range : range
        m.checklist = checklist || other.checklist; m.activities = activities.union(other.activities)
        m.music = music || other.music; m.onThisDay = onThisDay || other.onThisDay
        m.template = other.template ?? template
        return m
    }

    // Older saved searches may lack newer keys.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        photo = try c.decodeIfPresent(Bool.self, forKey: .photo) ?? false
        audio = try c.decodeIfPresent(Bool.self, forKey: .audio) ?? false
        video = try c.decodeIfPresent(Bool.self, forKey: .video) ?? false
        pdf = try c.decodeIfPresent(Bool.self, forKey: .pdf) ?? false
        place = try c.decodeIfPresent(Bool.self, forKey: .place) ?? false
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        tags = try c.decodeIfPresent(Set<String>.self, forKey: .tags) ?? []
        untagged = try c.decodeIfPresent(Bool.self, forKey: .untagged) ?? false
        range = try c.decodeIfPresent(DateRangeFilter.self, forKey: .range) ?? .any
        checklist = try c.decodeIfPresent(Bool.self, forKey: .checklist) ?? false
        activities = try c.decodeIfPresent(Set<String>.self, forKey: .activities) ?? []
        music = try c.decodeIfPresent(Bool.self, forKey: .music) ?? false
        onThisDay = try c.decodeIfPresent(Bool.self, forKey: .onThisDay) ?? false
        template = try c.decodeIfPresent(String.self, forKey: .template)
    }
}

enum MediaKind: Hashable {
    case photo, video, audio, pdf, other

    init(link: String) {
        switch (link as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tiff": self = .photo
        case "mov", "mp4", "m4v": self = .video
        case "m4a", "mp3", "aac", "wav", "caf": self = .audio
        case "pdf": self = .pdf
        default: self = .other
        }
    }
}

extension Entry {
    /// A value from the `dayone:` front matter kept from a Day One import (activity, music…).
    func dayOneValue(_ key: String) -> String? {
        guard let raw = extraFrontMatter.first(where: { $0.key == "dayone" })?.raw else { return nil }
        for line in raw.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(key + ":") else { continue }
            let value = trimmed.dropFirst(key.count + 1).trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            return value.isEmpty ? nil : value
        }
        return nil
    }

    var wordCount: Int { body.split(whereSeparator: \.isWhitespace).filter { !$0.hasPrefix("![") }.count }
}

struct SavedSearch: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var text: String
    var filter: EntryFilter

    static func load() -> [SavedSearch] {
        guard let data = UserDefaults.standard.data(forKey: "savedSearches") else { return [] }
        return (try? JSONDecoder().decode([SavedSearch].self, from: data)) ?? []
    }

    static func save(_ searches: [SavedSearch]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(searches), forKey: "savedSearches")
    }
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case pdf = "PDF"
    case markdown = "Markdown"
    case dayOne = "Day One JSON"
    var id: String { rawValue }
}

extension AppModel {
    // MARK: After each scan

    /// Background follow-ups after a scan: the search index, widgets and reminders. Nothing here blocks the window.
    func finishReload(store: JournalStore) {
        let snapshot = entries
        if let index = searchIndex {
            Task.detached(priority: .utility) { try? index.sync(with: snapshot) }
        }
        publishWidgetSnapshot()
        Task { await scheduleNotifications() }
    }

    // MARK: Support

    /// Throws away the search index and builds it again from the files.
    func rebuildSearchIndex() async {
        guard let store else { return }
        let url = SearchIndex.defaultURL(for: store.root)
        searchIndex = nil
        try? FileManager.default.removeItem(at: url)
        searchIndex = try? SearchIndex(url: url)
        let snapshot = entries
        if let index = searchIndex {
            await Task.detached(priority: .utility) { try? index.sync(with: snapshot) }.value
        }
        AppLog.shared.info("Rebuilt search index with \(searchIndex?.count ?? 0) entries")
    }

    /// Adds a short guide to Page One as an entry.
    func addWelcomeGuide() {
        newEntry(body: """
            # Welcome to Page One

            Your journal is a folder of plain Markdown files and photos that you own. Here's how to get around:

            - **New entry:** the + button, ⌘N on Mac, the widget, or "New Page One entry" with Siri.
            - **Templates:** hold the + (or use New from Template) to start from a template. Edit them in Settings > Templates.
            - **Browse:** switch between list, media, map and calendar at the top of the middle column.
            - **Filter:** the filter button narrows by photos, places, tags, dates and more. Save a search to keep it in the sidebar.
            - **Pin and favorite:** in the ••• menu or the right-click menu, or swipe an entry in the list.
            - **Day One:** import a Day One JSON export from More > Import from Day One.
            - **Your files:** every entry is a .md file in your journal folder. Open them in Obsidian or any editor.
            - **Command line and AI:** `pageone new "text"` from Terminal, and `pageone mcp` lets AI assistants read and write your journal.

            Happy writing.
            """)
    }

    /// A plain-text report for troubleshooting. No entry text, titles or places.
    func diagnostics() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        let defaults = UserDefaults.standard
        let prefKeys = [Pref.showMenuBarEntry, Pref.newEntryOpens, Pref.hashtagTags, Pref.fontFamily, Pref.fontSize,
                        Pref.theme, Pref.lockDelay, Pref.detailedLogging, "captureLocation", "captureWeather",
                        "appLockEnabled", "siriIndexingEnabled", "keepEverythingDownloaded"]
        var lines = [
            "Page One \(version)",
            "OS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Date: \(Date.now.formatted(.iso8601))",
            "Folder: \(folderURL?.path ?? "none") (\(folderIsInICloud ? "iCloud Drive" : "local or other provider"))",
            "Folder problem: \(folderProblem ?? "none")",
            "Journals: \(journals.count)",
            "Entries: \(entries.count), conflicts: \(conflicts.count), trash: \(trashed.count)",
            "Downloading: \(entriesDownloading) entries, \(attachmentsDownloading) media",
            "Search index: \(searchIndex?.count ?? 0) entries",
            "Templates: \(templates.count)",
            "",
            "Settings:"
        ]
        lines += prefKeys.map { "  \($0) = \(defaults.object(forKey: $0).map { "\($0)" } ?? "default")" }
        lines += ["", "Recent log:"] + AppLog.shared.recent
        return lines.joined(separator: "\n")
    }

    // MARK: Templates (Settings)

    func templateUseCount(_ template: EntryTemplate) -> Int {
        entries.filter { $0.templateName == template.name }.count
    }

    func saveTemplate(name: String, text: String, replacing fileName: String? = nil) {
        guard let store else { return }
        do {
            if let fileName, fileName != EntryFileNaming.sanitize(name) + ".md" { try? store.deleteTemplate(fileName: fileName) }
            try store.saveTemplate(name: name, body: text)
            templates = store.templates()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteTemplate(_ template: EntryTemplate) {
        guard let store else { return }
        do {
            try store.deleteTemplate(fileName: template.fileName)
            templates = store.templates()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    var allActivities: [String] {
        Array(Set(entries.compactMap { $0.dayOneValue("activity") })).sorted()
    }

    var allTags: [String] {
        tagCounts.map(\.tag).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func saveCurrentSearch(named name: String) {
        let search = SavedSearch(name: name, text: searchText, filter: filter)
        savedSearches.append(search)
        sidebarSelection = .saved(search.id)
        searchText = ""
        filter = EntryFilter()
    }

    func deleteSavedSearch(_ search: SavedSearch) {
        savedSearches.removeAll { $0.id == search.id }
        if sidebarSelection == .saved(search.id) { sidebarSelection = .all }
    }

    /// This year's numbers and streaks, worked out in the background.
    var stats: JournalStats { yearStats }

    // MARK: Templates and prompts

    func newEntry(from template: EntryTemplate) {
        newEntry(body: template.render(),
                 extra: [RawFrontMatterField(key: "template", raw: FrontMatter.render(YAMLField("template", .scalar(template.name))))])
        guard let id = selectedEntryID, var entry = entry(id: id) else { return }
        if !template.tags.isEmpty { entry.tags = template.tags }
        if let journal = template.journal, journals.contains(journal) { entry.journal = journal }
        save(entry)
    }

    // MARK: Attachments

    /// Copies a file next to the entry and adds a link: images and videos inline, everything else as a link.
    func addAttachment(file: URL, to entry: Entry, label: String? = nil, extraText: String? = nil) -> Entry? {
        guard let store, let path = entry.relativePath else { return nil }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        do {
            let link = try store.addAttachment(copying: file, to: path, date: entry.date, timeZone: entry.timeZone)
            return appendLink(link, ext: file.pathExtension, label: label ?? file.deletingPathExtension().lastPathComponent,
                              extraText: extraText, to: entry)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func addAttachment(data: Data, ext: String, to entry: Entry, label: String? = nil, extraText: String? = nil) -> Entry? {
        guard let store, let path = entry.relativePath else { return nil }
        do {
            let link = try store.addAttachment(data: data, to: path, date: entry.date, timeZone: entry.timeZone, ext: ext)
            return appendLink(link, ext: ext, label: label ?? "Attachment", extraText: extraText, to: entry)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private func appendLink(_ link: String, ext: String, label: String, extraText: String?, to entry: Entry) -> Entry? {
        let visual = ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tiff", "mov", "mp4", "m4v"].contains(ext.lowercased())
        var updated = entry
        var addition = visual ? "![](\(link))" : "[\(label)](\(link))"
        if let extraText, !extraText.isEmpty { addition += "\n\n" + extraText }
        updated.body += (updated.body.isEmpty || updated.body.hasSuffix("\n\n") ? "" : "\n\n") + addition
        return save(updated)
    }

    // MARK: Journals

    /// The journal's chosen style, or a distinct colour by its position until one is chosen.
    func style(for journal: String) -> JournalStyle {
        if let style = journalStyles[journal] { return style }
        let palette = ["blue", "yellow", "red", "green", "purple", "teal", "pink", "indigo", "orange", "brown"]
        let index = journals.firstIndex(of: journal) ?? 0
        return JournalStyle(color: palette[index % palette.count])
    }

    // MARK: Moving the folder

    /// Copies the journal into `parent/Page One`, checks it, and switches to the copy. The old folder stays.
    func moveJournalFolder(to parent: URL) async {
        guard let store else { return }
        let scoped = parent.startAccessingSecurityScopedResource()
        defer { if scoped { parent.stopAccessingSecurityScopedResource() } }
        var destination = parent.appending(path: "Page One", directoryHint: .isDirectory)
        var n = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = parent.appending(path: "Page One \(n)", directoryHint: .isDirectory)
            n += 1
        }
        let target = destination
        do {
            try await Task.detached(priority: .userInitiated) { try store.copyJournalFolder(to: target) }.value
            chooseFolder(target)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Export

    /// Writes an export to a temporary file and returns it for the user to save.
    func export(_ selection: [Entry], format: ExportFormat, name: String) async throws -> URL {
        guard let store else { throw CocoaError(.fileNoSuchFile) }
        let folder = FileManager.default.temporaryDirectory.appending(path: "PageOneExport-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safeName = EntryFileNaming.sanitize(name).isEmpty ? "Journal" : EntryFileNaming.sanitize(name)
        switch format {
        case .pdf:
            let url = folder.appending(path: "\(safeName).pdf")
            try JournalPDF.render(selection, store: store, title: name, to: url)
            return url
        case .markdown:
            let zip = folder.appending(path: "\(safeName) Markdown.zip")
            try await Task.detached {
                try Self.exportMarkdownZip(selection, store: store, folder: folder, safeName: safeName, title: name, zip: zip)
            }.value
            return zip
        case .dayOne:
            let zip = folder.appending(path: "\(safeName) Day One.zip")
            try await Task.detached { try JournalExporter(store: store).exportDayOne(selection, to: zip) }.value
            return zip
        }
    }

    /// Exports Markdown + media into a folder, then zips the folder so it is one file to save or share.
    nonisolated static func exportMarkdownZip(_ selection: [Entry], store: JournalStore, folder: URL,
                                              safeName: String, title: String, zip: URL) throws {
        let content = folder.appending(path: safeName, directoryHint: .isDirectory)
        try JournalExporter(store: store).exportMarkdown(selection, to: content, name: title)
        let writer = try ZipWriter(url: zip)
        let base = content.standardizedFileURL.pathComponents.count
        let files = FileManager.default.enumerator(at: content, includingPropertiesForKeys: [.isDirectoryKey])?.allObjects as? [URL] ?? []
        for file in files {
            let isDirectory = (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory { continue }
            let relative = file.standardizedFileURL.pathComponents.dropFirst(base).joined(separator: "/")
            try writer.add(path: "\(safeName)/\(relative)", file: file)
        }
        try writer.finish()
    }

    // MARK: Notifications

    func scheduleNotifications() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: pending.filter { $0 == "daily" || $0.hasPrefix("otd-") })
        guard dailyReminderEnabled || onThisDayNotificationsEnabled else { return }
        guard (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }

        if dailyReminderEnabled {
            let content = UNMutableNotificationContent()
            content.title = "Time to write"
            content.body = "A few lines about today keep the streak going."
            content.sound = .default
            content.userInfo = ["route": "new"]
            let time = Calendar.current.dateComponents([.hour, .minute], from: dailyReminderTime)
            let trigger = UNCalendarNotificationTrigger(dateMatching: time, repeats: true)
            try? await center.add(UNNotificationRequest(identifier: "daily", content: content, trigger: trigger))
        }
        if onThisDayNotificationsEnabled && !appLockEnabled {
            let calendar = Calendar.current
            for offset in 0..<7 {
                guard let day = calendar.date(byAdding: .day, value: offset, to: .now),
                      let fire = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day), fire > .now else { continue }
                let memories = EntrySearch.onThisDay(entries.filter { !$0.isConflictCopy }, date: day)
                guard let first = memories.first else { continue }
                let years = calendar.component(.year, from: day) - calendar.component(.year, from: first.date)
                let content = UNMutableNotificationContent()
                content.title = "On this day"
                content.body = "\(years) year\(years == 1 ? "" : "s") ago: \(first.title.isEmpty ? "an entry" : first.title)"
                    + (memories.count > 1 ? " and \(memories.count - 1) more" : "")
                content.userInfo = ["route": "onthisday"]
                let trigger = UNCalendarNotificationTrigger(dateMatching: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire), repeats: false)
                try? await center.add(UNNotificationRequest(identifier: "otd-\(offset)", content: content, trigger: trigger))
            }
        }
    }

    // MARK: Widgets and links

    func publishWidgetSnapshot() {
        let snapshot = entries
        let locked = appLockEnabled
        Task.detached(priority: .utility) {
            SharedContainer.writeSnapshot(SharedContainer.snapshot(for: snapshot, isPrivate: locked))
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }
    }

    /// `pageone://new`, `pageone://entry/<id>`, `pageone://onthisday`, `pageone://prompt`
    func handle(url: URL) {
        guard url.scheme == "pageone", folderURL != nil else { return }
        switch url.host() {
        case "new": newEntry()
        case "prompt": newEntry(body: "# \(Prompts.prompt(for: .now))\n\n")
        case "onthisday": sidebarSelection = .onThisDay
        case "entry":
            let id = url.lastPathComponent
            if entry(id: id) != nil { selectedEntryID = id }
        default: break
        }
    }
}


// MARK: - Sheets, search results, journals and entry actions

enum EntrySheet: Identifiable {
    case versions(Entry), image(Entry), highlights(Entry), date(Entry), tags(Entry), copyTo(Entry), location(Entry)

    var id: String {
        switch self {
        case .versions(let e): "versions-\(e.id)"
        case .image(let e): "image-\(e.id)"
        case .highlights(let e): "highlights-\(e.id)"
        case .date(let e): "date-\(e.id)"
        case .tags(let e): "tags-\(e.id)"
        case .copyTo(let e): "copy-\(e.id)"
        case .location(let e): "location-\(e.id)"
        }
    }
}

enum MediaKindFilter: String, CaseIterable, Identifiable {
    case all = "All Media", photo = "Photo", video = "Video", audio = "Audio", pdf = "PDF"
    var id: String { rawValue }

    func matches(_ kind: MediaKind) -> Bool {
        switch self {
        case .all: true
        case .photo: kind == .photo
        case .video: kind == .video
        case .audio: kind == .audio
        case .pdf: kind == .pdf
        }
    }
}

struct SearchHit: Identifiable {
    let entry: Entry
    let snippet: String
    var id: String { entry.id }
}

extension AppModel {
    // MARK: Folder

    /// Opens the journal folder in Finder (Mac) or Files (iPhone and iPad).
    func openFolder() {
        guard let url = folderURL else { return }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        if let files = URL(string: "shareddocuments://" + url.path(percentEncoded: true)) { UIApplication.shared.open(files) }
        #endif
    }

    /// A short way to show where the journal lives: "iCloud Drive › Page One", or the folder's name.
    var folderDisplayName: String {
        guard let url = folderURL else { return "No folder" }
        let path = url.path(percentEncoded: false)
        if let range = path.range(of: "/com~apple~CloudDocs/") { return "iCloud Drive › " + path[range.upperBound...].replacingOccurrences(of: "/", with: " › ") }
        if path.contains("/Mobile Documents/") { return "iCloud › " + url.lastPathComponent }
        if path.hasPrefix(NSHomeDirectory() + "/Desktop") { return "Desktop › " + url.lastPathComponent }
        if path.hasPrefix(NSHomeDirectory() + "/Documents") { return "Documents › " + url.lastPathComponent }
        return url.lastPathComponent
    }

    // MARK: Search popover

    /// Tags that match come first, then entries that contain the words (with a snippet around the first match).
    func searchResults(for text: String) -> (tags: [TagCount], hits: [SearchHit], total: Int) {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return ([], [], 0) }
        let tags = tagCounts.filter { $0.tag.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            .sorted { $0.count > $1.count }.prefix(8)
        let pool = entries.filter { !$0.isConflictCopy }
        var found: [Entry]
        if let ids = searchIndex?.searchIfIdle(query, limit: 3_000) {
            let order = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
            found = pool.filter { order[$0.id] != nil }.sorted { $0.date > $1.date }
        } else {
            found = EntrySearch.filter(pool, EntryQuery(text: query))
        }
        let first = query.split(separator: " ").first.map(String.init) ?? query
        let hits = found.prefix(30).map { SearchHit(entry: $0, snippet: Self.snippet(in: $0, for: first)) }
        return (Array(tags), hits, found.count)
    }

    private static func snippet(in entry: Entry, for word: String) -> String {
        let body = entry.body.replacingOccurrences(of: "\n", with: " ")
        guard let range = body.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) else { return String(body.prefix(110)) }
        let start = body.index(range.lowerBound, offsetBy: -30, limitedBy: body.startIndex) ?? body.startIndex
        let end = body.index(range.upperBound, offsetBy: 70, limitedBy: body.endIndex) ?? body.endIndex
        return (start > body.startIndex ? "…" : "") + body[start..<end] + (end < body.endIndex ? "…" : "")
    }

    func showEntries(withTag tag: String) {
        searchText = ""
        sidebarSelection = .all
        tagFilter = tag
        browseMode = .list
    }

    // MARK: Journals

    func moveJournals(from source: IndexSet, to destination: Int) {
        var names = journals
        names.move(fromOffsets: source, toOffset: destination)
        journals = names
        try? store?.setJournalOrder(names)
    }

    func moveJournal(_ name: String, by offset: Int) {
        guard let index = journals.firstIndex(of: name) else { return }
        let target = index + offset
        guard journals.indices.contains(target) else { return }
        moveJournals(from: IndexSet(integer: index), to: offset > 0 ? target + 1 : target)
    }

    func newEntry(in journal: String) {
        sidebarSelection = .journal(journal)
        newEntry()
    }

    func updateJournal(_ name: String, newName: String, style: JournalStyle) {
        guard let store else { return }
        do {
            var finalName = name
            let trimmed = newName.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, trimmed != name {
                finalName = try store.renameJournal(name, to: trimmed)
                if sidebarSelection == .journal(name) { sidebarSelection = .journal(finalName) }
                var order = journals.map { $0 == name ? finalName : $0 }
                if order.isEmpty { order = [finalName] }
                try? store.setJournalOrder(order)
            }
            try store.setStyle(style, for: finalName)
            journalStyles[finalName] = style
            Task { await reload() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Moves the journal's folder to the Trash.
    func deleteJournal(_ name: String) {
        guard let store else { return }
        do {
            try store.deleteJournal(named: name)
            journals.removeAll { $0 == name }
            entries.removeAll { $0.journal == name }
            if sidebarSelection == .journal(name) { sidebarSelection = .all }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Entry actions (the right-click and ••• menus)

    /// Changes an entry's details and saves it.
    func change(_ entry: Entry, _ edit: (inout Entry) -> Void) {
        var current = self.entry(id: entry.id) ?? entry
        edit(&current)
        save(current)
    }

    func togglePin(_ entry: Entry) { change(entry) { $0.pinned.toggle() } }
    func toggleFavorite(_ entry: Entry) { change(entry) { $0.starred.toggle() } }
    func move(_ entry: Entry, to journal: String) { change(entry) { $0.journal = journal } }
    func removeLocation(_ entry: Entry) { change(entry) { $0.location = nil } }

    func setActivity(_ entry: Entry, _ activity: String?) {
        change(entry) { $0.setDayOneValue("activity", activity) }
    }

    /// Makes a copy of an entry (and its media) in another journal.
    func copy(_ entry: Entry, to journal: String) {
        guard let store, let oldPath = entry.relativePath else { return }
        do {
            var duplicate = entry
            duplicate.id = Entry.newID()
            duplicate.relativePath = nil
            duplicate.journal = journal
            duplicate.conflictOf = nil
            duplicate = try store.save(duplicate)
            guard let newPath = duplicate.relativePath else { return }
            for link in entry.attachmentPaths {
                let source = store.attachmentURL(link, forEntryAt: oldPath)
                guard FileManager.default.fileExists(atPath: source.path) else { continue }
                let newLink = try store.addAttachment(copying: source, to: newPath, date: duplicate.date, timeZone: duplicate.timeZone)
                duplicate.body = duplicate.body.replacingOccurrences(of: "(\(link))", with: "(\(newLink))")
            }
            duplicate = try store.save(duplicate)
            entries.append(duplicate)
            entries.sort { $0.date > $1.date }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Opens the entry's place in Apple Maps or Google Maps.
    func openMap(for entry: Entry, google: Bool) {
        guard let l = entry.location, let lat = l.latitude, let lon = l.longitude else { return }
        let name = (l.displayName ?? "Entry").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let link = google ? "https://www.google.com/maps/search/?api=1&query=\(lat),\(lon)" : "https://maps.apple.com/?ll=\(lat),\(lon)&q=\(name)"
        guard let url = URL(string: link) else { return }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    func copyAddress(for entry: Entry) {
        guard let l = entry.location else { return }
        let text = [l.name, l.locality, l.region, l.country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

extension Entry {
    /// Sets (or clears, with nil) one value in the `dayone:` front matter map kept from Day One imports.
    mutating func setDayOneValue(_ key: String, _ value: String?) {
        var lines: [String] = []
        if let raw = extraFrontMatter.first(where: { $0.key == "dayone" })?.raw {
            lines = raw.components(separatedBy: "\n").dropFirst().filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(key + ":") }
        }
        if let value { lines.append("  \(key): \(value)") }
        extraFrontMatter.removeAll { $0.key == "dayone" }
        if !lines.isEmpty {
            extraFrontMatter.append(RawFrontMatterField(key: "dayone", raw: (["dayone:"] + lines).joined(separator: "\n")))
        }
    }
}
