import CryptoKit
import Foundation

/// Exports entries out of Page One: one Markdown file with media, or a Day One JSON zip for round-tripping.
public struct JournalExporter: Sendable {
    public let store: JournalStore

    public init(store: JournalStore) {
        self.store = store
    }

    // MARK: Markdown

    /// Writes `<folder>/<name>.md` with every entry (oldest first) and copies media into `<folder>/attachments/`.
    /// Returns the Markdown file's URL.
    @discardableResult
    public func exportMarkdown(_ entries: [Entry], to folder: URL, name: String = "Journal") throws -> URL {
        let fm = FileManager.default
        let attachments = folder.appending(path: "attachments", directoryHint: .isDirectory)
        try fm.createDirectory(at: attachments, withIntermediateDirectories: true)
        var parts: [String] = []
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            var body = entry.body
            for link in entry.attachmentPaths {
                guard let path = entry.relativePath else { continue }
                let source = store.attachmentURL(link, forEntryAt: path)
                guard fm.fileExists(atPath: source.path) else { continue }
                let fileName = (link as NSString).lastPathComponent
                let dest = attachments.appending(path: fileName)
                if !fm.fileExists(atPath: dest.path) { try fm.copyItem(at: source, to: dest) }
            }
            // Strip a leading "# Title" line; the export adds its own heading.
            if let first = body.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first,
               first.hasPrefix("# ") {
                body = String(body.dropFirst(first.count)).trimmingCharacters(in: .newlines)
            }
            var heading = "## \(entry.title.isEmpty ? "Untitled" : entry.title)"
            var meta = [entry.date.formatted(Date.FormatStyle(date: .complete, time: .shortened, timeZone: entry.timeZone))]
            if let place = entry.location?.displayName { meta.append(place) }
            if !entry.tags.isEmpty { meta.append(entry.tags.map { "#\($0)" }.joined(separator: " ")) }
            if entry.starred { heading += " ★" }
            parts.append("\(heading)\n\n*\(meta.joined(separator: " · "))*\n\n\(body)")
        }
        let file = folder.appending(path: "\(EntryFileNaming.sanitize(name)).md")
        try Data(("# \(name)\n\n" + parts.joined(separator: "\n\n---\n\n") + "\n").utf8).write(to: file, options: .atomic)
        return file
    }

    // MARK: Day One JSON

    /// Writes a zip Day One can import (Settings > Import > Day One JSON), one JSON file per journal.
    public func exportDayOne(_ entries: [Entry], to zipURL: URL) throws {
        let writer = try ZipWriter(url: zipURL)
        var written = Set<String>()
        let byJournal = Dictionary(grouping: entries.filter { !$0.isConflictCopy }, by: \.journal)
        for (journal, journalEntries) in byJournal.sorted(by: { $0.key < $1.key }) {
            var items: [[String: Any]] = []
            for entry in journalEntries.sorted(by: { $0.date < $1.date }) {
                let (item, media) = try dayOneEntry(entry)
                items.append(item)
                for (zipPath, file) in media where !written.contains(zipPath) {
                    try writer.add(path: zipPath, file: file)
                    written.insert(zipPath)
                }
            }
            let json = try JSONSerialization.data(withJSONObject: ["metadata": ["version": "1.0"], "entries": items],
                                                  options: [.prettyPrinted, .sortedKeys])
            try writer.add(path: "\(EntryFileNaming.sanitize(journal)).json", data: json)
        }
        try writer.finish()
    }

    /// One Day One entry dictionary plus the media files it needs (zip path → source file).
    func dayOneEntry(_ entry: Entry) throws -> ([String: Any], [(String, URL)]) {
        var text = entry.body
        var photos: [[String: Any]] = [], videos: [[String: Any]] = [], audios: [[String: Any]] = [], pdfs: [[String: Any]] = []
        var media: [(String, URL)] = []
        for link in entry.attachmentPaths {
            guard let path = entry.relativePath else { continue }
            let file = store.attachmentURL(link, forEntryAt: path)
            guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { continue }
            let md5 = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let ext = file.pathExtension.lowercased()
            let identifier = Self.hexID(from: md5 + entry.id)
            let kind: String
            switch ext {
            case "mov", "mp4", "m4v": kind = "video"; videos.append(["identifier": identifier, "md5": md5, "type": ext])
            case "m4a", "mp3", "aac", "wav", "caf": kind = "audio"; audios.append(["identifier": identifier, "md5": md5, "format": ext])
            case "pdf": kind = "pdf"; pdfs.append(["identifier": identifier, "md5": md5, "type": ext])
            default: kind = "photo"; photos.append(["identifier": identifier, "md5": md5, "type": ext])
            }
            let folder = kind == "photo" ? "photos" : kind == "video" ? "videos" : kind == "audio" ? "audios" : "pdfs"
            media.append(("\(folder)/\(md5).\(ext)", file))
            let moment = kind == "photo" ? "dayone-moment://\(identifier)" : "dayone-moment:/\(kind)/\(identifier)"
            text = text.replacingOccurrences(of: "![](\(link))", with: "![](\(moment))")
                .replacingOccurrences(of: "](\(link))", with: "](\(moment))")
        }
        var item: [String: Any] = [
            "uuid": Self.hexID(from: entry.id),
            "creationDate": ISODate.utcString(entry.date),
            "modifiedDate": ISODate.utcString(entry.modified),
            "timeZone": entry.timeZone.identifier,
            "text": text,
            "starred": entry.starred,
            "isPinned": entry.pinned
        ]
        if !entry.tags.isEmpty { item["tags"] = entry.tags }
        if !photos.isEmpty { item["photos"] = photos }
        if !videos.isEmpty { item["videos"] = videos }
        if !audios.isEmpty { item["audios"] = audios }
        if !pdfs.isEmpty { item["pdfAttachments"] = pdfs }
        if let l = entry.location {
            var loc: [String: Any] = [:]
            loc["placeName"] = l.name
            loc["localityName"] = l.locality
            loc["administrativeArea"] = l.region
            loc["country"] = l.country
            loc["latitude"] = l.latitude
            loc["longitude"] = l.longitude
            item["location"] = loc.compactMapValues { $0 }
        }
        if let w = entry.weather {
            var weather: [String: Any] = [:]
            weather["temperatureCelsius"] = w.temperatureCelsius
            weather["conditionsDescription"] = w.conditions
            weather["weatherCode"] = w.code
            weather["relativeHumidity"] = w.humidity
            weather["windSpeedKPH"] = w.windKPH
            item["weather"] = weather.compactMapValues { $0 }
        }
        return (item, media)
    }

    /// Day One ids are 32 upper-case hex characters. Keep ids that already are; derive the rest stably.
    static func hexID(from value: String) -> String {
        if value.count == 32, value.allSatisfy(\.isHexDigit) { return value.uppercased() }
        return Insecure.MD5.hash(data: Data(value.utf8)).map { String(format: "%02X", $0) }.joined()
    }
}
