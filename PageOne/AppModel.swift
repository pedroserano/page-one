import Foundation
import LocalAuthentication
import Observation
import SwiftUI
import PageOneCore

/// How the middle column shows the current selection.
enum BrowseMode: String, CaseIterable, Identifiable {
    case list, media, map, calendar
    var id: Self { self }
    var title: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .list: "list.bullet"
        case .media: "square.grid.2x2"
        case .map: "map"
        case .calendar: "calendar"
        }
    }
}

enum SidebarItem: Hashable {
    case all
    case starred
    case onThisDay
    case conflicts
    case today
    case stats
    case trash
    case saved(UUID)
    case prompts
    case journal(String)
}

/// One row of the entry list. `badge` is true for the most recent entry of each day (the weekday + date block).
struct ListRow: Identifiable {
    let entry: Entry
    let badge: Bool
    var id: String { entry.id }
}

struct ListSection: Identifiable {
    let id: String
    let title: String
    let rows: [ListRow]
    let isPinned: Bool
}

struct TagCount: Identifiable, Hashable {
    let tag: String
    let count: Int
    var id: String { tag }
}

/// Everything read from disk in one pass, ready to apply on the main thread.
struct LoadedJournal: Sendable {
    var scan: JournalScan
    var order: [String]
    var styles: [String: JournalStyle]
    var templates: [EntryTemplate]
    var trashed: [Entry]
    var newIndex: SearchIndex?
}

@MainActor
@Observable
final class AppModel {
    private(set) var folderURL: URL?
    var entries: [Entry] = [] {
        didSet { entriesChanged() }
    }
    var journals: [String] = []
    var sidebarSelection: SidebarItem? = .all {
        didSet {
            if oldValue != sidebarSelection { tagFilter = nil }
            refreshVisible()
        }
    }
    var selectedEntryID: String?
    var searchText = "" {
        didSet { refreshVisible() }
    }
    /// Show only entries with this tag (set from the bottom bar, the search popover, or the tag list).
    var tagFilter: String? {
        didSet { refreshVisible() }
    }
    var isLoading = false
    /// True while the folder is being read in the background.
    var isScanning = false
    /// While a big journal is read for the first time: how many files are done.
    var scanProgress: (done: Int, total: Int)?
    /// Set when the journal folder can't be read; the entries on screen are what was last seen.
    var folderProblem: String?
    /// Shown on the welcome screen when the saved folder can't be opened any more.
    var onboardingMessage: String?
    var journalCounts: [String: Int] = [:]
    var summaries: [String: JournalSummary] = [:]
    var tagCounts: [TagCount] = []
    /// Kept, not computed: views read these on every refresh and they'd scan every entry each time.
    private(set) var conflicts: [Entry] = []
    private(set) var allActivities: [String] = []
    var yearStats = JournalStats()
    private(set) var visibleEntries: [Entry] = []
    /// Bumps whenever the list changes, so calendar, media and map views know to rebuild.
    private(set) var visibleVersion = 0
    private(set) var visibleSections: [ListSection] = []
    var entrySheet: EntrySheet?
    var errorMessage: String? {
        didSet { if let errorMessage { AppLog.shared.error(errorMessage) } }
    }
    /// On Mac with "New Entry Opens: In separate window", the id of an entry to open in its own window.
    var entryWindowRequest: String?
    @ObservationIgnored var backgroundedAt: Date?

    var isOpeningExport = false
    var pendingImport: DayOneArchive?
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

    var captureLocation: Bool {
        didSet { UserDefaults.standard.set(captureLocation, forKey: "captureLocation") }
    }

    var captureWeather: Bool {
        didSet { UserDefaults.standard.set(captureWeather, forKey: "captureWeather") }
    }

    /// Require Face ID, Touch ID or the device passcode to open the journal.
    var appLockEnabled: Bool {
        didSet {
            UserDefaults.standard.set(appLockEnabled, forKey: "appLockEnabled")
            if !appLockEnabled { isLocked = false }
        }
    }

