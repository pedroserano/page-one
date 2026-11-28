import Foundation
import Testing
@testable import PageOneCore

@Suite("Templates, stats, export, search")
struct FeatureTests {
    @Test func defaultTemplatesInstallOnceAndRender() throws {
        let store = JournalStore(root: try temporaryFolder())
        try store.installDefaultTemplates()
        let templates = store.templates()
        #expect(templates.map(\.name).contains("Daily Reflection"))
        let gratitude = try #require(templates.first { $0.name == "Gratitude" })
        #expect(gratitude.tags == ["gratitude"])
        let prompt = try #require(templates.first { $0.name == "Prompt" })
        #expect(prompt.render(prompt: "What made you smile?").contains("# What made you smile?"))
        // Templates never show up as entries, and a second install changes nothing.
        try "# Mine\n".write(to: store.templatesDirectory.appending(path: "Mine.md"), atomically: true, encoding: .utf8)
        try store.installDefaultTemplates()
        #expect(store.templates().count == templates.count + 1)
        #expect(try store.loadEntries().isEmpty)
    }

    @Test func promptOfTheDayIsStable() {
        let date = ISODate.parse("2026-03-01T12:00:00Z")!
        #expect(Prompts.prompt(for: date) == Prompts.prompt(for: date))
        #expect(Prompts.all.contains(Prompts.prompt(for: date)))
    }

