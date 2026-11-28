import Foundation
import PageOneCore

/// A Model Context Protocol server over stdio (newline-delimited JSON-RPC 2.0), so AI assistants such as
/// Claude can read and write the journal. Everything happens on this machine, in the journal folder.
///
/// Run with `pageone mcp [--folder <path>] [--read-only]`.
public final class MCPServer {
    public static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    let makeTools: () throws -> JournalTools
    let readOnly: Bool
    let version: String

    public init(readOnly: Bool = false, version: String = "0.1", tools: @escaping () throws -> JournalTools) {
        self.makeTools = tools
        self.readOnly = readOnly
        self.version = version
    }

    /// Reads requests from stdin until it closes, writing one response line per request.
    public func run() {
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let response = handle(line) {
                FileHandle.standardOutput.write(Data((response + "\n").utf8))
            }
        }
    }

    /// Handles one JSON-RPC message; returns the response line, or nil for notifications.
    public func handle(_ line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        let id = message["id"]
        let method = message["method"] as? String ?? ""
        let params = message["params"] as? [String: Any] ?? [:]
        guard id != nil else { return nil }   // notifications (e.g. notifications/initialized) get no reply

        func reply(_ result: [String: Any]) -> String? { encode(["jsonrpc": "2.0", "id": id!, "result": result]) }
        func fail(_ code: Int, _ text: String) -> String? {
            encode(["jsonrpc": "2.0", "id": id!, "error": ["code": code, "message": text]])
        }

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? Self.supportedVersions[0]
            return reply([
                "protocolVersion": Self.supportedVersions.contains(requested) ? requested : Self.supportedVersions[0],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "page-one", "title": "Page One Journal", "version": version],
                "instructions": """
                    Tools for the user's Page One journal: Markdown entries in a folder they own. \
                    Search before answering questions about the past, quote entries faithfully, and only create \
                    or change entries when the user asks you to.
                    """
            ])
        case "ping":
            return reply([:])
        case "tools/list":
            return reply(["tools": toolDefinitions.filter { !readOnly || !($0["writes"] as? Bool ?? false) }
                .map { $0.filter { $0.key != "writes" } }])
        case "tools/call":
            guard let name = params["name"] as? String else { return fail(-32602, "Missing tool name") }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                let output = try call(name, arguments)
                let text = String(data: try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys]),
                                  encoding: .utf8) ?? "{}"
                return reply(["content": [["type": "text", "text": text]], "structuredContent": output, "isError": false])
            } catch {
                return reply(["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default:
            return fail(-32601, "Method not found: \(method)")
        }
    }

    // MARK: Tools

    func call(_ name: String, _ args: [String: Any]) throws -> [String: Any] {
        let definition = toolDefinitions.first { $0["name"] as? String == name }
        guard let definition else { throw ToolError.invalid("Unknown tool \(name)") }
        if readOnly, definition["writes"] as? Bool == true { throw ToolError.invalid("This server is read-only.") }
        let tools = try makeTools()

        switch name {
        case "list_journals":
            return ["journals": try tools.journals().map { ["name": $0.name, "entries": $0.count] }]
        case "search_entries":
            var search = JournalTools.Search(text: args["query"] as? String, journal: args["journal"] as? String,
                                             tags: args["tags"] as? [String] ?? [], starred: args["starred"] as? Bool,
                                             limit: args["limit"] as? Int ?? 20)
            search.from = (args["from"] as? String).flatMap(ISODate.parse)
            search.to = (args["to"] as? String).flatMap(ISODate.parse)
            let found = try tools.search(search)
            return ["count": found.count, "entries": found.map(JournalTools.summary)]
        case "get_entry":
            return JournalTools.detail(try tools.entry(id: try string(args, "id")))
        case "on_this_day":
            let date = (args["date"] as? String).flatMap(ISODate.parse) ?? .now
            return ["entries": try tools.onThisDay(date).map(JournalTools.summary)]
        case "list_tags":
            return ["tags": try tools.tags().map { ["tag": $0.tag, "entries": $0.count] }]
        case "journal_stats":
            return JournalTools.stats(try tools.stats(year: args["year"] as? Int ?? Calendar.current.component(.year, from: .now)))
        case "list_templates":
            return ["templates": tools.templates().map { ["name": $0.name, "tags": $0.tags, "journal": $0.journal ?? ""] }]
        case "create_entry":
            var new = JournalTools.NewEntry(body: args["text"] as? String ?? "")
            new.journal = args["journal"] as? String
            new.tags = args["tags"] as? [String] ?? []
            new.date = (args["date"] as? String).flatMap(ISODate.parse)
            new.starred = args["starred"] as? Bool ?? false
            new.template = args["template"] as? String
            new.place = args["place"] as? String
            guard !new.body.isEmpty || new.template != nil else { throw ToolError.invalid("Give text or a template.") }
            return JournalTools.detail(try tools.create(new))
        case "append_to_entry":
            return JournalTools.detail(try tools.append(id: try string(args, "id"), text: try string(args, "text")))
        case "update_entry":
            var change = JournalTools.Update()
            change.body = args["text"] as? String
            change.addTags = args["add_tags"] as? [String] ?? []
            change.removeTags = args["remove_tags"] as? [String] ?? []
            change.starred = args["starred"] as? Bool
            change.pinned = args["pinned"] as? Bool
            change.journal = args["journal"] as? String
            return JournalTools.detail(try tools.update(id: try string(args, "id"), change))
        case "trash_entry":
            let entry = try tools.trash(id: try string(args, "id"))
            return ["trashed": entry.id, "title": entry.title, "note": "Moved to the journal's trash; restore it in Page One within 30 days."]
        default:
            throw ToolError.invalid("Unknown tool \(name)")
        }
    }

    private func string(_ args: [String: Any], _ key: String) throws -> String {
        guard let value = args[key] as? String, !value.isEmpty else { throw ToolError.invalid("Missing \(key)") }
        return value
    }

    let toolDefinitions: [[String: Any]] = {
        func schema(_ properties: [String: [String: Any]], required: [String] = []) -> [String: Any] {
            ["type": "object", "properties": properties, "required": required]
        }
        let str: [String: Any] = ["type": "string"]
        let strings: [String: Any] = ["type": "array", "items": ["type": "string"]]
        let bool: [String: Any] = ["type": "boolean"]
        func describe(_ base: [String: Any], _ text: String) -> [String: Any] { base.merging(["description": text]) { $1 } }
        let readHint: [String: Any] = ["readOnlyHint": true]
        return [
            ["name": "list_journals", "title": "List journals", "description": "Journals in the folder and how many entries each has.",
             "inputSchema": schema([:]), "annotations": readHint],
            ["name": "search_entries", "title": "Search entries",
             "description": "Find entries by words (all must match), journal, tags, star and date range. Returns summaries, newest first.",
             "inputSchema": schema(["query": describe(str, "Words to match in text, tags and places"),
                                    "journal": str, "tags": strings, "starred": bool,
                                    "from": describe(str, "ISO date, e.g. 2026-01-01"), "to": describe(str, "ISO date"),
                                    "limit": ["type": "integer", "minimum": 1, "maximum": 200]]),
             "annotations": readHint],
            ["name": "get_entry", "title": "Read an entry", "description": "The full Markdown text and details of one entry.",
             "inputSchema": schema(["id": describe(str, "Entry id (or a unique prefix)")], required: ["id"]), "annotations": readHint],
            ["name": "on_this_day", "title": "On this day", "description": "Entries written on this month and day in earlier years.",
             "inputSchema": schema(["date": describe(str, "ISO date; defaults to today")]), "annotations": readHint],
            ["name": "list_tags", "title": "List tags", "description": "Every tag with its entry count.",
             "inputSchema": schema([:]), "annotations": readHint],
            ["name": "journal_stats", "title": "Journal stats", "description": "Entries, words, media, days journaled and streaks for a year.",
             "inputSchema": schema(["year": ["type": "integer"]]), "annotations": readHint],
            ["name": "list_templates", "title": "List templates", "description": "Entry templates in the Templates folder.",
             "inputSchema": schema([:]), "annotations": readHint],
            ["name": "create_entry", "title": "Create an entry", "writes": true,
             "description": "Write a new entry (Markdown). Only when the user asks to add something to their journal.",
             "inputSchema": schema(["text": describe(str, "Markdown body; a first line '# Title' becomes the title"),
                                    "journal": str, "tags": strings, "starred": bool, "place": str,
                                    "date": describe(str, "ISO date-time; defaults to now"),
                                    "template": describe(str, "Template name to start from")])],
            ["name": "append_to_entry", "title": "Append to an entry", "writes": true,
             "description": "Add text to the end of an existing entry.",
             "inputSchema": schema(["id": str, "text": str], required: ["id", "text"])],
            ["name": "update_entry", "title": "Update an entry", "writes": true,
             "description": "Change tags, star, pin or journal, or replace the text of an entry.",
             "inputSchema": schema(["id": str, "text": describe(str, "Replaces the whole body"), "add_tags": strings,
                                    "remove_tags": strings, "starred": bool, "pinned": bool, "journal": str], required: ["id"])],
            ["name": "trash_entry", "title": "Move an entry to the trash", "writes": true,
             "description": "Moves an entry to its journal's trash, where it can be restored for 30 days. Confirm with the user first.",
             "inputSchema": schema(["id": str], required: ["id"]), "annotations": ["destructiveHint": true]]
        ]
    }()

    private func encode(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
