import Foundation
import Testing
@testable import PageOneCore

@Suite("Entry cache and journal settings")
struct CacheAndJournalTests {
    func makeStore() throws -> JournalStore {
        let store = JournalStore(root: try temporaryFolder())
        for day in 1...3 {
            _ = try store.save(Entry(date: ISODate.parse("2025-06-0\(day)T09:00:00Z")!, timeZone: .gmt, journal: "Journal", body: "# Day \(day)\n\nText."))
        }
        return store
    }

    @Test func secondScanReusesUnchangedFiles() throws {
        let store = try makeStore()
        let first = try store.scan(using: EntryCache())
        #expect(first.entries.count == 3)
        #expect(first.filesRead == 3)
        let second = try store.scan(using: first.cache)
        #expect(second.entries.count == 3)
        #expect(second.filesRead == 0)
    }

    @Test func changedFileIsReadAgain() throws {
        let store = try makeStore()
        let first = try store.scan(using: EntryCache())
        var edited = first.entries[0]
        edited.body += "\n\nMore words, so the file size changes."
        _ = try store.save(edited)
        let second = try store.scan(using: first.cache)
        #expect(second.filesRead == 1)
        #expect(second.entries.contains { $0.body.contains("More words") })
    }

    @Test func deletedFileDropsOutOfScan() throws {
        let store = try makeStore()
        let first = try store.scan(using: EntryCache())
        try FileManager.default.removeItem(at: store.url(for: first.entries[0].relativePath!))
        #expect(try store.scan(using: first.cache).entries.count == 2)
    }

    @Test func missingFolderThrowsInsteadOfLookingEmpty() throws {
        let root = try temporaryFolder().appending(path: "gone")
        #expect(throws: ScanError.self) { try JournalStore(root: root).scan() }
    }

    @Test func journalOrderAndStyleRoundTrip() throws {
        let store = try makeStore()
        try store.setJournalOrder(["Travel", "Journal"])
        #expect(JournalStore.ordered(["Journal", "Travel", "Work"], by: store.journalOrder()) == ["Travel", "Journal", "Work"])

        var style = JournalStyle(color: "red", icon: "leaf")
        style.summary = "Trips"
        style.sort = .entryDateOldest
        style.showInOnThisDay = false
        style.defaultTemplate = "Gratitude"
        style.concealContent = true
        try store.setStyle(style, for: "Journal")
        let loaded = try #require(store.journalStyles()["Journal"])
        #expect(loaded.summary == "Trips")
        #expect(loaded.sort == .entryDateOldest)
        #expect(loaded.showInOnThisDay == false)
        #expect(loaded.showInAllEntries)
        #expect(loaded.defaultTemplate == "Gratitude")
        #expect(loaded.concealContent)
    }

    @Test func oldStyleFilesStillLoad() throws {
        let store = try makeStore()
        try FileManager.default.createDirectory(at: store.stylesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"Journal":{"color":"green","icon":"star"}}"#.utf8).write(to: store.stylesURL)
        let loaded = try #require(store.journalStyles()["Journal"])
        #expect(loaded.color == "green")
        #expect(loaded.showInCalendar)
    }
}

@Suite("Shared index")
struct SharedIndexTests {
    func makeStore() throws -> JournalStore {
        let store = JournalStore(root: try temporaryFolder())
        for (journal, year) in [("Journal", 2024), ("Journal", 2025), ("Travel", 2025)] {
            for day in 1...3 {
                _ = try store.save(Entry(date: ISODate.parse("\(year)-06-0\(day)T09:00:00Z")!, timeZone: .gmt, journal: journal, body: "# \(journal) \(year) \(day)"))
            }
        }
        return store
    }

    @Test func aNewDeviceStartsFromTheSharedIndex() throws {
        let store = try makeStore()
        let first = try store.scan(using: EntryCache())
        SharedIndex.save(first.cache, to: store.root)
        let shards = try FileManager.default.contentsOfDirectory(atPath: SharedIndex.directory(for: store.root).path)
        #expect(shards.sorted() == ["Journal~2024.idx", "Journal~2025.idx", "Travel~2025.idx"])

        let shared = try #require(SharedIndex.load(from: store.root))
        #expect(shared.files.count == 9)
        let second = try store.scan(using: shared)
        #expect(second.entries.count == 9)
        #expect(second.filesRead == 0)
    }

    @Test func changedFilesAreStillReadFromDisk() throws {
        let store = try makeStore()
        let first = try store.scan(using: EntryCache())
        SharedIndex.save(first.cache, to: store.root)
        var edited = first.entries[0]
        edited.body += "\n\nEdited on another device, so the size differs."
        _ = try store.save(edited)
        let second = try store.scan(using: try #require(SharedIndex.load(from: store.root)))
        #expect(second.filesRead == 1)
        #expect(second.entries.contains { $0.body.contains("Edited on another device") })
    }

    @Test func unchangedShardsAreNotRewritten() throws {
        let store = try makeStore()
        let scan = try store.scan(using: EntryCache())
        SharedIndex.save(scan.cache, to: store.root)
        let file = SharedIndex.directory(for: store.root).appending(path: "Journal~2024.idx")
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 1.1)
        SharedIndex.save(scan.cache, to: store.root)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date == before)
    }

    @Test func aDamagedShardIsIgnored() throws {
        let store = try makeStore()
        SharedIndex.save(try store.scan(using: EntryCache()).cache, to: store.root)
        try Data("garbage".utf8).write(to: SharedIndex.directory(for: store.root).appending(path: "Journal~2024.idx"))
        let loaded = try #require(SharedIndex.load(from: store.root))
        #expect(loaded.files.count == 6)
    }
}
