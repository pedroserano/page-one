import Foundation

/// ISO 8601 helpers. Entry dates are written with the entry's own UTC offset.
public enum ISODate {
    public static func string(_ date: Date, timeZone: TimeZone) -> String {
        var style = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone)
        if timeZone.secondsFromGMT(for: date) == 0 && timeZone.identifier == "GMT" {
            style = Date.ISO8601FormatStyle(timeZone: .gmt)
        }
        return date.formatted(style)
    }

    public static func utcString(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .gmt))
    }

    public static func parse(_ string: String) -> Date? {
        let s = string.trimmingCharacters(in: .whitespaces)
        let styles: [Date.ISO8601FormatStyle] = [
            Date.ISO8601FormatStyle(timeZoneSeparator: .colon),
            Date.ISO8601FormatStyle(),
            Date.ISO8601FormatStyle(includingFractionalSeconds: true),
            Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: true)
        ]
        for style in styles {
            if let date = try? style.parse(s) { return date }
        }
        // Date only, or "YYYY-MM-DD HH:mm" as people type it in Obsidian.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: s) { return date }
        }
        return nil
    }
}

/// Converts entries to and from Markdown files with YAML front matter.
public enum EntryCodec {
    static let knownKeys: Set<String> = [
        "id", "date", "timezone", "modified", "tags", "starred", "pinned", "location", "weather", "source", "conflict_of"
    ]

    // MARK: Encode

    public static func encode(_ entry: Entry) -> String {
        var fields: [YAMLField] = [
            YAMLField("id", .scalar(entry.id)),
            YAMLField("date", .plain(ISODate.string(entry.date, timeZone: entry.timeZone))),
            YAMLField("timezone", .scalar(entry.timeZone.identifier)),
            YAMLField("modified", .plain(ISODate.utcString(entry.modified)))
        ]
        if !entry.tags.isEmpty { fields.append(YAMLField("tags", .list(entry.tags))) }
        if entry.starred { fields.append(YAMLField("starred", .plain("true"))) }
        if entry.pinned { fields.append(YAMLField("pinned", .plain("true"))) }
        if let location = entry.location {
            var map: [YAMLField] = []
            if let v = location.name { map.append(YAMLField("name", .scalar(v))) }
            if let v = location.locality { map.append(YAMLField("locality", .scalar(v))) }
            if let v = location.region { map.append(YAMLField("region", .scalar(v))) }
            if let v = location.country { map.append(YAMLField("country", .scalar(v))) }
            if let v = location.latitude { map.append(YAMLField("lat", .plain(number(v)))) }
            if let v = location.longitude { map.append(YAMLField("lon", .plain(number(v)))) }
            if !map.isEmpty { fields.append(YAMLField("location", .map(map))) }
        }
        if let weather = entry.weather {
            var map: [YAMLField] = []
            if let v = weather.temperatureCelsius { map.append(YAMLField("temp_c", .plain(number(v)))) }
            if let v = weather.conditions { map.append(YAMLField("conditions", .scalar(v))) }
            if let v = weather.code { map.append(YAMLField("code", .scalar(v))) }
            if let v = weather.humidity { map.append(YAMLField("humidity", .plain(number(v)))) }
            if let v = weather.windKPH { map.append(YAMLField("wind_kph", .plain(number(v)))) }
            if let v = weather.sunrise { map.append(YAMLField("sunrise", .plain(ISODate.string(v, timeZone: entry.timeZone)))) }
            if let v = weather.sunset { map.append(YAMLField("sunset", .plain(ISODate.string(v, timeZone: entry.timeZone)))) }
            if !map.isEmpty { fields.append(YAMLField("weather", .map(map))) }
        }
        if let source = entry.source {
            var map: [YAMLField] = []
            if let v = source.app { map.append(YAMLField("app", .scalar(v))) }
            if let v = source.version { map.append(YAMLField("version", .scalar(v))) }
            if let v = source.imported {
                map.append(YAMLField("imported", .plain(v.formatted(Date.ISO8601FormatStyle(timeZone: entry.timeZone).year().month().day()))))
            }
            if !map.isEmpty { fields.append(YAMLField("source", .map(map))) }
        }
        if let original = entry.conflictOf {
            fields.append(YAMLField("conflict_of", .scalar(original)))
        }
        var lines = fields.map(FrontMatter.render)
        lines += entry.extraFrontMatter.map(\.raw)
        // Files always end in exactly one extra newline; decode removes it again.
        return "---\n" + lines.joined(separator: "\n") + "\n---\n\n" + entry.body + "\n"
    }

