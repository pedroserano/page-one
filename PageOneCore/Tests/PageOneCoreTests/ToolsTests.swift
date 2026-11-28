import Foundation
import Testing
@testable import PageOneCore
@testable import PageOneTools

@Suite("CLI tools and MCP server")
struct ToolsTests {
    func makeTools() throws -> JournalTools {
        JournalTools(store: JournalStore(root: try temporaryFolder()))
    }

    @Test func createSearchUpdateAndTrash() throws {
        let tools = try makeTools()
        var new = JournalTools.NewEntry(body: "# Gallery day\n\nSaw the Rothko room.")
        new.journal = "Travel"
        new.tags = ["art"]
        new.starred = true
        new.date = ISODate.parse("2026-11-21T14:40:00-05:00")
        new.timeZone = TimeZone(identifier: "America/New_York")
        new.latitude = 38.89
        new.longitude = -77.02
        new.place = "National Gallery of Art"
        let entry = try tools.create(new)
        #expect(entry.relativePath == "Travel/2026/11/2026-11-21 1440 Gallery day.md")

        #expect(try tools.search(.init(text: "rothko")).map(\.id) == [entry.id])
        #expect(try tools.search(.init(tags: ["art"], starred: true)).count == 1)
        #expect(try tools.entry(id: String(entry.id.prefix(6))).id == entry.id)

        var change = JournalTools.Update()
        change.addTags = ["museum"]
        change.pinned = true
        let updated = try tools.update(id: entry.id, change)
        #expect(updated.tags == ["art", "museum"])
        #expect(updated.pinned)

        let appended = try tools.append(id: entry.id, text: "Then tea.")
        #expect(appended.body.hasSuffix("Then tea."))
        #expect(try tools.journals().map(\.name) == ["Travel"])
        #expect(try tools.tags().map(\.tag) == ["art", "museum"])

        _ = try tools.trash(id: entry.id)
        #expect(try tools.entries().isEmpty)
    }

    @Test func templatesAreRecordedOnEntries() throws {
        let tools = try makeTools()
        try tools.store.installDefaultTemplates()
        var new = JournalTools.NewEntry(body: "")
        new.template = "gratitude"
        let entry = try tools.create(new)
        #expect(entry.tags == ["gratitude"])
        #expect(entry.body.contains("Three good things"))
        let text = try String(contentsOf: tools.store.url(for: entry.relativePath!), encoding: .utf8)
        #expect(text.contains("template: Gratitude"))
    }

    @Test func mcpServerSpeaksTheProtocol() throws {
        let tools = try makeTools()
        let server = MCPServer { tools }

        let initialize = try json(server.handle(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#))
        let initResult = try #require(initialize["result"] as? [String: Any])
        #expect(initResult["protocolVersion"] as? String == "2025-06-18")
        #expect(server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)

        let list = try json(server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let names = ((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        #expect(names.contains("search_entries"))
        #expect(names.contains("create_entry"))

        let created = try json(server.handle(##"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"create_entry","arguments":{"text":"# Hello from Claude\n\nA test.","tags":["mcp"]}}}"##))
        let createResult = try #require(created["result"] as? [String: Any])
        #expect(createResult["isError"] as? Bool == false)
        let createdID = try #require((createResult["structuredContent"] as? [String: Any])?["id"] as? String)

        let found = try json(server.handle(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"search_entries","arguments":{"query":"claude"}}}"#))
        let structured = try #require((found["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        #expect(structured["count"] as? Int == 1)
        #expect(((structured["entries"] as? [[String: Any]])?.first?["id"] as? String) == createdID)

        let missing = try json(server.handle(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"get_entry","arguments":{"id":"nope"}}}"#))
        #expect((missing["result"] as? [String: Any])?["isError"] as? Bool == true)

        let readOnly = MCPServer(readOnly: true) { tools }
        let roList = try json(readOnly.handle(#"{"jsonrpc":"2.0","id":6,"method":"tools/list"}"#))
        let roNames = ((roList["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        #expect(!roNames.contains("create_entry"))
        #expect(roNames.contains("get_entry"))
    }

    func json(_ line: String?) throws -> [String: Any] {
        let data = try #require(line?.data(using: .utf8))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
