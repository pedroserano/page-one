import Foundation

/// A place attached to an entry. Written to front matter as the `location` map.
public struct EntryLocation: Hashable, Sendable, Codable {
    public var name: String?
    public var locality: String?
    public var region: String?
    public var country: String?
    public var latitude: Double?
    public var longitude: Double?

    public init(name: String? = nil, locality: String? = nil, region: String? = nil,
                country: String? = nil, latitude: Double? = nil, longitude: Double? = nil) {
        self.name = name
        self.locality = locality
        self.region = region
        self.country = country
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Best short label for display: place name, else locality, else coordinates.
    public var displayName: String? {
        if let name, !name.isEmpty { return name }
        if let locality, !locality.isEmpty { return locality }
        if let latitude, let longitude { return String(format: "%.4f, %.4f", latitude, longitude) }
        return nil
    }
}

/// Weather at the time and place of an entry. Written as the `weather` map.
public struct EntryWeather: Hashable, Sendable, Codable {
    public var temperatureCelsius: Double?
    public var conditions: String?
    public var code: String?
    public var humidity: Double?
    public var windKPH: Double?
    public var sunrise: Date?
    public var sunset: Date?

    public init(temperatureCelsius: Double? = nil, conditions: String? = nil, code: String? = nil,
                humidity: Double? = nil, windKPH: Double? = nil, sunrise: Date? = nil, sunset: Date? = nil) {
        self.temperatureCelsius = temperatureCelsius
        self.conditions = conditions
        self.code = code
        self.humidity = humidity
        self.windKPH = windKPH
        self.sunrise = sunrise
        self.sunset = sunset
    }
}

/// Where an entry came from, e.g. a Day One import.
public struct EntrySource: Hashable, Sendable, Codable {
    public var app: String?
    public var version: String?
    public var imported: Date?

    public init(app: String? = nil, version: String? = nil, imported: Date? = nil) {
        self.app = app
        self.version = version
        self.imported = imported
    }
}

/// One journal entry: one Markdown file with YAML front matter.
public struct Entry: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    public var date: Date
    public var timeZone: TimeZone
    public var modified: Date
    /// Journal name. The folder the file lives in is the source of truth.
    public var journal: String
    public var tags: [String]
    public var starred: Bool
    public var pinned: Bool
    public var location: EntryLocation?
    public var weather: EntryWeather?
    public var source: EntrySource?
    /// Front matter keys Page One does not understand, kept byte for byte.
    public var extraFrontMatter: [RawFrontMatterField]
    public var body: String
    /// Path of the file relative to the journal folder root, once saved.
    public var relativePath: String?
    /// False when the file on disk has no front matter yet (written outside the app).
    public var hasFrontMatter: Bool
    /// Set on a conflict copy: the id of the entry it conflicts with.
    public var conflictOf: String?

    public var isConflictCopy: Bool { conflictOf != nil }

    public init(id: String = Entry.newID(),
                date: Date = .now,
                timeZone: TimeZone = .current,
                modified: Date = .now,
                journal: String,
                tags: [String] = [],
                starred: Bool = false,
                pinned: Bool = false,
                location: EntryLocation? = nil,
                weather: EntryWeather? = nil,
                source: EntrySource? = nil,
                extraFrontMatter: [RawFrontMatterField] = [],
                body: String = "",
                relativePath: String? = nil,
                hasFrontMatter: Bool = true) {
        self.id = id
        self.date = date
        self.timeZone = timeZone
        self.modified = modified
        self.journal = journal
        self.tags = tags
        self.starred = starred
        self.pinned = pinned
        self.location = location
        self.weather = weather
        self.source = source
        self.extraFrontMatter = extraFrontMatter
        self.body = body
        self.relativePath = relativePath
        self.hasFrontMatter = hasFrontMatter
    }

    public static func newID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    /// True when the first non-empty line is a Markdown heading.
    public var hasHeading: Bool {
        for line in body.split(separator: "\n", omittingEmptySubsequences: true) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("![") { continue }
            return t.hasPrefix("#")
        }
        return false
    }

    /// First meaningful line of the body, without heading marks.
    public var title: String {
        for line in body.split(separator: "\n", omittingEmptySubsequences: true) {
            var text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("![") || text.hasPrefix("> Missing") { continue }
            while text.hasPrefix("#") { text.removeFirst() }
            // Show link text, not Markdown: "[example.com](https://…)" → "example.com"; drop emphasis marks.
            text = text.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { return String(text.prefix(80)) }
        }
        return ""
    }

    /// Plain-text preview of the body without the title line and media links.
    public var excerpt: String {
        var lines = body.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
            lines.removeFirst()
        }
        let text = lines
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("![") }
            .joined(separator: " ")
            .replacingOccurrences(of: "  ", with: " ")
        return String(text.trimmingCharacters(in: .whitespaces).prefix(240))
    }

    /// Relative paths (from the entry's folder) of every attachment the body links to.
    public var attachmentPaths: [String] {
        Entry.attachmentPaths(in: body)
    }

    nonisolated(unsafe) static let attachmentRegex = try? NSRegularExpression(pattern: #"\]\(<?(attachments/[^)>]+)>?\)"#)

    static func attachmentPaths(in body: String) -> [String] {
        guard body.contains("attachments/"), let regex = attachmentRegex else { return [] }
        let ns = body as NSString
        return regex.matches(in: body, range: NSRange(location: 0, length: ns.length)).map {
            let raw = ns.substring(with: $0.range(at: 1))
            return raw.removingPercentEncoding ?? raw
        }
    }
}
