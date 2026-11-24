import Foundation
import Observation
import PageOneCore

enum SidebarItem: Hashable {
    case all
    case starred
    case onThisDay
    case conflicts
    case journal(String)
}

@MainActor
@Observable
final class AppModel {
    private(set) var folderURL: URL?
    var entries: [Entry] = []
    var journals: [String] = []
    var sidebarSelection: SidebarItem? = .all
    var selectedEntryID: String?
    var searchText = ""
    var isLoading = false
    var errorMessage: String?

    var importProgress: Double?
    var importReport: DayOneImportReport?

    /// Entries and media iCloud is still bringing down to this device.
    var entriesDownloading = 0
    var attachmentsDownloading = 0
    /// True when this build has an iCloud container (needs the iCloud capability and a signed build).
    var iCloudContainerAvailable = false
    var folderIsInICloud = false

    var siriIndexingEnabled: Bool {
        didSet {
            UserDefaults.standard.set(siriIndexingEnabled, forKey: "siriIndexingEnabled")
            reindexSpotlight()
        }
    }

    var keepEverythingDownloaded: Bool {
        didSet {
            UserDefaults.standard.set(keepEverythingDownloaded, forKey: "keepEverythingDownloaded")
            scheduleReload()
        }
    }

    @ObservationIgnored private var monitor: FolderMonitor?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?

    init() {
        siriIndexingEnabled = UserDefaults.standard.bool(forKey: "siriIndexingEnabled")
        keepEverythingDownloaded = UserDefaults.standard.bool(forKey: "keepEverythingDownloaded")
        Task { iCloudContainerAvailable = await Self.iCloudFolder() != nil }
    }

    var store: JournalStore? { folderURL.map { JournalStore(root: $0) } }

    // MARK: Folder

    func bootstrap() {
        guard folderURL == nil, let url = FolderAccess.resolve() else { return }
        setFolder(url)
    }

    func chooseFolder(_ url: URL) {
        _ = url.startAccessingSecurityScopedResource()
        do {
            try FolderAccess.save(url)
            setFolder(url)
        } catch {
            errorMessage = "Page One couldn't keep access to that folder. \(error.localizedDescription)"
        }
    }

