import Foundation
import PageOneCore

public enum ToolError: LocalizedError {
    case noFolder
    case notFound(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .noFolder:
            return "No journal folder found. Pass --folder, set PAGEONE_FOLDER, or run `pageone config set-folder <path>`."
        case .notFound(let what): return "Not found: \(what)"
        case .invalid(let detail): return detail
        }
    }
}

/// Finds the journal folder for command-line and MCP use (they can't read the app's sandboxed bookmark).
/// Order: explicit path → `PAGEONE_FOLDER` → `~/.config/pageone/config.json` → the app's default folder.
public enum JournalLocator {
    public static var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/pageone/config.json")
    }

    public static func resolve(explicit: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> URL {
        let fm = FileManager.default
        func existing(_ path: String) -> URL? {
            let expanded = (path as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: expanded, isDirectory: &isDirectory) && isDirectory.boolValue ? URL(fileURLWithPath: expanded) : nil
        }
        if let explicit { if let url = existing(explicit) { return url }; throw ToolError.invalid("Folder doesn't exist: \(explicit)") }
        if let env = environment["PAGEONE_FOLDER"], let url = existing(env) { return url }
        if let data = try? Data(contentsOf: configURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let path = json["folder"] as? String, let url = existing(path) { return url }
        let home = fm.homeDirectoryForCurrentUser.path
        for candidate in ["\(home)/Library/Containers/app.pageone.journal/Data/Documents/Page One",
                          "\(home)/Library/Mobile Documents/iCloud~app~pageone~journal/Documents",
                          "\(home)/Documents/Page One"] {
            if let url = existing(candidate) { return url }
        }
        throw ToolError.noFolder
    }

    public static func saveDefault(_ path: String) throws {
        let expanded = (path as NSString).expandingTildeInPath
        try FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: ["folder": expanded], options: [.prettyPrinted])
        try data.write(to: configURL, options: .atomic)
    }
}

/// Everything the CLI and the MCP server can do to a journal. Pure file operations through `JournalStore`.
public struct JournalTools: Sendable {
    public let store: JournalStore

    public init(store: JournalStore) {
        self.store = store
    }

    public init(folder: String? = nil) throws {
        store = JournalStore(root: try JournalLocator.resolve(explicit: folder))
    }

    // MARK: Reading

    public func entries() throws -> [Entry] {
        try store.loadEntries().filter { !$0.isConflictCopy }.sorted { $0.date > $1.date }
    }

    public func journals() throws -> [(name: String, count: Int)] {
        let all = try entries()
        return try store.journals().map { name in (name, all.filter { $0.journal == name }.count) }
    }

    public struct Search: Sendable {
        public var text: String?
        public var journal: String?
        public var tags: [String] = []
        public var starred: Bool?
        public var from: Date?
        public var to: Date?
        public var limit = 20

        public init(text: String? = nil, journal: String? = nil, tags: [String] = [], starred: Bool? = nil,
                    from: Date? = nil, to: Date? = nil, limit: Int = 20) {
            self.text = text; self.journal = journal; self.tags = tags; self.starred = starred
            self.from = from; self.to = to; self.limit = limit
        }
    }

    public func search(_ search: Search) throws -> [Entry] {
        let query = EntryQuery(text: search.text ?? "", journal: search.journal, tags: search.tags,
                               starredOnly: search.starred == true, from: search.from, to: search.to)
        return Array(EntrySearch.filter(try entries(), query).prefix(max(1, search.limit)))
    }

    /// Finds an entry by id, or by a unique id prefix (handy on the command line).
    public func entry(id: String) throws -> Entry {
        let all = try entries()
        if let exact = all.first(where: { $0.id == id }) { return exact }
        let matches = all.filter { $0.id.lowercased().hasPrefix(id.lowercased()) }
        guard matches.count == 1 else { throw ToolError.notFound(matches.isEmpty ? "entry \(id)" : "\(matches.count) entries start with \(id)") }
        return matches[0]
    }

    public func onThisDay(_ date: Date = .now) throws -> [Entry] {
        EntrySearch.onThisDay(try entries(), date: date)
    }

    public func tags() throws -> [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for entry in try entries() { for tag in entry.tags { counts[tag, default: 0] += 1 } }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map { ($0.key, $0.value) }
    }

    public func stats(year: Int = Calendar.current.component(.year, from: .now)) throws -> JournalStats {
        StatsCalculator.stats(try entries(), year: year)
    }

    public func templates() -> [EntryTemplate] {
        store.templates()
    }

    // MARK: Writing

    public struct NewEntry: Sendable {
        public var body: String
        public var journal: String?
        public var tags: [String] = []
        public var date: Date?
        public var timeZone: TimeZone?
        public var starred = false
        public var pinned = false
        public var attachments: [URL] = []
        public var latitude: Double?
        public var longitude: Double?
        public var place: String?
        public var template: String?

        public init(body: String) { self.body = body }
    }

