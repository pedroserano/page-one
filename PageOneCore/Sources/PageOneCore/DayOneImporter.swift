import Foundation

public enum DayOneImportError: LocalizedError {
    case noJournalsFound
    case unreadableJournal(String)

    public var errorDescription: String? {
        switch self {
        case .noJournalsFound:
            return "No Day One journals were found. Export from Day One with Settings > Import/Export > Export Day One JSON."
        case .unreadableJournal(let name):
            return "The journal file \u{201C}\(name)\u{201D} could not be read."
        }
    }
}

/// One journal JSON file inside a Day One export.
public struct DayOneJournalSummary: Sendable, Hashable, Identifiable {
    public var id: String { name }
    public let name: String
    public let fileURL: URL
    public let entryCount: Int
    public let mediaCount: Int
    public let firstDate: Date?
    public let lastDate: Date?
}

/// An unpacked Day One JSON export. Deletes its temporary folder when released.
public final class DayOneArchive: Sendable {
    public let folder: URL
    public let journals: [DayOneJournalSummary]
    let ownsFolder: Bool

    /// Unzips a Day One export into a temporary folder and scans it.
    public static func open(zipURL: URL) throws -> DayOneArchive {
        let temp = FileManager.default.temporaryDirectory
            .appending(path: "PageOneImport-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try ZipReader(url: zipURL).extractAll(to: temp)
            return try DayOneArchive(folder: temp, ownsFolder: true)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    /// Scans an already-unzipped export folder.
    public convenience init(folder: URL) throws {
        try self.init(folder: folder, ownsFolder: false)
    }

    init(folder: URL, ownsFolder: Bool) throws {
        self.folder = folder
        self.ownsFolder = ownsFolder
        var summaries: [DayOneJournalSummary] = []
        for url in Self.journalFiles(in: folder) {
            let entries = try Self.loadEntries(from: url)
            let dates = entries.compactMap { ($0["creationDate"] as? String).flatMap(ISODate.parse) }
            let media = entries.reduce(0) { total, e in
                total + DayOneImporter.mediaKeys.reduce(0) { $0 + ((e[$1] as? [Any])?.count ?? 0) }
            }
            summaries.append(DayOneJournalSummary(name: url.deletingPathExtension().lastPathComponent, fileURL: url,
                                                  entryCount: entries.count, mediaCount: media,
                                                  firstDate: dates.min(), lastDate: dates.max()))
        }
        guard !summaries.isEmpty else { throw DayOneImportError.noJournalsFound }
        journals = summaries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    deinit {
        if ownsFolder { try? FileManager.default.removeItem(at: folder) }
    }

    static func journalFiles(in folder: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles]) else { return [] }
        var result: [URL] = []
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "json" {
            if url.path.contains("__MACOSX") { continue }
            result.append(url)
        }
        return result
    }

    static func loadEntries(from url: URL) throws -> [[String: Any]] {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["entries"] as? [[String: Any]] else {
            throw DayOneImportError.unreadableJournal(url.lastPathComponent)
        }
        return entries
    }
}

public struct DayOneImportOptions: Sendable {
    /// Day One journal name → Page One journal name. Unmapped journals keep their name.
    public var journalNames: [String: String] = [:]
    /// Day One journals to leave out.
    public var skippedJournals: Set<String> = []
    /// When an entry was imported before, replace it if Day One's copy is newer.
    public var updateIfNewer: Bool = true

    public init(journalNames: [String: String] = [:], skippedJournals: Set<String> = [], updateIfNewer: Bool = true) {
        self.journalNames = journalNames
        self.skippedJournals = skippedJournals
        self.updateIfNewer = updateIfNewer
    }
}

public struct DayOneImportReport: Sendable {
    public var imported = 0
    public var updated = 0
    public var skipped = 0
    public var mediaCopied = 0
    public var missingMedia = 0
    public var perJournal: [String: Int] = [:]
    public var warnings: [String] = []
    public var errors: [String] = []
    public var reportURL: URL?