    static func number(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int(value)) }
        return String(value)
    }

    // MARK: Decode

    /// Builds an entry from a file's text. Files without front matter still load:
    /// their id is derived from the path and their date from the file name or file dates.
    public static func decode(_ text: String,
                              relativePath: String,
                              journal: String,
                              fileCreated: Date? = nil,
                              fileModified: Date? = nil) -> Entry {
        var (yaml, body) = FrontMatter.split(text)
        if yaml != nil, body.hasSuffix("\n") { body.removeLast() }
        var entry = Entry(id: stableID(for: relativePath),
                          date: dateFromFileName(relativePath) ?? fileCreated ?? fileModified ?? .now,
                          modified: fileModified ?? .now,
                          journal: journal,
                          body: body,
                          relativePath: relativePath,
                          hasFrontMatter: yaml != nil)
        guard let yaml else { return entry }

        var timeZoneName: String?
        for field in FrontMatter.parse(yaml) {
            guard knownKeys.contains(field.key) else {
                entry.extraFrontMatter.append(RawFrontMatterField(key: field.key, raw: field.raw))
                continue
            }
            switch field.key {
            case "id":
                if let v = field.value.stringValue, !v.isEmpty { entry.id = v }
            case "date":
                if let v = field.value.stringValue, let d = ISODate.parse(v) { entry.date = d }
            case "timezone":
                timeZoneName = field.value.stringValue
            case "modified":
                if let v = field.value.stringValue, let d = ISODate.parse(v) { entry.modified = d }
            case "tags":
                switch field.value {
                case .list(let items): entry.tags = items
                case .scalar(let s), .plain(let s):
                    entry.tags = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                default: break
                }
            case "conflict_of":
                if let v = field.value.stringValue, !v.isEmpty { entry.conflictOf = v }
            case "starred":
                entry.starred = bool(field.value)
            case "pinned":
                entry.pinned = bool(field.value)
            case "location":
                let m = mapValues(field.value)
                entry.location = EntryLocation(name: m["name"], locality: m["locality"], region: m["region"],
                                               country: m["country"], latitude: m["lat"].flatMap(Double.init),
                                               longitude: m["lon"].flatMap(Double.init))
            case "weather":
                let m = mapValues(field.value)
                entry.weather = EntryWeather(temperatureCelsius: m["temp_c"].flatMap(Double.init),
                                             conditions: m["conditions"], code: m["code"],
                                             humidity: m["humidity"].flatMap(Double.init),
                                             windKPH: m["wind_kph"].flatMap(Double.init),
                                             sunrise: m["sunrise"].flatMap(ISODate.parse),
                                             sunset: m["sunset"].flatMap(ISODate.parse))
            case "source":
                let m = mapValues(field.value)
                entry.source = EntrySource(app: m["app"], version: m["version"], imported: m["imported"].flatMap(ISODate.parse))
            default:
                break
            }
        }
        if let timeZoneName, let tz = TimeZone(identifier: timeZoneName) {
            entry.timeZone = tz
        }
        return entry
    }

    static func bool(_ value: YAMLValue) -> Bool {
        ["true", "yes", "on", "1"].contains(value.stringValue?.lowercased() ?? "")
    }

    static func mapValues(_ value: YAMLValue) -> [String: String] {
        guard case .map(let fields) = value else { return [:] }
        var result: [String: String] = [:]
        for field in fields { result[field.key] = field.value.stringValue }
        return result
    }

    /// Stable id for a file that has no `id` yet, so it keeps its identity across launches.
    static func stableID(for relativePath: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in relativePath.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return "file-" + String(hash, radix: 16)
    }

    /// Reads "YYYY-MM-DD HHmm" or "YYYY-MM-DD" from the start of a file name.
    static func dateFromFileName(_ relativePath: String) -> Date? {
        let name = (relativePath as NSString).lastPathComponent
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        if name.count >= 15 {
            formatter.dateFormat = "yyyy-MM-dd HHmm"
            if let d = formatter.date(from: String(name.prefix(15))) { return d }
        }
        if name.count >= 10 {
            formatter.dateFormat = "yyyy-MM-dd"
            if let d = formatter.date(from: String(name.prefix(10))) { return d }
        }
        return nil
    }
}