    var isLocked = false

    // Browsing
    var filter = EntryFilter() {
        didSet { refreshVisible() }
    }
    var savedSearches: [SavedSearch] = SavedSearch.load() {
        didSet { SavedSearch.save(savedSearches); refreshVisible() }
    }
    var templates: [EntryTemplate] = []
    var browseMode = BrowseMode.list
    var showingSettings = false
    /// Which columns are showing. The sidebar button and the >> button both change this.
    var columnVisibility = NavigationSplitViewVisibility.all
    var focusMode: Bool { columnVisibility == .detailOnly }
    var showingExport = false
    var showingImportPicker = false
    var showingFolderPicker = false
    var trashed: [Entry] = [] {
        didSet { if sidebarSelection == .trash { refreshVisible() } }
    }
    var journalStyles: [String: JournalStyle] = [:] {
        didSet { refreshVisible() }
    }
    /// Media type filter for the media grid.
    var mediaKind: MediaKindFilter = .all

    // Reminders
    var dailyReminderEnabled = UserDefaults.standard.bool(forKey: "dailyReminderEnabled") {
        didSet { UserDefaults.standard.set(dailyReminderEnabled, forKey: "dailyReminderEnabled"); Task { await scheduleNotifications() } }
    }
    var dailyReminderTime: Date = (UserDefaults.standard.object(forKey: "dailyReminderTime") as? Date)
        ?? Calendar.current.date(bySettingHour: 21, minute: 0, second: 0, of: .now) ?? .now {
        didSet { UserDefaults.standard.set(dailyReminderTime, forKey: "dailyReminderTime"); Task { await scheduleNotifications() } }
    }
    var onThisDayNotificationsEnabled = UserDefaults.standard.bool(forKey: "onThisDayNotifications") {
        didSet { UserDefaults.standard.set(onThisDayNotificationsEnabled, forKey: "onThisDayNotifications"); Task { await scheduleNotifications() } }
    }

    @ObservationIgnored var searchIndex: SearchIndex?
    @ObservationIgnored private var cache: EntryCache?
    @ObservationIgnored private var indexByID: [String: Int] = [:]
    @ObservationIgnored private var derivedTask: Task<Void, Never>?
    @ObservationIgnored private var rescanRequested = false
    @ObservationIgnored var didHousekeeping = false
    @ObservationIgnored private var monitor: FolderMonitor?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var downloadRetryTask: Task<Void, Never>?