    public var markdown: String {
        var lines = ["# Day One import", "",
                     "- Imported: \(imported)", "- Updated: \(updated)", "- Skipped (already imported): \(skipped)",
                     "- Media copied: \(mediaCopied)", "- Missing media: \(missingMedia)", ""]
        if !perJournal.isEmpty {
            lines.append("## Journals")
            lines += perJournal.sorted { $0.key < $1.key }.map { "- \($0.key): \($0.value) entries" }
            lines.append("")
        }
        if !warnings.isEmpty { lines.append("## Warnings"); lines += warnings.map { "- \($0)" }; lines.append("") }
        if !errors.isEmpty { lines.append("## Errors"); lines += errors.map { "- \($0)" }; lines.append("") }
        return lines.joined(separator: "\n")
    }
}

/// Converts a Day One JSON export into Page One Markdown files and attachments.
public struct DayOneImporter: Sendable {
    public let store: JournalStore

    static let mediaKeys = ["photos", "videos", "audios", "pdfAttachments"]

    public init(store: JournalStore) {
        self.store = store
    }

    /// Imports the selected journals. Safe to run again: entries already imported are skipped
    /// (or updated when Day One's copy is newer).
    public func importArchive(_ archive: DayOneArchive,
                              options: DayOneImportOptions = DayOneImportOptions(),
                              progress: (@Sendable (_ done: Int, _ total: Int) -> Void)? = nil) throws -> DayOneImportReport {
        var report = DayOneImportReport()
        let media = MediaIndex(folder: archive.folder)
        var existing: [String: Entry] = [:]
        for entry in (try? store.loadEntries()) ?? [] { existing[entry.id] = entry }

        let selected = archive.journals.filter { !options.skippedJournals.contains($0.name) }
        let total = selected.reduce(0) { $0 + $1.entryCount }
        var done = 0
        let importDate = Date()

        for journal in selected {
            let target = EntryFileNaming.sanitize(options.journalNames[journal.name] ?? journal.name)
            let journalName = target.isEmpty ? "Journal" : target
            let rawEntries: [[String: Any]]
            do {
                rawEntries = try DayOneArchive.loadEntries(from: journal.fileURL)
            } catch {
                report.errors.append("\(journal.name): \(error.localizedDescription)")
                continue
            }
            for raw in rawEntries {
                defer {
                    done += 1
                    progress?(done, total)
                }
                do {
                    var entry = try makeEntry(from: raw, journal: journalName, importDate: importDate)
                    if let previous = existing[entry.id] {
                        guard options.updateIfNewer, entry.modified > previous.modified, let path = previous.relativePath else {
                            report.skipped += 1
                            continue
                        }
                        removeAttachments(of: previous)
                        entry.relativePath = path
                        report.updated += 1
                    } else {
                        entry.relativePath = store.plannedRelativePath(for: entry)
                        report.imported += 1
                    }
                    let path = entry.relativePath!
                    entry.body = try attachMedia(raw: raw, text: entry.body, entry: entry, path: path, media: media, report: &report)
                    try store.write(entry, to: path)
                    try? FileManager.default.setAttributes([.creationDate: entry.date, .modificationDate: entry.modified],
                                                           ofItemAtPath: store.url(for: path).path)
                    existing[entry.id] = entry
                    report.perJournal[journalName, default: 0] += 1
                } catch {
                    let id = raw["uuid"] as? String ?? "unknown"
                    report.errors.append("Entry \(id): \(error.localizedDescription)")
                }
            }
        }

        let stamp = importDate.formatted(Date.VerbatimFormatStyle(
            format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
            timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        report.reportURL = try? store.writeReport(named: "import-\(stamp).md", contents: report.markdown)
        return report
    }

    // MARK: - Entry mapping

    func makeEntry(from raw: [String: Any], journal: String, importDate: Date) throws -> Entry {
        let id = (raw["uuid"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Entry.newID()
        let date = (raw["creationDate"] as? String).flatMap(ISODate.parse) ?? importDate
        let modified = (raw["modifiedDate"] as? String).flatMap(ISODate.parse) ?? date
        let timeZone = (raw["timeZone"] as? String).flatMap(TimeZone.init(identifier:)) ?? .current

        var entry = Entry(id: id, date: date, timeZone: timeZone, modified: modified, journal: journal,
                          tags: raw["tags"] as? [String] ?? [],
                          starred: raw["starred"] as? Bool ?? false,
                          pinned: raw["isPinned"] as? Bool ?? false,
                          source: EntrySource(app: "Day One", imported: importDate),
                          body: Self.unescapeDayOneMarkdown(raw["text"] as? String ?? ""))

        if let loc = raw["location"] as? [String: Any] {
            let region = loc["region"] as? [String: Any]
            let center = region?["center"] as? [String: Any]
            entry.location = EntryLocation(name: loc["placeName"] as? String,
                                           locality: loc["localityName"] as? String,
                                           region: loc["administrativeArea"] as? String,
                                           country: loc["country"] as? String,
                                           latitude: Self.double(loc["latitude"] ?? center?["latitude"]),
                                           longitude: Self.double(loc["longitude"] ?? center?["longitude"]))
        }
        if let w = raw["weather"] as? [String: Any] {
            entry.weather = EntryWeather(temperatureCelsius: Self.double(w["temperatureCelsius"]),
                                         conditions: w["conditionsDescription"] as? String,
                                         code: w["weatherCode"] as? String,
                                         humidity: Self.double(w["relativeHumidity"]),
                                         windKPH: Self.double(w["windSpeedKPH"]),
                                         sunrise: (w["sunriseDate"] as? String).flatMap(ISODate.parse),
                                         sunset: (w["sunsetDate"] as? String).flatMap(ISODate.parse))
        }
        if let extra = Self.dayOneExtras(raw) { entry.extraFrontMatter.append(extra) }
        return entry
    }

    /// Day One fields Page One does not show yet, kept under a `dayone:` map so nothing is lost.
    static func dayOneExtras(_ raw: [String: Any]) -> RawFrontMatterField? {
        var map: [YAMLField] = []
        func add(_ key: String, _ value: Any?) {
            guard let value else { return }
            switch value {
            case let s as String where !s.isEmpty: map.append(YAMLField(key, .scalar(s)))
            case let n as NSNumber: map.append(YAMLField(key, .plain(n.stringValue)))
            default: break
            }
        }
        add("device", raw["creationDevice"])
        add("device_type", raw["creationDeviceType"])
        add("os", raw["creationOSName"])
        add("all_day", raw["isAllDay"])
        add("editing_time", raw["editingTime"])
        if let activity = raw["userActivity"] as? [String: Any] {
            add("activity", activity["activityName"])
            add("step_count", activity["stepCount"])
        }
        if let music = raw["music"] as? [String: Any] {
            add("music_artist", music["artist"])
            add("music_track", music["track"])
        }
        guard !map.isEmpty else { return nil }
        return RawFrontMatterField(key: "dayone", raw: FrontMatter.render(YAMLField("dayone", .map(map))))
    }

    static func double(_ value: Any?) -> Double? {
        switch value {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    // MARK: - Media

    struct Moment {
        let identifier: String
        let kind: String
        let md5: String?
        let ext: String?
    }

    /// Copies each referenced photo, video, audio clip and PDF into `attachments/`
    /// and rewrites `dayone-moment://` links to relative Markdown links.
    func attachMedia(raw: [String: Any], text: String, entry: Entry, path: String,
                     media: MediaIndex, report: inout DayOneImportReport) throws -> String {
        var moments: [String: Moment] = [:]
        var order: [String] = []
        for key in Self.mediaKeys {
            let kind = key == "photos" ? "photo" : key == "videos" ? "video" : key == "audios" ? "audio" : "pdf"
            for item in raw[key] as? [[String: Any]] ?? [] {
                guard let identifier = item["identifier"] as? String else { continue }
                let ext = (item["type"] as? String) ?? (item["format"] as? String)
                moments[identifier] = Moment(identifier: identifier, kind: kind, md5: item["md5"] as? String, ext: ext)
                order.append(identifier)
            }
        }

        var linked: [String: String] = [:]   // identifier → attachment link
        func link(for moment: Moment) -> String? {
            if let existing = linked[moment.identifier] { return existing }
            guard let md5 = moment.md5, let file = media.file(md5: md5) else { return nil }
            let ext = file.pathExtension.isEmpty ? (moment.ext ?? "bin") : file.pathExtension
            guard let result = try? store.addAttachment(copying: file, to: path, date: entry.date,
                                                        timeZone: entry.timeZone, ext: ext) else { return nil }
            report.mediaCopied += 1
            linked[moment.identifier] = result
            return result
        }

        let pattern = #"!\[([^\]]*)\]\(dayone-moment:/*(?:(photo|video|audio|pdf|sketch)/)?([A-Za-z0-9_-]+)\)"#
        let regex = try NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        var output = text as NSString
        var referenced = Set<String>()
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let alt = ns.substring(with: match.range(at: 1))
            let kindHint = match.range(at: 2).location == NSNotFound ? "photo" : ns.substring(with: match.range(at: 2))
            let identifier = ns.substring(with: match.range(at: 3))
            referenced.insert(identifier)
            let moment = moments[identifier] ?? Moment(identifier: identifier, kind: kindHint, md5: nil, ext: nil)
            let replacement: String
            if let target = link(for: moment) {
                replacement = Self.markdownLink(kind: moment.kind, alt: alt, target: target)
            } else {
                report.missingMedia += 1
                report.warnings.append("Missing \(moment.kind) \(identifier) in entry \(entry.id)")
                replacement = "\n> Missing \(moment.kind) (Day One id \(identifier))\n"
            }
            output = output.replacingCharacters(in: match.range, with: replacement) as NSString
        }

        // Media listed on the entry but never placed in its text goes at the end.
        var result = output as String
        for identifier in order where !referenced.contains(identifier) {
            guard let moment = moments[identifier] else { continue }
            if let target = link(for: moment) {
                result += "\n\n" + Self.markdownLink(kind: moment.kind, alt: "", target: target)
            } else {
                report.missingMedia += 1
                report.warnings.append("Missing \(moment.kind) \(identifier) in entry \(entry.id)")
            }
        }
        return result
    }

    static func markdownLink(kind: String, alt: String, target: String) -> String {
        switch kind {
        case "photo", "video", "sketch": return "![\(alt)](\(target))"
        case "audio": return "[\(alt.isEmpty ? "Audio recording" : alt)](\(target))"
        default: return "[\(alt.isEmpty ? "PDF" : alt)](\(target))"
        }
    }

    func removeAttachments(of entry: Entry) {
        guard let path = entry.relativePath else { return }
        for link in entry.attachmentPaths {
            try? FileManager.default.removeItem(at: store.attachmentURL(link, forEntryAt: path))
        }
    }

    // MARK: - Markdown clean-up

    /// Day One backslash-escapes punctuation in its Markdown. Remove escapes that are not needed,
    /// but keep the ones that stop text from turning into lists, headings or links.
    static func unescapeDayOneMarkdown(_ text: String) -> String {
        let removable: Set<Character> = [".", "!", "(", ")", ",", ":", ";", "?", "'", "\"", "=", "/", "&", "%", "$", "@", "{", "}", "~", "-", "+"]
        var out = ""
        out.reserveCapacity(text.count)
        let chars = Array(text)
        var i = 0
        var lineStart = true          // only whitespace so far on this line
        var digitsOnly = true         // only digits (after indentation) so far on this line
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count, removable.contains(chars[i + 1]) {
                let next = chars[i + 1]
                let following: Character? = i + 2 < chars.count ? chars[i + 2] : nil
                var keep = false
                switch next {
                case "-", "+": keep = lineStart
                case ".": keep = digitsOnly && !lineStart
                case "!": keep = following == "["
                case "(": keep = out.last == "]"
                default: keep = false
                }
                if keep { out.append("\\") }
                out.append(next)
                i += 2
                lineStart = false
                digitsOnly = false
                continue
            }
            out.append(c)
            if c == "\n" {
                lineStart = true
                digitsOnly = true
            } else if c == " " || c == "\t" {
                if !lineStart { digitsOnly = false }
            } else {
                lineStart = false
                if !c.isNumber { digitsOnly = false }
            }
            i += 1
        }
        return out
    }
}

/// Finds exported media files by MD5, whatever folder or extension they ended up with.
struct MediaIndex: Sendable {
    private let files: [String: URL]

    init(folder: URL) {
        var files: [String: URL] = [:]
        for name in ["photos", "videos", "audios", "pdfs", "sketches"] {
            let dir = folder.appending(path: name, directoryHint: .isDirectory)
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for url in items {
                files[url.deletingPathExtension().lastPathComponent.lowercased()] = url
            }
        }
        self.files = files
    }

    func file(md5: String) -> URL? {
        files[md5.lowercased()]
    }
}