    public func create(_ new: NewEntry) throws -> Entry {
        var body = new.body
        var tags = new.tags
        var journal = new.journal
        var extra: [RawFrontMatterField] = []
        if let name = new.template {
            guard let template = store.templates().first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ToolError.notFound("template \(name)")
            }
            let rendered = template.render(date: new.date ?? .now)
            body = body.isEmpty ? rendered : rendered + "\n\n" + body
            tags = Array(Set(tags + template.tags))
            journal = journal ?? template.journal
            extra.append(RawFrontMatterField(key: "template", raw: FrontMatter.render(YAMLField("template", .scalar(template.name)))))
        }
        let journals = try store.journals()
        let target = journal ?? journals.first ?? "Journal"
        if !journals.contains(target) { try store.createJournal(named: target) }
        var entry = Entry(date: new.date ?? .now, timeZone: new.timeZone ?? .current, journal: target,
                          tags: tags, starred: new.starred, pinned: new.pinned, extraFrontMatter: extra, body: body)
        if new.latitude != nil || new.place != nil {
            entry.location = EntryLocation(name: new.place, latitude: new.latitude, longitude: new.longitude)
        }
        entry = try store.save(entry)
        if !new.attachments.isEmpty, let path = entry.relativePath {
            for file in new.attachments {
                guard FileManager.default.fileExists(atPath: file.path) else { throw ToolError.notFound("attachment \(file.path)") }
                let link = try store.addAttachment(copying: file, to: path, date: entry.date, timeZone: entry.timeZone)
                let visual = ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "mov", "mp4", "m4v"].contains(file.pathExtension.lowercased())
                entry.body += (entry.body.isEmpty ? "" : "\n\n") + (visual ? "![](\(link))" : "[\(file.lastPathComponent)](\(link))")
            }
            entry = try store.save(entry)
        }
        return entry
    }

    public func append(id: String, text: String) throws -> Entry {
        var entry = try entry(id: id)
        entry.body = entry.body.isEmpty ? text : entry.body + "\n\n" + text
        entry.modified = .now
        return try store.save(entry)
    }

    public struct Update: Sendable {
        public var body: String?
        public var addTags: [String] = []
        public var removeTags: [String] = []
        public var starred: Bool?
        public var pinned: Bool?
        public var journal: String?
        public var date: Date?

        public init() {}
    }

    public func update(id: String, _ change: Update) throws -> Entry {
        var entry = try entry(id: id)
        if let body = change.body { entry.body = body }
        entry.tags = entry.tags.filter { !change.removeTags.contains($0) }
        for tag in change.addTags where !entry.tags.contains(tag) { entry.tags.append(tag) }
        if let starred = change.starred { entry.starred = starred }
        if let pinned = change.pinned { entry.pinned = pinned }
        if let journal = change.journal {
            if try !store.journals().contains(journal) { try store.createJournal(named: journal) }
            entry.journal = journal
        }
        if let date = change.date { entry.date = date }
        entry.modified = .now
        return try store.save(entry)
    }

    /// Moves an entry to its journal's `.trash` (restorable in the app for 30 days).
    public func trash(id: String) throws -> Entry {
        let entry = try entry(id: id)
        try store.trash(entry)
        return entry
    }

    public func importDayOne(zip: URL) throws -> DayOneImportReport {
        try DayOneImporter(store: store).importArchive(try DayOneArchive.open(zipURL: zip))
    }

    public func export(_ entries: [Entry], format: String, to url: URL) throws {
        switch format.lowercased() {
        case "markdown", "md":
            try JournalExporter(store: store).exportMarkdown(entries, to: url, name: "Page One Export")
        case "dayone", "json", "day-one":
            try JournalExporter(store: store).exportDayOne(entries, to: url)
        default:
            throw ToolError.invalid("Unknown export format \(format). Use markdown or dayone.")
        }
    }

    // MARK: Shapes for JSON output

    public static func summary(_ entry: Entry) -> [String: Any] {
        var result: [String: Any] = [
            "id": entry.id,
            "title": entry.title.isEmpty ? "Untitled" : entry.title,
            "date": ISODate.string(entry.date, timeZone: entry.timeZone),
            "journal": entry.journal,
            "excerpt": String(entry.excerpt.prefix(200)),
            "starred": entry.starred,
            "pinned": entry.pinned
        ]
        if !entry.tags.isEmpty { result["tags"] = entry.tags }
        if let place = entry.location?.displayName { result["place"] = place }
        if let path = entry.relativePath { result["path"] = path }
        return result
    }

    public static func detail(_ entry: Entry) -> [String: Any] {
        var result = summary(entry)
        result["text"] = entry.body
        result["timeZone"] = entry.timeZone.identifier
        result["modified"] = ISODate.utcString(entry.modified)
        if !entry.attachmentPaths.isEmpty { result["attachments"] = entry.attachmentPaths }
        if let w = entry.weather {
            var weather: [String: Any] = [:]
            weather["temperatureCelsius"] = w.temperatureCelsius
            weather["conditions"] = w.conditions
            result["weather"] = weather.compactMapValues { $0 }
        }
        if let l = entry.location, let lat = l.latitude, let lon = l.longitude {
            result["coordinate"] = [lat, lon]
        }
        result.removeValue(forKey: "excerpt")
        return result
    }

    public static func stats(_ s: JournalStats) -> [String: Any] {
        ["year": s.year, "entries": s.entries, "words": s.words, "media": s.media, "daysJournaled": s.daysJournaled,
         "currentStreak": s.currentStreak, "longestStreak": s.longestStreak, "entriesByMonth": s.entriesByMonth]
    }
}