    func useDefaultFolder() {
        do {
            chooseFolder(try FolderAccess.defaultFolder())
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Uses `iCloud Drive/Page One`, the app's own iCloud folder.
    func useICloudFolder() {
        Task {
            guard let url = await Self.iCloudFolder() else {
                errorMessage = "iCloud Drive isn't available. Check that you're signed in to iCloud and iCloud Drive is on."
                return
            }
            chooseFolder(url)
        }
    }

    nonisolated static func iCloudFolder() async -> URL? {
        await Task.detached(priority: .utility) { () -> URL? in
            guard let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else { return nil }
            let folder = container.appending(path: "Documents", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: folder.appending(path: "Journal", directoryHint: .isDirectory),
                                                     withIntermediateDirectories: true)
            return folder
        }.value
    }

    func forgetFolder() {
        monitor?.stop()
        monitor = nil
        FolderAccess.clear()
        folderURL = nil
        entries = []
        journals = []
        selectedEntryID = nil
    }

    private func setFolder(_ url: URL) {
        monitor?.stop()
        folderURL = url
        folderIsInICloud = (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true
        let monitor = FolderMonitor(url: url) { [weak self] in
            Task { @MainActor in self?.scheduleReload() }
        }
        monitor.start()
        self.monitor = monitor
        Task { await reload() }
    }

    // MARK: Loading

    /// Coalesces bursts of file events into one rescan.
    func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            await reload()
        }
    }

    func reload() async {
        guard let store else { return }
        isLoading = entries.isEmpty
        defer { isLoading = false }
        let keepAll = keepEverythingDownloaded
        do {
            let (scan, names) = try await Task.detached(priority: .userInitiated) { () throws -> (JournalScan, [String]) in
                var scan = try store.scan()
                // Another device changed the same entry: keep every version as a separate file.
                if !scan.unresolvedConflicts.isEmpty {
                    for path in scan.unresolvedConflicts { _ = try? store.preserveConflictVersions(of: path) }
                    scan = try store.scan()
                }
                store.startDownloading(scan.entriesToDownload)
                if keepAll { store.startDownloading(scan.attachmentsToDownload) }
                return (scan, try store.journals())
            }.value
            let previous = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            entries = scan.entries.sorted { $0.date > $1.date }
            entriesDownloading = scan.entriesToDownload.count
            attachmentsDownloading = keepAll ? scan.attachmentsToDownload.count : 0
            journals = names
            if journals.isEmpty {
                journals = [try store.createJournal(named: "Journal")]
            }
            if sidebarSelection == .conflicts && conflicts.isEmpty { sidebarSelection = .all }
            updateSpotlight(previous: previous)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    var visibleEntries: [Entry] {
        var query = EntryQuery(text: searchText)
        switch sidebarSelection {
        case .journal(let name): query.journal = name
        case .starred: query.starredOnly = true
        case .onThisDay: return EntrySearch.filter(EntrySearch.onThisDay(entries.filter { !$0.isConflictCopy }), query)
        case .conflicts: return EntrySearch.filter(conflicts, query)
        case .all, .none: break
        }
        let result = EntrySearch.filter(entries.filter { !$0.isConflictCopy }, query)
        return result.filter(\.pinned) + result.filter { !$0.pinned }
    }

    // MARK: Conflicts

    var conflicts: [Entry] { entries.filter(\.isConflictCopy) }

    func original(of copy: Entry) -> Entry? {
        guard let id = copy.conflictOf else { return nil }
        return entries.first { $0.id == id && !$0.isConflictCopy }
    }

    func resolveConflict(_ copy: Entry, keep choice: ConflictChoice) {
        guard let store else { return }
        guard let original = original(of: copy) else {
            // The original is gone: this copy simply becomes a normal entry.
            var promoted = copy
            promoted.conflictOf = nil
            promoted.id = copy.conflictOf ?? copy.id
            if let saved = save(promoted) { selectedEntryID = saved.id }
            return
        }
        do {
            let winner = try store.resolveConflict(copy: copy, original: original, keep: choice)
            entries.removeAll { $0.id == copy.id }
            if let index = entries.firstIndex(where: { $0.id == winner.id }) { entries[index] = winner }
            selectedEntryID = winner.id
            if conflicts.isEmpty, sidebarSelection == .conflicts { sidebarSelection = .all }
            SpotlightIndexer.index([winner], enabled: siriIndexingEnabled)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func entry(id: String) -> Entry? {
        entries.first { $0.id == id }
    }

    // MARK: Editing

    var defaultJournal: String {
        if case .journal(let name) = sidebarSelection { return name }
        return journals.first ?? "Journal"
    }

    func newEntry(body: String = "") {
        guard let store else { return }
        do {
            let saved = try store.save(Entry(journal: defaultJournal, body: body))
            entries.insert(saved, at: 0)
            if sidebarSelection == .starred || sidebarSelection == .onThisDay { sidebarSelection = .all }
            searchText = ""
            selectedEntryID = saved.id
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Saves an edited entry and returns the saved copy (its path can change when the journal changes).
    @discardableResult
    func save(_ entry: Entry) -> Entry? {
        guard let store else { return nil }
        var updated = entry
        updated.modified = .now
        do {
            let saved = try store.save(updated)
            if let index = entries.firstIndex(where: { $0.id == saved.id }) {
                entries[index] = saved
            } else {
                entries.insert(saved, at: 0)
            }
            SpotlightIndexer.index([saved], enabled: siriIndexingEnabled)
            return saved
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func delete(_ entry: Entry) {
        guard let store else { return }
        do {
            try store.trash(entry)
            entries.removeAll { $0.id == entry.id }
            if selectedEntryID == entry.id { selectedEntryID = nil }
            SpotlightIndexer.remove(ids: [entry.id])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Stores a photo next to the entry and appends a Markdown image link to its body.
    func addPhoto(_ data: Data, ext: String, to entry: Entry) -> Entry? {
        guard let store, let path = entry.relativePath else { return nil }
        do {
            let link = try store.addAttachment(data: data, to: path, date: entry.date, timeZone: entry.timeZone, ext: ext)
            var updated = entry
            updated.body += (updated.body.isEmpty || updated.body.hasSuffix("\n\n") ? "" : "\n\n") + "![](\(link))"
            return save(updated)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func createJournal(named name: String) {
        guard let store else { return }
        do {
            let created = try store.createJournal(named: name)
            if !journals.contains(created) { journals.append(created) }
            journals.sort { $0.localizedStandardCompare($1) == .orderedAscending }
            sidebarSelection = .journal(created)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func attachmentURL(_ link: String, for entry: Entry) -> URL? {
        guard let store, let path = entry.relativePath else { return nil }
        return store.attachmentURL(link, forEntryAt: path)
    }

    // MARK: Day One import

    func importDayOne(from url: URL) async {
        guard let store else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        importProgress = 0
        importReport = nil
        do {
            let report = try await Task.detached(priority: .userInitiated) { [weak self] in
                let archive = try DayOneArchive.open(zipURL: url)
                return try DayOneImporter(store: store).importArchive(archive) { done, total in
                    Task { @MainActor in self?.importProgress = Double(done) / Double(max(total, 1)) }
                }
            }.value
            importReport = report
            importProgress = nil
            await reload()
        } catch {
            importProgress = nil
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Spotlight / Siri

    func reindexSpotlight() {
        if siriIndexingEnabled {
            SpotlightIndexer.index(entries.filter { !$0.isConflictCopy }, enabled: true)
        } else {
            SpotlightIndexer.removeAll()
        }
    }

    /// Re-indexes only entries that changed since the last scan, and drops removed ones.
    private func updateSpotlight(previous: [String: Entry]) {
        guard siriIndexingEnabled else { return }
        let current = entries.filter { !$0.isConflictCopy }
        let changed = current.filter { previous[$0.id] != $0 }
        let currentIDs = Set(current.map(\.id))
        let removed = previous.keys.filter { !currentIDs.contains($0) }
        SpotlightIndexer.index(changed, enabled: true)
        if !removed.isEmpty { SpotlightIndexer.remove(ids: Array(removed)) }
    }
}