    @Test func streaksAndYearCounts() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        func entry(_ day: String, _ body: String = "one two three") -> Entry {
            Entry(date: ISODate.parse("\(day)T10:00:00Z")!, timeZone: .gmt, journal: "J", body: body)
        }
        let entries = [entry("2026-11-20"), entry("2026-11-21"), entry("2026-11-22"), entry("2026-11-22"),
                       entry("2026-10-01"), entry("2026-10-02"), entry("2025-12-31")]
        let stats = StatsCalculator.stats(entries, year: 2026, today: ISODate.parse("2026-11-23T08:00:00Z")!, calendar: cal)
        #expect(stats.entries == 6)
        #expect(stats.words == 18)
        #expect(stats.daysJournaled == 5)
        #expect(stats.currentStreak == 3)   // 20–22, today still blank
        #expect(stats.longestStreak == 3)
        #expect(stats.entriesByMonth[10] == 4)
        #expect(stats.entriesByMonth[9] == 2)
    }

    @Test func trashIsPurgedAfterThirtyDays() throws {
        let store = JournalStore(root: try temporaryFolder())
        let entry = try store.save(Entry(journal: "J", body: "bye"))
        try store.trash(entry)
        #expect(store.purgeTrash(now: .now) == 0)
        #expect(store.purgeTrash(now: Date.now.addingTimeInterval(31 * 86_400)) == 1)
    }

    @Test func trashedEntriesCanBeRestoredWithMedia() throws {
        let store = JournalStore(root: try temporaryFolder())
        var entry = try store.save(Entry(date: ISODate.parse("2025-02-02T10:00:00Z")!, timeZone: .gmt, journal: "J", body: "# Keep me"))
        let link = try store.addAttachment(data: Data([5]), to: entry.relativePath!, date: entry.date, timeZone: .gmt, ext: "jpg")
        entry.body += "\n\n![](\(link))"
        entry = try store.save(entry)
        try store.trash(entry)
        let trashed = store.trashedEntries()
        #expect(trashed.map(\.id) == [entry.id])
        let restored = try store.restore(trashed[0])
        #expect(restored.relativePath == entry.relativePath)
        #expect(store.trashedEntries().isEmpty)
        #expect(try store.loadEntries().map(\.id) == [entry.id])
        #expect(FileManager.default.fileExists(atPath: store.attachmentURL(link, forEntryAt: restored.relativePath!).path))
    }

    @Test func journalStylesAndRename() throws {
        let store = JournalStore(root: try temporaryFolder())
        _ = try store.save(Entry(journal: "Trips", body: "x"))
        try store.setStyle(JournalStyle(color: "blue", icon: "airplane"), for: "Trips")
        let renamed = try store.renameJournal("Trips", to: "Travel")
        #expect(renamed == "Travel")
        #expect(store.journalStyles()["Travel"]?.icon == "airplane")
        #expect(try store.loadEntries().first?.journal == "Travel")
    }

    @Test func dayOneExportRoundTripsThroughTheImporter() throws {
        let source = JournalStore(root: try temporaryFolder())
        var entry = Entry(id: "AAAA1111BBBB2222CCCC3333DDDD4444", date: ISODate.parse("2024-03-14T15:12:00Z")!,
                          timeZone: TimeZone(identifier: "America/Los_Angeles")!, journal: "Travel",
                          tags: ["walk"], starred: true,
                          location: EntryLocation(name: "Golden Gate Park", latitude: 37.77, longitude: -122.48),
                          weather: EntryWeather(temperatureCelsius: 14, conditions: "Fog"),
                          body: "# Morning walk\n\nFog lifted.")
        entry = try source.save(entry)
        let link = try source.addAttachment(data: Data([1, 2, 3, 4]), to: entry.relativePath!, date: entry.date, timeZone: entry.timeZone, ext: "jpg")
        entry.body += "\n\n![](\(link))"
        entry = try source.save(entry)

        let zip = try temporaryFolder().appending(path: "export.zip")
        try JournalExporter(store: source).exportDayOne([entry], to: zip)
        #expect(ZipReaderPaths(zip).contains("Travel.json"))
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-tq", zip.path]
        unzip.standardOutput = FileHandle.nullDevice
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)   // a standard zip, not just one our reader accepts

        let target = JournalStore(root: try temporaryFolder())
        let report = try DayOneImporter(store: target).importArchive(try DayOneArchive.open(zipURL: zip))
        #expect(report.imported == 1)
        #expect(report.mediaCopied == 1)
        let back = try #require(try target.loadEntries().first)
        #expect(back.id == entry.id)
        #expect(back.date == entry.date)
        #expect(back.timeZone == entry.timeZone)
        #expect(back.tags == ["walk"])
        #expect(back.starred)
        #expect(back.location?.name == "Golden Gate Park")
        #expect(back.weather?.conditions == "Fog")
        #expect(back.body.contains("Fog lifted."))
        #expect(back.attachmentPaths.count == 1)
        let photo = target.attachmentURL(back.attachmentPaths[0], forEntryAt: back.relativePath!)
        #expect(try Data(contentsOf: photo) == Data([1, 2, 3, 4]))
    }

    @Test func markdownExportCopiesMedia() throws {
        let store = JournalStore(root: try temporaryFolder())
        var entry = try store.save(Entry(date: ISODate.parse("2025-05-05T10:00:00Z")!, timeZone: .gmt, journal: "J", body: "# Hello\n\nWorld"))
        let link = try store.addAttachment(data: Data([9]), to: entry.relativePath!, date: entry.date, timeZone: .gmt, ext: "png")
        entry.body += "\n\n![](\(link))"
        entry = try store.save(entry)
        let out = try temporaryFolder()
        let file = try JournalExporter(store: store).exportMarkdown([entry], to: out, name: "My Journal")
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.hasPrefix("# My Journal"))
        #expect(text.contains("## Hello"))
        #expect(text.contains("![](\(link))"))
        #expect(FileManager.default.fileExists(atPath: out.appending(path: link).path))
    }

    @Test func fullTextIndexFindsRanksAndForgets() throws {
        let index = try SearchIndex(url: try temporaryFolder().appending(path: "i.sqlite"))
        var a = Entry(id: "A", journal: "J", tags: ["café"], body: "# Coffee\n\nMet Ana at the café downtown.")
        let b = Entry(id: "B", journal: "J", body: "Long walk, then coffee at home.")
        try index.sync(with: [a, b])
        #expect(index.count == 2)
        #expect(Set(try index.search("coffee")) == ["A", "B"])
        #expect(try index.search("cafe ana") == ["A"])       // diacritics and case ignored
        #expect(try index.search("down") == ["A"])            // prefix match
        a.body = "Tea only."
        a.modified = .now.addingTimeInterval(5)
        try index.sync(with: [a])
        #expect(index.count == 1)
        #expect(try index.search("coffee").isEmpty)
        #expect(try index.search("tea") == ["A"])
    }
}

private func ZipReaderPaths(_ url: URL) -> [String] {
    (try? ZipReader(url: url).entries.map(\.path)) ?? []
}
