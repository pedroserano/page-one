import Foundation
import Testing
@testable import PageOneCore

@Suite("Sync and conflicts")
struct SyncTests {
    func makeStore() throws -> (JournalStore, Entry) {
        let store = JournalStore(root: try temporaryFolder())
        var entry = Entry(id: "ORIGINAL1", date: ISODate.parse("2025-06-01T09:00:00Z")!, timeZone: .gmt,
                          journal: "Journal", body: "# Picnic\n\nSunny.")
        entry = try store.save(entry)
        let link = try store.addAttachment(data: Data([7]), to: entry.relativePath!, date: entry.date, timeZone: entry.timeZone, ext: "jpg")
        entry.body += "\n\n![](\(link))"
        entry = try store.save(entry)
        return (store, entry)
    }

    @Test func placeholdersAreListedForDownload() throws {
        let (store, entry) = try makeStore()
        let dir = store.url(for: entry.relativePath!).deletingLastPathComponent()
        try Data().write(to: dir.appending(path: ".2025-06-02 1000 Later.md.icloud"))
        try Data().write(to: dir.appending(path: "attachments/.2025-06-02-1000-1.heic.icloud"))
        let scan = try store.scan()
        #expect(scan.entries.count == 1)
        #expect(scan.entriesToDownload.map(\.lastPathComponent) == ["2025-06-02 1000 Later.md"])
        #expect(scan.attachmentsToDownload.map(\.lastPathComponent) == ["2025-06-02-1000-1.heic"])
    }

    @Test func duplicateIDsBecomeConflictCopies() throws {
        let (store, entry) = try makeStore()
        // What Dropbox or Obsidian Sync leave behind: a second file with the same front matter id.
        let original = try String(contentsOf: store.url(for: entry.relativePath!), encoding: .utf8)
        let copyPath = entry.relativePath!.replacingOccurrences(of: ".md", with: " (conflicted copy).md")
        try original.replacingOccurrences(of: "Sunny.", with: "Rainy.").write(to: store.url(for: copyPath), atomically: true, encoding: .utf8)

        let entries = try store.loadEntries()
        #expect(entries.count == 2)
        let kept = try #require(entries.first { $0.id == "ORIGINAL1" })
        let copy = try #require(entries.first { $0.isConflictCopy })
        #expect(kept.relativePath == entry.relativePath)
        #expect(copy.conflictOf == "ORIGINAL1")
        #expect(copy.id != "ORIGINAL1")
        #expect(copy.body.contains("Rainy."))
    }

    @Test func keepingTheCopyReplacesTheOriginalAndKeepsMedia() throws {
        let (store, entry) = try makeStore()
        var other = entry
        other.body = other.body.replacingOccurrences(of: "Sunny.", with: "Sunny, then a storm.")
        let copyPath = try store.writeConflictCopy(text: EntryCodec.encode(other), of: entry, journal: "Journal",
                                                   device: "Mac Studio", savedAt: ISODate.parse("2025-06-01T12:30:00Z")!)
        #expect(copyPath.contains("(conflict Mac Studio "))

        let copy = try #require(try store.loadEntries().first { $0.isConflictCopy })
        #expect(copy.conflictOf == entry.id)
        let winner = try store.resolveConflict(copy: copy, original: entry, keep: .copy)
        #expect(winner.id == entry.id)
        #expect(winner.conflictOf == nil)

        let after = try store.loadEntries()
        #expect(after.count == 1)
        #expect(after[0].id == entry.id)
        #expect(after[0].body.contains("then a storm"))
        #expect(!after[0].isConflictCopy)
        let photo = store.attachmentURL(entry.attachmentPaths[0], forEntryAt: entry.relativePath!)
        #expect(FileManager.default.fileExists(atPath: photo.path))
    }

    @Test func keepingTheOriginalDiscardsTheCopy() throws {
        let (store, entry) = try makeStore()
        try store.writeConflictCopy(text: "Other device text", of: entry, journal: "Journal", device: "iPhone", savedAt: .now)
        let copy = try #require(try store.loadEntries().first { $0.isConflictCopy })
        try store.resolveConflict(copy: copy, original: entry, keep: .original)
        let after = try store.loadEntries()
        #expect(after.map(\.id) == [entry.id])
        #expect(after[0].body.contains("Sunny."))
        let photo = store.attachmentURL(entry.attachmentPaths[0], forEntryAt: entry.relativePath!)
        #expect(FileManager.default.fileExists(atPath: photo.path))
    }
}
