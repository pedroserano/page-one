import Foundation
import PageOneCore
import PageOneTools

// pageone — command-line access to a Page One journal, modelled on Day One's `dayone2` CLI.

let usage = """
Usage: pageone [--folder <path>] <command> [options]

Commands:
  new [text]                 Create an entry (reads text from stdin when none is given)
      -j, --journal <name>       Journal (created if missing)
      -t, --tags <tag>...        Tags
      -a, --attachments <file>...  Photos, videos, audio or files to attach
      -d, --date <date>          "2026-11-21 14:40" or ISO 8601 (default: now)
      -z, --time-zone <id>       e.g. America/New_York (default: this Mac's)
      -s, --starred              Mark as starred
      -p, --pinned               Pin to top
          --coordinate <lat> <lon>  Location
          --place <name>         Place name
          --template <name>      Start from a template
  list [-n <count>] [-j <journal>] [--starred]     Recent entries
  search <words> [-j <journal>] [-t <tag>...] [-n <count>]
  show <id>                  Print an entry's Markdown (id or unique prefix)
  append <id> [text]         Add text to an entry (stdin when no text)
  tag <id> [--add <tag>...] [--remove <tag>...]
  star <id> | unstar <id> | pin <id> | unpin <id>
  trash <id>                 Move an entry to its journal's trash
  journals | tags | templates
  on-this-day [date]
  stats [year]
  export <markdown|dayone> <output path> [-j <journal>]
  import <Day One JSON export.zip>
  mcp [--read-only]          Run the MCP server on stdio for AI assistants
  config set-folder <path> | config show

Global options:
  -f, --folder <path>        Journal folder (or set PAGEONE_FOLDER)
      --json                 Machine-readable output
  -h, --help                 This help
"""

struct Arguments {
    var positional: [String] = []
    var options: [String: [String]] = [:]
    var flags: Set<String> = []

    static let aliases = ["-j": "journal", "-t": "tags", "-a": "attachments", "-d": "date", "-z": "time-zone",
                          "-s": "starred", "-p": "pinned", "-n": "count", "-f": "folder", "-h": "help"]
    static let flagNames: Set<String> = ["starred", "pinned", "json", "help", "read-only"]
    static let multiValue: Set<String> = ["tags", "attachments", "add", "remove"]

    init(_ raw: [String]) {
        var i = 0
        while i < raw.count {
            let arg = raw[i]
            let name: String? = arg.hasPrefix("--") ? String(arg.dropFirst(2)) : Self.aliases[arg]
            guard let name else { positional.append(arg); i += 1; continue }
            if Self.flagNames.contains(name) { flags.insert(name); i += 1; continue }
            i += 1
            var values: [String] = []
            if name == "coordinate" {
                values = Array(raw[i..<min(i + 2, raw.count)])   // two numbers, possibly negative
                i += values.count
            } else if Self.multiValue.contains(name) {
                while i < raw.count, !(raw[i].hasPrefix("-") && raw[i].count > 1 && Double(raw[i]) == nil) {
                    values.append(raw[i]); i += 1
                }
            } else if i < raw.count {
                values = [raw[i]]; i += 1
            }
            options[name, default: []] += values
        }
    }

    func value(_ name: String) -> String? { options[name]?.first }
    func values(_ name: String) -> [String] { options[name] ?? [] }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("pageone: \(message)\n".utf8))
    exit(1)
}

func printJSON(_ object: Any) {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    print(String(data: data, encoding: .utf8) ?? "")
}

func readStdin() -> String {
    guard isatty(fileno(stdin)) == 0 else { return "" }
    return String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8)?
        .trimmingCharacters(in: .newlines) ?? ""
}

func printEntries(_ entries: [Entry], json: Bool) {
    if json { printJSON(entries.map(JournalTools.summary)); return }
    if entries.isEmpty { print("No entries."); return }
    for entry in entries {
        let date = entry.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: entry.timeZone))
        let marks = (entry.pinned ? "📌" : "") + (entry.starred ? "★" : "")
        print("\(entry.id.prefix(8))  \(date)  [\(entry.journal)] \(entry.title.isEmpty ? "Untitled" : entry.title) \(marks)")
    }
}

let args = Arguments(Array(CommandLine.arguments.dropFirst()))
let json = args.flags.contains("json")
guard let command = args.positional.first, !args.flags.contains("help") else { print(usage); exit(0) }
let rest = Array(args.positional.dropFirst())

func tools() -> JournalTools {
    do { return try JournalTools(folder: args.value("folder")) } catch { fail(error.localizedDescription) }
}

func id(_ index: Int = 0) -> String {
    guard rest.count > index else { fail("missing entry id") }
    return rest[index]
}

