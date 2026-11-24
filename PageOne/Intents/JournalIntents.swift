import AppIntents
import CoreSpotlight
import Foundation
import PageOneCore

// MARK: - Entity

/// A journal entry as Siri, Shortcuts and Spotlight see it.
struct JournalEntryEntity: IndexedEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Journal Entry"
    static let defaultQuery = JournalEntryQuery()

    let id: String

    @Property(title: "Title") var title: String
    @Property(title: "Date") var date: Date
    @Property(title: "Journal") var journal: String
    @Property(title: "Text") var text: String
    @Property(title: "Tags") var tags: [String]
    @Property(title: "Starred") var starred: Bool
    @Property(title: "Place") var place: String?

    init(_ entry: Entry) {
        id = entry.id
        title = entry.title.isEmpty ? "Untitled" : entry.title
        date = entry.date
        journal = entry.journal
        text = entry.body
        tags = entry.tags
        starred = entry.starred
        place = entry.location?.displayName
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)",
                              subtitle: "\(journal) · \(date.formatted(date: .abbreviated, time: .shortened))")
    }
}

struct JournalEntryQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [JournalEntryEntity] {
        let wanted = Set(identifiers)
        return try IntentStore.entries().filter { wanted.contains($0.id) }.map(JournalEntryEntity.init)
    }

    func entities(matching string: String) async throws -> [JournalEntryEntity] {
        EntrySearch.filter(try IntentStore.entries(), EntryQuery(text: string)).prefix(50).map(JournalEntryEntity.init)
    }

    func suggestedEntities() async throws -> [JournalEntryEntity] {
        try IntentStore.entries().prefix(20).map(JournalEntryEntity.init)
    }
}

// MARK: - Store access for intents

enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case noFolder
    case notFound

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noFolder: "Open Page One and choose a journal folder first."
        case .notFound: "That entry could not be found."
        }
    }
}

enum IntentStore {
    static func store() throws -> JournalStore {
        guard let url = FolderAccess.resolve() else { throw IntentError.noFolder }
        return JournalStore(root: url)
    }

    /// All entries, newest first.
    static func entries() throws -> [Entry] {
        try store().loadEntries().sorted { $0.date > $1.date }
    }

    static func defaultJournal(in store: JournalStore) -> String {
        (try? store.journals().first) ?? "Journal"
    }

    static func indexIfEnabled(_ entry: Entry) {
        SpotlightIndexer.index([entry], enabled: UserDefaults.standard.bool(forKey: "siriIndexingEnabled"))
    }
}

// MARK: - Intents

struct CreateEntryIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Entry"
    static let description = IntentDescription("Creates a new journal entry in Page One.")

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    @Parameter(title: "Journal")
    var journal: String?

    @Parameter(title: "Tags")
    var tags: [String]?

    @Parameter(title: "Starred", default: false)
    var starred: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Create entry \(\.$text)") {
            \.$journal
            \.$tags
            \.$starred
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<JournalEntryEntity> {
        let store = try IntentStore.store()
        var entry = Entry(journal: journal ?? IntentStore.defaultJournal(in: store), body: text)
        entry.tags = tags ?? []
        entry.starred = starred
        let saved = try store.save(entry)
        IntentStore.indexIfEnabled(saved)
        return .result(value: JournalEntryEntity(saved))
    }
}

struct AppendToTodayIntent: AppIntent {
    static let title: LocalizedStringResource = "Append to Today's Entry"
    static let description = IntentDescription("Adds text to today's most recent entry, or starts one if there is none.")

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    @Parameter(title: "Journal")
    var journal: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Append \(\.$text) to today's entry") { \.$journal }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<JournalEntryEntity> {
        let store = try IntentStore.store()
        let journalName = journal ?? IntentStore.defaultJournal(in: store)
        let today = try store.loadEntries()
            .filter { $0.journal == journalName && Calendar.current.isDateInToday($0.date) }
            .max { $0.date < $1.date }
        var entry = today ?? Entry(journal: journalName)
        entry.body = entry.body.isEmpty ? text : entry.body + "\n\n" + text
        entry.modified = .now
        let saved = try store.save(entry)
        IntentStore.indexIfEnabled(saved)
        return .result(value: JournalEntryEntity(saved))
    }
}

struct FindEntriesIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Entries"
    static let description = IntentDescription("Searches your journal by words, journal, tag and star.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Search Text")
    var query: String?

    @Parameter(title: "Journal")
    var journal: String?

    @Parameter(title: "Tags")
    var tags: [String]?

    @Parameter(title: "Starred Only", default: false)
    var starredOnly: Bool

    @Parameter(title: "Limit", default: 20, inclusiveRange: (1, 500))
    var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Find entries matching \(\.$query)") {
            \.$journal
            \.$tags
            \.$starredOnly
            \.$limit
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[JournalEntryEntity]> {
        let query = EntryQuery(text: query ?? "", journal: journal, tags: tags ?? [], starredOnly: starredOnly)
        let found = EntrySearch.filter(try IntentStore.entries(), query).prefix(limit)
        return .result(value: found.map(JournalEntryEntity.init))
    }
}

struct OnThisDayIntent: AppIntent {
    static let title: LocalizedStringResource = "Get On This Day"
    static let description = IntentDescription("Returns entries written on this date in earlier years.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Date")
    var date: Date?

    func perform() async throws -> some IntentResult & ReturnsValue<[JournalEntryEntity]> {
        let found = EntrySearch.onThisDay(try IntentStore.entries(), date: date ?? .now)
        return .result(value: found.map(JournalEntryEntity.init))
    }
}

struct GetRandomEntryIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Random Entry"
    static let description = IntentDescription("Returns a random past entry, optionally from one journal.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Journal")
    var journal: String?

    func perform() async throws -> some IntentResult & ReturnsValue<JournalEntryEntity> {
        let pool = EntrySearch.filter(try IntentStore.entries(), EntryQuery(journal: journal))
        guard let pick = pool.randomElement() else { throw IntentError.notFound }
        return .result(value: JournalEntryEntity(pick))
    }
}

struct DeleteEntryIntent: AppIntent {
    static let title: LocalizedStringResource = "Delete Entry"
    static let description = IntentDescription("Moves an entry and its media to the journal's trash folder.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Entry")
    var entry: JournalEntryEntity

    func perform() async throws -> some IntentResult {
        try await requestConfirmation(dialog: "Move \u{201C}\(entry.title)\u{201D} to the trash?")
        let store = try IntentStore.store()
        guard let found = try store.loadEntries().first(where: { $0.id == entry.id }) else { throw IntentError.notFound }
        try store.trash(found)
        SpotlightIndexer.remove(ids: [found.id])
        return .result()
    }
}

// MARK: - App Shortcuts (available with no setup)

struct PageOneShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CreateEntryIntent(),
                    phrases: ["New \(.applicationName) entry", "Write in \(.applicationName)"],
                    shortTitle: "New Entry", systemImageName: "square.and.pencil")
        AppShortcut(intent: AppendToTodayIntent(),
                    phrases: ["Append to today in \(.applicationName)", "Add to today's \(.applicationName) entry"],
                    shortTitle: "Append to Today", systemImageName: "text.append")
        AppShortcut(intent: OnThisDayIntent(),
                    phrases: ["Show On This Day in \(.applicationName)"],
                    shortTitle: "On This Day", systemImageName: "calendar.badge.clock")
        AppShortcut(intent: GetRandomEntryIntent(),
                    phrases: ["Show me a random \(.applicationName) memory"],
                    shortTitle: "Random Memory", systemImageName: "shuffle")
    }
}
