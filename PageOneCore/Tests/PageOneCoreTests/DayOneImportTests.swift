import Foundation
import Testing
@testable import PageOneCore

@Suite("Day One import")
struct DayOneImportTests {
    /// 1×1 transparent PNG.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=")!
    static let photoMD5 = "5d41402abc4b2a76b9719d911017c592"

    /// Builds a small Day One JSON export as a real zip file (deflate-compressed by /usr/bin/zip).
    func makeExport() throws -> URL {
        let folder = try temporaryFolder()
        let export = folder.appending(path: "export", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: export.appending(path: "photos"), withIntermediateDirectories: true)
        try Self.png.write(to: export.appending(path: "photos/\(Self.photoMD5).png"))

        let entries: [[String: Any]] = [
            [
                "uuid": "AAAA1111BBBB2222CCCC3333DDDD4444",
                "creationDate": "2024-03-14T15:12:00Z",
                "modifiedDate": "2024-03-14T16:01:22Z",
                "timeZone": "America/Los_Angeles",
                "text": "# Morning walk\n\nFog lifted\\. Nice\\!\n\n![](dayone-moment://PHOTO1)\n\n1\\. not a list\n\\- not a bullet",
                "tags": ["walk", "family"],
                "starred": true,
                "isPinned": false,
                "creationDevice": "iPhone",
                "location": ["placeName": "Golden Gate Park", "localityName": "San Francisco",
                             "administrativeArea": "California", "country": "United States",
                             "latitude": 37.7694, "longitude": -122.4862],
                "weather": ["temperatureCelsius": 14, "conditionsDescription": "Partly Cloudy", "weatherCode": "partly-cloudy-day"],
                "photos": [["identifier": "PHOTO1", "md5": Self.photoMD5, "type": "png"]]
            ],
            [
                "uuid": "EEEE5555FFFF6666AAAA7777BBBB8888",
                "creationDate": "2024-03-15T09:00:00Z",
                "modifiedDate": "2024-03-15T09:00:00Z",
                "timeZone": "Europe/London",
                "text": "Second entry ![](dayone-moment://MISSING)",
                "photos": [["identifier": "MISSING", "md5": "ffffffffffffffffffffffffffffffff", "type": "jpeg"]]
            ]
        ]
        let json = try JSONSerialization.data(withJSONObject: ["metadata": ["version": "1.0"], "entries": entries],
                                              options: [.prettyPrinted])
        try json.write(to: export.appending(path: "Travel.json"))

        let zip = folder.appending(path: "Export.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-r", "-q", zip.path, "."]
        process.currentDirectoryURL = export
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return zip
    }

    @Test func importsEntriesMediaAndMetadata() throws {
        let zip = try makeExport()
        let root = try temporaryFolder()
        let store = JournalStore(root: root)

        let archive = try DayOneArchive.open(zipURL: zip)
        #expect(archive.journals.map(\.name) == ["Travel"])
        #expect(archive.journals.first?.entryCount == 2)
        #expect(archive.journals.first?.mediaCount == 2)

        let report = try DayOneImporter(store: store).importArchive(archive)
        #expect(report.imported == 2)
        #expect(report.mediaCopied == 1)
        #expect(report.missingMedia == 1)
        #expect(report.errors.isEmpty)
        #expect(report.reportURL != nil)

        let path = "Travel/2024/03/2024-03-14 0812 Morning walk.md"
        let text = try String(contentsOf: store.url(for: path), encoding: .utf8)
        #expect(text.contains("id: AAAA1111BBBB2222CCCC3333DDDD4444"))
        #expect(text.contains("date: 2024-03-14T08:12:00-07:00"))
        #expect(text.contains("timezone: America/Los_Angeles"))
        #expect(text.contains("tags: [walk, family]"))
        #expect(text.contains("starred: true"))
        #expect(text.contains("  name: Golden Gate Park"))
        #expect(text.contains("  temp_c: 14"))
        #expect(text.contains("dayone:\n  device: iPhone"))
        #expect(text.contains("Fog lifted. Nice!"))
        #expect(text.contains("1\\. not a list"))
        #expect(text.contains("\\- not a bullet"))
        #expect(text.contains("![](attachments/2024-03-14-0812-1.png)"))

        let photo = store.attachmentURL("attachments/2024-03-14-0812-1.png", forEntryAt: path)
        #expect(try Data(contentsOf: photo) == Self.png)

        let entries = try store.loadEntries().sorted { $0.date < $1.date }
        #expect(entries.count == 2)
        #expect(entries[0].starred)
        #expect(entries[0].location?.locality == "San Francisco")
        #expect(entries[1].timeZone.identifier == "Europe/London")
        #expect(entries[1].body.contains("> Missing photo (Day One id MISSING)"))
    }

    @Test func reimportingSkipsExistingEntries() throws {
        let zip = try makeExport()
        let store = JournalStore(root: try temporaryFolder())
        let importer = DayOneImporter(store: store)
        _ = try importer.importArchive(try DayOneArchive.open(zipURL: zip))
        let second = try importer.importArchive(try DayOneArchive.open(zipURL: zip))
        #expect(second.imported == 0)
        #expect(second.skipped == 2)
        #expect(try store.loadEntries().count == 2)
    }

    @Test func journalsCanBeRenamedOrSkipped() throws {
        let zip = try makeExport()
        let store = JournalStore(root: try temporaryFolder())
        let archive = try DayOneArchive.open(zipURL: zip)
        let renamed = try DayOneImporter(store: store).importArchive(archive, options: DayOneImportOptions(journalNames: ["Travel": "Trips"]))
        #expect(renamed.perJournal == ["Trips": 2])
        #expect(try store.journals() == ["Trips"])

        let other = JournalStore(root: try temporaryFolder())
        let skipped = try DayOneImporter(store: other).importArchive(archive, options: DayOneImportOptions(skippedJournals: ["Travel"]))
        #expect(skipped.imported == 0)
    }

    @Test func unescapesOnlyHarmlessCharacters() {
        let input = "Hi\\! It\\'s 5\\:30\\.\n2\\. item\n\\+ plus\n\\![not image](x)\n[a]\\(b)"
        let output = DayOneImporter.unescapeDayOneMarkdown(input)
        #expect(output == "Hi! It's 5:30.\n2\\. item\n\\+ plus\n\\![not image](x)\n[a]\\(b)")
    }

    @Test func zipReaderInflatesLargeFiles() throws {
        let folder = try temporaryFolder()
        let source = folder.appending(path: "src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source.appending(path: "nested"), withIntermediateDirectories: true)
        let big = String(repeating: "Page One journal line\n", count: 50_000)
        try big.write(to: source.appending(path: "nested/big.txt"), atomically: true, encoding: .utf8)
        let zip = folder.appending(path: "t.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-r", "-q", zip.path, "."]
        process.currentDirectoryURL = source
        try process.run()
        process.waitUntilExit()

        let out = folder.appending(path: "out", directoryHint: .isDirectory)
        try ZipReader(url: zip).extractAll(to: out)
        #expect(try String(contentsOf: out.appending(path: "nested/big.txt"), encoding: .utf8) == big)
    }

    @Test func zipReaderRejectsPathTraversal() {
        #expect(throws: ZipError.self) { try ZipReader.safeRelativePath("../evil.txt") }
        #expect(throws: ZipError.self) { try ZipReader.safeRelativePath("/etc/passwd") }
        #expect((try? ZipReader.safeRelativePath("photos/a.png")) == "photos/a.png")
    }
}