do {
    switch command {
    case "new":
        var new = JournalTools.NewEntry(body: rest.isEmpty ? readStdin() : rest.joined(separator: " "))
        new.journal = args.value("journal")
        new.tags = args.values("tags")
        new.attachments = args.values("attachments").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        if let date = args.value("date") {
            guard let parsed = ISODate.parse(date) else { fail("couldn't read date \(date)") }
            new.date = parsed
        }
        if let zone = args.value("time-zone") {
            guard let tz = TimeZone(identifier: zone) else { fail("unknown time zone \(zone)") }
            new.timeZone = tz
        }
        new.starred = args.flags.contains("starred")
        new.pinned = args.flags.contains("pinned")
        let coordinate = args.values("coordinate").compactMap(Double.init)
        if coordinate.count == 2 { new.latitude = coordinate[0]; new.longitude = coordinate[1] }
        new.place = args.value("place")
        new.template = args.value("template")
        guard !new.body.isEmpty || new.template != nil || !new.attachments.isEmpty else { fail("no text given (pass text or pipe it in)") }
        let entry = try tools().create(new)
        if json { printJSON(JournalTools.detail(entry)) } else { print("Created new entry with id: \(entry.id)") }

    case "list":
        var search = JournalTools.Search(journal: args.value("journal"), starred: args.flags.contains("starred") ? true : nil)
        search.limit = Int(args.value("count") ?? "") ?? 20
        printEntries(try tools().search(search), json: json)

    case "search":
        guard !rest.isEmpty else { fail("search needs words") }
        var search = JournalTools.Search(text: rest.joined(separator: " "), journal: args.value("journal"), tags: args.values("tags"))
        search.limit = Int(args.value("count") ?? "") ?? 20
        printEntries(try tools().search(search), json: json)

    case "show":
        let entry = try tools().entry(id: id())
        if json { printJSON(JournalTools.detail(entry)) } else { print(EntryCodec.encode(entry), terminator: "") }

    case "append":
        let text = rest.count > 1 ? rest.dropFirst().joined(separator: " ") : readStdin()
        guard !text.isEmpty else { fail("nothing to append") }
        let entry = try tools().append(id: id(), text: text)
        print(json ? "" : "Appended to \(entry.id)")
        if json { printJSON(JournalTools.detail(entry)) }

    case "tag", "star", "unstar", "pin", "unpin":
        var change = JournalTools.Update()
        change.addTags = args.values("add")
        change.removeTags = args.values("remove")
        if command == "star" || command == "unstar" { change.starred = command == "star" }
        if command == "pin" || command == "unpin" { change.pinned = command == "pin" }
        let entry = try tools().update(id: id(), change)
        if json { printJSON(JournalTools.detail(entry)) } else { print("Updated \(entry.id)") }

    case "trash":
        let entry = try tools().trash(id: id())
        print("Moved \(entry.id) to the trash")

    case "journals":
        let journals = try tools().journals()
        if json { printJSON(journals.map { ["name": $0.name, "entries": $0.count] }) }
        else { journals.forEach { print("\($0.name)\t\($0.count)") } }

    case "tags":
        let tags = try tools().tags()
        if json { printJSON(tags.map { ["tag": $0.tag, "entries": $0.count] }) } else { tags.forEach { print("\($0.tag)\t\($0.count)") } }

    case "templates":
        let templates = tools().templates()
        if json { printJSON(templates.map { ["name": $0.name, "tags": $0.tags] }) } else { templates.forEach { print($0.name) } }

    case "on-this-day":
        let date = rest.first.flatMap(ISODate.parse) ?? .now
        printEntries(try tools().onThisDay(date), json: json)

    case "stats":
        let stats = try tools().stats(year: rest.first.flatMap(Int.init) ?? Calendar.current.component(.year, from: .now))
        if json { printJSON(JournalTools.stats(stats)) } else {
            print("""
                \(stats.year): \(stats.entries) entries, \(stats.words) words, \(stats.media) media, \(stats.daysJournaled) days
                Current streak: \(stats.currentStreak) days · Longest: \(stats.longestStreak) days
                """)
        }

    case "export":
        guard rest.count >= 2 else { fail("usage: pageone export <markdown|dayone> <output path>") }
        let t = tools()
        var entries = try t.entries()
        if let journal = args.value("journal") { entries = entries.filter { $0.journal == journal } }
        let output = URL(fileURLWithPath: (rest[1] as NSString).expandingTildeInPath)
        try t.export(entries, format: rest[0], to: output)
        print("Exported \(entries.count) entries to \(output.path)")

    case "import":
        guard let path = rest.first else { fail("usage: pageone import <export.zip>") }
        let report = try tools().importDayOne(zip: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        print("Imported \(report.imported), updated \(report.updated), skipped \(report.skipped), media \(report.mediaCopied), missing media \(report.missingMedia)")
        report.errors.forEach { FileHandle.standardError.write(Data("error: \($0)\n".utf8)) }

    case "mcp":
        let folder = args.value("folder")
        MCPServer(readOnly: args.flags.contains("read-only")) { try JournalTools(folder: folder) }.run()

    case "config":
        switch rest.first {
        case "set-folder":
            guard rest.count > 1 else { fail("usage: pageone config set-folder <path>") }
            _ = try JournalLocator.resolve(explicit: rest[1])
            try JournalLocator.saveDefault(rest[1])
            print("Journal folder set to \((rest[1] as NSString).expandingTildeInPath)")
        default:
            let folder = (try? JournalLocator.resolve(explicit: args.value("folder")))?.path ?? "(none found)"
            print("Journal folder: \(folder)\nConfig file: \(JournalLocator.configURL.path)")
        }

    default:
        fail("unknown command \(command). Run `pageone --help`.")
    }
} catch {
    fail(error.localizedDescription)
}
