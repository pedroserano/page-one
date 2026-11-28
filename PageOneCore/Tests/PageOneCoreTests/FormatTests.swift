import Foundation
import Testing
@testable import PageOneCore

@Suite("Entry file format")
struct FormatTests {
    @Test func roundTripKeepsAllFieldsAndUnknownKeys() throws {
        let text = """
        ---
        id: ABC123
        date: 2024-03-14T08:12:00-07:00
        timezone: America/Los_Angeles
        modified: 2024-03-14T16:01:22Z
        tags: [walk, "family, close", "2024"]
        starred: true
        location:
          name: Golden Gate Park
          lat: 37.7694
          lon: -122.4862
        weather:
          temp_c: 14
          conditions: Partly Cloudy
        aliases:
          - Morning
          - Walk
        cssclass: wide
        ---

        # Morning walk

        Fog lifted.
        """
        let entry = EntryCodec.decode(text, relativePath: "Journal/2024/03/x.md", journal: "Journal")
        #expect(entry.id == "ABC123")
        #expect(entry.timeZone.identifier == "America/Los_Angeles")
        #expect(entry.tags == ["walk", "family, close", "2024"])
        #expect(entry.starred)
        #expect(entry.location?.name == "Golden Gate Park")
        #expect(entry.location?.latitude == 37.7694)
        #expect(entry.weather?.temperatureCelsius == 14)
        #expect(entry.title == "Morning walk")
        #expect(entry.extraFrontMatter.map(\.key) == ["aliases", "cssclass"])

        let encoded = EntryCodec.encode(entry)
        #expect(encoded.contains("date: 2024-03-14T08:12:00-07:00"))
        #expect(encoded.contains("aliases:\n  - Morning\n  - Walk"))
        #expect(encoded.contains("cssclass: wide"))
        #expect(encoded.contains(#"tags: [walk, "family, close", "2024"]"#))

        let again = EntryCodec.decode(encoded, relativePath: "Journal/2024/03/x.md", journal: "Journal")
        #expect(again.id == entry.id)
        #expect(again.date == entry.date)
        #expect(again.tags == entry.tags)
        #expect(again.location == entry.location)
        #expect(again.body == entry.body)
        #expect(EntryCodec.encode(again) == encoded)
    }

    @Test func fileWithoutFrontMatterGetsStableIdentity() {
        let text = "Just some notes\n"
        let a = EntryCodec.decode(text, relativePath: "Notes/2023-05-01 0930 Notes.md", journal: "Notes")
        let b = EntryCodec.decode(text, relativePath: "Notes/2023-05-01 0930 Notes.md", journal: "Notes")
        #expect(!a.hasFrontMatter)
        #expect(a.id == b.id)
        #expect(a.body == text)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        #expect(cal.component(.hour, from: a.date) == 9)
    }

    @Test func fileNamesAreSafeAndDated() {
        let tz = TimeZone(identifier: "America/Los_Angeles")!
        let date = ISODate.parse("2024-03-14T15:12:00Z")!
        let name = EntryFileNaming.fileName(for: date, timeZone: tz, title: "Trip: Paris / Rome #1?")
        #expect(name == "2024-03-14 0812 Trip Paris Rome 1.md")
        #expect(EntryFileNaming.monthDirectory(for: date, timeZone: tz) == "2024/03")
        #expect(EntryFileNaming.attachmentName(for: date, timeZone: tz, index: 2, ext: "HEIC") == "2024-03-14-0812-2.heic")
        #expect(name.count <= 80)
    }

    @Test func storeSavesMovesAndTrashes() throws {
        let root = try temporaryFolder()
        let store = JournalStore(root: root)
        var entry = Entry(date: ISODate.parse("2025-01-02T10:00:00Z")!, timeZone: .gmt, journal: "Journal", body: "# Hello\n\nWorld")
        entry = try store.save(entry)
        #expect(entry.relativePath == "Journal/2025/01/2025-01-02 1000 Hello.md")

        let link = try store.addAttachment(data: Data([1, 2, 3]), to: entry.relativePath!, date: entry.date, timeZone: entry.timeZone, ext: "jpg")
        #expect(link == "attachments/2025-01-02-1000-1.jpg")
        entry.body += "\n\n![](\(link))"
        entry.journal = "Travel"
        entry = try store.save(entry)
        #expect(entry.relativePath == "Travel/2025/01/2025-01-02 1000 Hello.md")
        #expect(FileManager.default.fileExists(atPath: store.attachmentURL(link, forEntryAt: entry.relativePath!).path))

        let loaded = try store.loadEntries()
        #expect(loaded.count == 1)
        #expect(loaded.first?.journal == "Travel")
        #expect(try store.journals() == ["Journal", "Travel"])

        try store.trash(loaded[0])
        #expect(try store.loadEntries().isEmpty)
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "Travel/.trash/attachments/\(link.dropFirst("attachments/".count))").path))
    }

    @Test func untitledFileIsRenamedOnceItHasATitle() throws {
        let store = JournalStore(root: try temporaryFolder())
        var entry = try store.save(Entry(date: ISODate.parse("2025-01-02T10:00:00Z")!, timeZone: .gmt, journal: "Journal"))
        #expect(entry.relativePath == "Journal/2025/01/2025-01-02 1000.md")
        entry.body = "# Snow day\n\nSledding."
        entry = try store.save(entry)
        #expect(entry.relativePath == "Journal/2025/01/2025-01-02 1000 Snow day.md")
        #expect(try store.loadEntries().map(\.relativePath) == [entry.relativePath])
        // Once titled, later edits keep the name.
        entry.body = "# Ice day\n\nSledding."
        entry = try store.save(entry)
        #expect(entry.relativePath == "Journal/2025/01/2025-01-02 1000 Snow day.md")
    }

    @Test func titlesShowLinkTextNotMarkdown() {
        let entry = Entry(journal: "J", body: "Shared from Safari: [example.com](https://example.com) **wow**")
        #expect(entry.title == "Shared from Safari: example.com wow")
    }

    @Test func searchMatchesWordsTagsAndDays() {
        let tz = TimeZone.gmt
        let entries = [
            Entry(date: ISODate.parse("2023-11-23T09:00:00Z")!, timeZone: tz, journal: "J", tags: ["family"], starred: true, body: "Café with Mom"),
            Entry(date: ISODate.parse("2024-02-01T09:00:00Z")!, timeZone: tz, journal: "K", body: "Work notes")
        ]
        #expect(EntrySearch.filter(entries, EntryQuery(text: "cafe mom")).count == 1)
        #expect(EntrySearch.filter(entries, EntryQuery(tags: ["Family"])).count == 1)
        #expect(EntrySearch.filter(entries, EntryQuery(journal: "K")).count == 1)
        #expect(EntrySearch.filter(entries, EntryQuery(starredOnly: true)).count == 1)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        #expect(EntrySearch.onThisDay(entries, date: ISODate.parse("2026-11-23T12:00:00Z")!, calendar: cal).count == 1)
    }
}

func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "PageOneTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