    init() {
        Pref.registerDefaults()
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["captureLocation": true, "captureWeather": true])
        captureLocation = defaults.bool(forKey: "captureLocation")
        captureWeather = defaults.bool(forKey: "captureWeather")
        appLockEnabled = defaults.bool(forKey: "appLockEnabled")
        isLocked = defaults.bool(forKey: "appLockEnabled")
        siriIndexingEnabled = UserDefaults.standard.bool(forKey: "siriIndexingEnabled")
        keepEverythingDownloaded = UserDefaults.standard.bool(forKey: "keepEverythingDownloaded")
        Task { iCloudContainerAvailable = await Self.iCloudFolder() != nil }
    }

    var store: JournalStore? { folderURL.map { JournalStore(root: $0) } }

    // MARK: Folder

    func bootstrap() {
        guard folderURL == nil else { return }
        #if DEBUG
        // Profiling aid: open a folder directly (it must be inside the app's sandbox) and flip views automatically.
        if let path = ProcessInfo.processInfo.environment["PAGEONE_DEBUG_FOLDER"] {
            setFolder(URL(fileURLWithPath: path, isDirectory: true))
            if ProcessInfo.processInfo.environment["PAGEONE_DEBUG_CYCLE"] != nil {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(8))
                    sidebarSelection = .onThisDay
                    let modes: [BrowseMode] = [.calendar, .list, .map, .calendar, .list, .map]
                    var i = 0
                    while true {
                        browseMode = modes[i % modes.count]
                        i += 1
                        try? await Task.sleep(for: .seconds(3))
                    }
                }
            }
            return
        }
        #endif
        // Resolving the saved bookmark can reach out to iCloud; do it off the main thread.
        Task {
            let url = await Task.detached(priority: .userInitiated) { FolderAccess.resolve() }.value
            guard folderURL == nil else { return }
            guard let url else {
                if FolderAccess.hasSavedFolder {
                    onboardingMessage = "Page One can't open your journal folder\(FolderAccess.savedPath.map { " (\($0))" } ?? "") any more. It may have been moved, renamed or deleted, or access was lost. Choose it again to carry on; your files haven't been touched."
                }
                return
            }
            setFolder(url)
        }
    }

    func chooseFolder(_ url: URL) {
        _ = url.startAccessingSecurityScopedResource()
        do {
            try FolderAccess.save(url)
            onboardingMessage = nil
            folderProblem = nil
            setFolder(url)
        } catch {
            errorMessage = "Page One couldn't keep access to that folder. \(error.localizedDescription)"
        }
    }

    /// iCloud Drive if this build has it (unless `localOnly`), otherwise the app's own Documents folder.
    func useDefaultFolder(localOnly: Bool = false) {
        Task {
            if !localOnly, let url = await Self.iCloudFolder() { chooseFolder(url); return }
            do { chooseFolder(try FolderAccess.defaultFolder()) } catch { errorMessage = error.localizedDescription }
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
        cache = nil
        folderProblem = nil
    }

    private func setFolder(_ url: URL) {
        monitor?.stop()
        folderURL = url
        folderIsInICloud = false
        // Asking an iCloud folder about itself is a blocking round trip to the file provider: never on the main thread.
        Task.detached(priority: .utility) { [weak self] in
            let inICloud = (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true
            await MainActor.run { if self?.folderURL == url { self?.folderIsInICloud = inICloud } }
        }
        let monitor = FolderMonitor(url: url) { [weak self] in
            Task { @MainActor in self?.scheduleReload() }
        }
        monitor.start()
        self.monitor = monitor
        Task {
            // Show what was there last time straight away, then bring it up to date.
            if entries.isEmpty, let (cached, order) = await Task.detached(priority: .userInitiated, operation: { () -> (EntryCache, [String])? in
                guard let cached = EntryCache.load(for: url) else { return nil }
                return (cached, JournalStore(root: url).journalOrder())
            }).value {
                cache = cached
                let known = cached.entries
                entries = known
                journals = JournalStore.ordered(Array(Set(known.map(\.journal))), by: order)
            }
            await reload()
        }
    }

    /// If the folder was moved, the saved bookmark leads to its new place; follow it.
    func refreshFolderLocation() {
        guard let current = folderURL else { return }
        Task {
            let url = await Task.detached(priority: .utility) { FolderAccess.resolve() }.value
            guard let url, url.standardizedFileURL.path != current.standardizedFileURL.path, folderURL == current else { return }
            setFolder(url)
        }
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
        if isScanning { rescanRequested = true; return }
        isScanning = true
        isLoading = entries.isEmpty
        defer { isScanning = false; isLoading = false; scanProgress = nil }
        let keepAll = keepEverythingDownloaded
        let previous = cache
        let firstRun = !didHousekeeping
        let inboxJournal = journals.first ?? "Journal"
        let hadEntries = !entries.isEmpty
        do {
            let loaded = try await Task.detached(priority: .userInitiated) { () throws -> LoadedJournal in
                // Things shared into Page One from other apps become entries first.
                SharedContainer.importInbox(into: store, journal: inboxJournal)
                var scan = try store.scan(using: previous) { done, total, partial in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.scanProgress = (done, total)
                        // Show what's been read so far instead of an empty screen, but never replace a fuller list.
                        if let partial, partial.count > self.entries.count { self.entries = partial }
                    }
                }
                // Another device changed the same entry: keep every version as a separate file.
                if !scan.unresolvedConflicts.isEmpty {
                    for path in scan.unresolvedConflicts { _ = try? store.preserveConflictVersions(of: path) }
                    scan = try store.scan(using: scan.cache)
                }
                store.startDownloading(scan.entriesToDownload)
                if keepAll { store.startDownloading(scan.attachmentsToDownload) }
                scan.entries.sort { $0.date > $1.date }
                scan.cache.save(for: store.root)
                var index: SearchIndex?
                if firstRun {
                    try? store.installDefaultTemplates()
                    store.purgeTrash()
                    index = try? SearchIndex(url: SearchIndex.defaultURL(for: store.root))
                }
                return LoadedJournal(scan: scan, order: store.journalOrder(), styles: store.journalStyles(),
                                     templates: store.templates(), trashed: store.trashedEntries(), newIndex: index)
            }.value

            // A folder that suddenly shows nothing (permission lost, drive not mounted) must not wipe the list.
            if loaded.scan.entries.isEmpty, loaded.scan.journals.isEmpty, (previous?.files.count ?? 0) > 20 {
                folderProblem = "Page One can't see anything in \u{201C}\(store.root.lastPathComponent)\u{201D} right now. If you moved the folder or changed its permissions, choose it again. Your files are untouched."
                return
            }
            folderProblem = nil
            apply(loaded, store: store)
            // Share the index through the folder so other devices start fast. Only from a complete view of the journal.
            if loaded.scan.entriesToDownload.isEmpty {
                let snapshot = loaded.scan.cache
                let root = store.root
                Task.detached(priority: .background) { SharedIndex.save(snapshot, to: root) }
            }
        } catch {
            AppLog.shared.error("Scan failed: \(error.localizedDescription)")
            folderProblem = error.localizedDescription
            _ = hadEntries   // keep showing what we had
        }
        if rescanRequested {
            rescanRequested = false
            await reload()
        }
    }

    /// Puts a finished scan on screen.
    private func apply(_ loaded: LoadedJournal, store: JournalStore) {
        let scan = loaded.scan
        let before = entries
        cache = scan.cache
        didHousekeeping = true
        if let index = loaded.newIndex { searchIndex = index }
        journalStyles = loaded.styles
        templates = loaded.templates
        trashed = loaded.trashed
        var names = scan.journals
        // An empty folder gets a first journal; a folder that merely failed to load never does.
        if names.isEmpty, entries.isEmpty, (cache?.files.isEmpty ?? true), let made = try? store.createJournal(named: "Journal") { names = [made] }
        journals = JournalStore.ordered(names, by: loaded.order)
        if case .journal(let name)? = sidebarSelection, !journals.contains(name) { sidebarSelection = .all }
        entriesDownloading = scan.entriesToDownload.count
        attachmentsDownloading = keepEverythingDownloaded ? scan.attachmentsToDownload.count : 0
        entries = scan.entries
        // Entries still arriving from iCloud: look again shortly, until they're all here.
        downloadRetryTask?.cancel()
        if entriesDownloading > 0 {
            downloadRetryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled else { return }
                await self?.reload()
            }
        }
        if sidebarSelection == .conflicts && conflicts.isEmpty { sidebarSelection = .all }
        if let id = selectedEntryID, indexByID[id] == nil { selectedEntryID = nil }
        updateSpotlight(previous: Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }))
        finishReload(store: store)
    }

    private func entriesChanged() {
        var index: [String: Int] = [:]
        var counts: [String: Int] = [:]
        index.reserveCapacity(entries.count)
        for (position, entry) in entries.enumerated() {
            index[entry.id] = position
            if !entry.isConflictCopy { counts[entry.journal, default: 0] += 1 }
        }
        indexByID = index
        journalCounts = counts
        conflicts = entries.filter(\.isConflictCopy)
        refreshVisible()
        scheduleDerived()
    }

    /// Stats, tag counts and per-journal summaries are worked out in the background, so they never block the window.
    private func scheduleDerived() {
        derivedTask?.cancel()
        let snapshot = entries
        let year = Calendar.current.component(.year, from: .now)
        derivedTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let main = snapshot.filter { !$0.isConflictCopy }
            var summaries: [String: JournalSummary] = ["": StatsCalculator.summary(main)]
            for (journal, list) in Dictionary(grouping: main, by: \.journal) { summaries[journal] = StatsCalculator.summary(list) }
            var counts: [String: Int] = [:]
            for entry in main { for tag in entry.tags { counts[tag, default: 0] += 1 } }
            var tags: [TagCount] = []
            for (tag, count) in counts { tags.append(TagCount(tag: tag, count: count)) }
            tags.sort { (a: TagCount, b: TagCount) -> Bool in
                if a.count != b.count { return a.count > b.count }
                return a.tag.localizedStandardCompare(b.tag) == .orderedAscending
            }
            let stats = StatsCalculator.stats(main, year: year)
            let activities = Array(Set(main.compactMap { $0.dayOneValue("activity") })).sorted()
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.summaries = summaries
                self?.tagCounts = tags
                self?.yearStats = stats
                self?.allActivities = activities
            }
        }
    }

    /// Rebuilds the list for the current sidebar choice, filters and search. Runs when any of them change.
    private func refreshVisible() {
        var text = searchText
        var activeFilter = filter
        var pool = entries.filter { !$0.isConflictCopy }
        let hiddenFromAll = Set(journalStyles.filter { !$0.value.showInAllEntries }.keys)
        let hiddenFromOnThisDay = Set(journalStyles.filter { !$0.value.showInOnThisDay }.keys)
        var sort = JournalSort.entryDateNewest
        switch sidebarSelection {
        case .journal(let name):
            pool = pool.filter { $0.journal == name }
            sort = journalStyles[name]?.sort ?? .entryDateNewest
        case .starred:
            activeFilter.favorite = true
            if !hiddenFromAll.isEmpty { pool = pool.filter { !hiddenFromAll.contains($0.journal) } }
        case .onThisDay: pool = EntrySearch.onThisDay(pool.filter { !hiddenFromOnThisDay.contains($0.journal) })
        case .conflicts: pool = conflicts
        case .saved(let id):
            if let saved = savedSearches.first(where: { $0.id == id }) {
                text = [saved.text, searchText].filter { !$0.isEmpty }.joined(separator: " ")
                activeFilter = saved.filter.merged(with: filter)
            }
            pool = pool.filter { !hiddenFromAll.contains($0.journal) }
        case .today: pool = pool.filter { Calendar.current.isDateInToday($0.date) }
        case .trash: pool = trashed
        case .all, .none: pool = pool.filter { !hiddenFromAll.contains($0.journal) }
        case .stats, .prompts: break
        }
        if let tag = tagFilter { pool = pool.filter { entry in entry.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } } }
        if activeFilter.isActive { pool = pool.filter { activeFilter.matches($0) } }
        var query = EntryQuery()
        // Words go through the full-text index when it's free; otherwise (or before it's built) a plain match.
        if !text.isEmpty, let ids = searchIndex?.searchIfIdle(text, limit: 5_000) {
            let matches = Set(ids)
            pool = pool.filter { matches.contains($0.id) }
        } else {
            query.text = text
        }
        var result = EntrySearch.filter(pool, query)
        switch sort {
        case .entryDateNewest: break
        case .entryDateOldest: result.reverse()
        case .modified: result.sort { $0.modified > $1.modified }
        case .title: result.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        // Pinned entries lead the list unless turned off in Appearance (they still lead their own journal).
        var pinnedFirst = true
        if case .journal = sidebarSelection {} else if !Pref.bool(Pref.showPinnedInAll) { pinnedFirst = false }
        if sidebarSelection == .trash { pinnedFirst = false }
        let pinned = pinnedFirst ? result.filter(\.pinned) : []
        let rest = pinnedFirst ? result.filter { !$0.pinned } : result
        visibleEntries = pinned + rest
        visibleVersion += 1
        visibleSections = Self.sections(pinned: pinned, rest: rest, byDate: sort == .entryDateNewest || sort == .entryDateOldest)
    }

    private static func sections(pinned: [Entry], rest: [Entry], byDate: Bool) -> [ListSection] {
        var sections: [ListSection] = []
        if !pinned.isEmpty {
            sections.append(ListSection(id: "pinned", title: "Pinned", rows: pinned.map { ListRow(entry: $0, badge: false) }, isPinned: true))
        }
        guard byDate else {
            if !rest.isEmpty { sections.append(ListSection(id: "all", title: "", rows: rest.map { ListRow(entry: $0, badge: false) }, isPinned: false)) }
            return sections
        }
        var calendars: [String: Calendar] = [:]
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM yyyy"
        var currentMonth = -1
        var currentTitle = ""
        var rows: [ListRow] = []
        var lastDay = -1
        func flush() {
            if !rows.isEmpty { sections.append(ListSection(id: "m\(currentMonth)", title: currentTitle, rows: rows, isPinned: false)) }
            rows = []
        }
        for entry in rest {
            let zone = entry.timeZone.identifier
            var cal = calendars[zone] ?? Calendar(identifier: .gregorian)
            if calendars[zone] == nil { cal.timeZone = entry.timeZone; calendars[zone] = cal }
            let c = cal.dateComponents([.year, .month, .day], from: entry.date)
            let month = (c.year ?? 0) * 100 + (c.month ?? 0)
            let day = month * 100 + (c.day ?? 0)
            if month != currentMonth {
                flush()
                currentMonth = month
                formatter.timeZone = entry.timeZone
                currentTitle = formatter.string(from: entry.date)
                lastDay = -1
            }
            rows.append(ListRow(entry: entry, badge: day != lastDay))
            lastDay = day
        }
        flush()
        return sections
    }

    // MARK: Conflicts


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
        guard let position = indexByID[id], entries.indices.contains(position) else { return nil }
        return entries[position]
    }

    // MARK: Editing

    var defaultJournal: String {
        if case .journal(let name) = sidebarSelection { return name }
        if let preferred = UserDefaults.standard.string(forKey: Pref.defaultJournal), journals.contains(preferred) { return preferred }
        return journals.first ?? "Journal"
    }

    /// Starts an entry now, or on `day` (at the current time of day) when writing about another day.
    func newEntry(body: String = "", on day: Date? = nil, extra: [RawFrontMatterField] = []) {
        guard let store else { return }
        var date = Date.now
        let isToday = day.map { Calendar.current.isDateInToday($0) } ?? true
        if let day, !isToday {
            let time = Calendar.current.dateComponents([.hour, .minute], from: .now)
            date = Calendar.current.date(bySettingHour: time.hour ?? 12, minute: time.minute ?? 0, second: 0, of: day) ?? day
        }
        do {
            let target = defaultJournal
            var body = body
            var extra = extra
            var tags: [String] = []
            // A journal can start every new entry from its own template.
            if body.isEmpty, extra.isEmpty, let name = journalStyles[target]?.defaultTemplate, let template = templates.first(where: { $0.name == name }) {
                body = template.render(date: date)
                tags = template.tags
                extra = [RawFrontMatterField(key: "template", raw: FrontMatter.render(YAMLField("template", .scalar(template.name))))]
            }
            let saved = try store.save(Entry(date: date, journal: target, tags: tags, extraFrontMatter: extra, body: body))
            AppLog.shared.debug("New entry \(saved.id) in \(saved.journal)")
            entries.insert(saved, at: 0)
            entries.sort { $0.date > $1.date }
            if [.starred, .onThisDay, .conflicts].contains(sidebarSelection) { sidebarSelection = .all }
            searchText = ""
            selectedEntryID = saved.id
            #if os(macOS)
            if UserDefaults.standard.string(forKey: Pref.newEntryOpens) == "window" { entryWindowRequest = saved.id }
            #endif
            // Where you are now only describes an entry about today.
            if isToday { addMetadata(to: saved.id) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Removes an entry the user opened but never wrote in (no text, media or tags), like Day One does.
    func discardIfEmpty(id: String) {
        guard let store, let entry = entry(id: id), let path = entry.relativePath,
              entry.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              entry.tags.isEmpty, !entry.starred, entry.attachmentPaths.isEmpty, !entry.isConflictCopy else { return }
        try? FileManager.default.removeItem(at: store.url(for: path))
        entries.removeAll { $0.id == id }
        if selectedEntryID == id { selectedEntryID = nil }
    }

    /// Fills in location and weather after the entry opens, so writing never waits for GPS.
    private func addMetadata(to id: String) {
        guard captureLocation || captureWeather else { return }
        Task {
            let (place, weather) = await MetadataCapture.capture(location: captureLocation, weather: captureWeather)
            guard place != nil || weather != nil, var entry = entry(id: id) else { return }
            if entry.location == nil { entry.location = place }
            if entry.weather == nil { entry.weather = weather }
            save(entry)
        }
    }

    // MARK: App lock

    func unlock() async {
        let context = LAContext()
        var error: NSError?
        // No passcode or biometrics on this device: nothing to check against.
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            isLocked = false
            return
        }
        if (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your journal")) == true {
            isLocked = false
        }
    }

    func lockIfEnabled() {
        if appLockEnabled { isLocked = true }
    }

    /// Lock straight away, or remember when the app left the screen so it locks after the chosen delay.
    func didEnterBackground() {
        backgroundedAt = .now
        if UserDefaults.standard.double(forKey: Pref.lockDelay) <= 0 { lockIfEnabled() }
    }

    func didBecomeActive() {
        defer { backgroundedAt = nil }
        guard appLockEnabled, let since = backgroundedAt else { return }
        if Date.now.timeIntervalSince(since) >= UserDefaults.standard.double(forKey: Pref.lockDelay) { isLocked = true }
    }

    /// Saves an edited entry and returns the saved copy (its path can change when the journal changes).
    @discardableResult
    func save(_ entry: Entry) -> Entry? {
        guard let store else { return nil }
        var updated = entry
        updated.modified = .now
        if Pref.bool(Pref.hashtagTags) {
            for tag in updated.hashtags where !updated.tags.contains(where: { $0.lowercased() == tag }) { updated.tags.append(tag) }
        }
        do {
            let saved = try store.save(updated)
            AppLog.shared.debug("Saved \(saved.id)")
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
            trashed = store.trashedEntries()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func restoreFromTrash(_ entry: Entry) {
        guard let store else { return }
        do {
            let restored = try store.restore(entry)
            trashed.removeAll { $0.id == entry.id }
            entries.append(restored)
            entries.sort { $0.date > $1.date }
            sidebarSelection = .journal(restored.journal)
            selectedEntryID = restored.id
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func emptyTrash() {
        guard let store else { return }
        do {
            try store.emptyTrash()
            trashed = []
            selectedEntryID = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func trashedEntry(id: String) -> Entry? {
        trashed.first { $0.id == id }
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

    /// Step 1: unpack the export and show what's in it.
    func openDayOneExport(_ url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        importReport = nil
        isOpeningExport = true
        defer { isOpeningExport = false }
        do {
            pendingImport = try await Task.detached(priority: .userInitiated) {
                try DayOneArchive.open(zipURL: url)
            }.value
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Step 2: import the journals the user kept, under the names they chose.
    func runImport(options: DayOneImportOptions) async {
        guard let store, let archive = pendingImport else { return }
        pendingImport = nil
        importProgress = 0
        do {
            let report = try await Task.detached(priority: .userInitiated) { [weak self] in
                try DayOneImporter(store: store).importArchive(archive, options: options) { done, total in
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

    func cancelImport() {
        pendingImport = nil
        importReport = nil
    }

    var isImportFlowActive: Bool {
        isOpeningExport || pendingImport != nil || importProgress != nil || importReport != nil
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
