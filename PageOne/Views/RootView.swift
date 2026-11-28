import PageOneCore
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var savingSearch = false
    @State private var savedSearchName = ""
    /// On iPhone, which column is showing; moved to the editor whenever an entry is picked
    /// from the calendar, map or media grid (not just from a list).
    @State private var compactColumn = NavigationSplitViewColumn.content
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        @Bindable var model = model
        Group {
            if model.folderURL == nil {
                OnboardingView()
            } else {
                NavigationSplitView(columnVisibility: $model.columnVisibility, preferredCompactColumn: $compactColumn) {
                    SidebarView()
                } content: {
                    contentColumn
                        .navigationSplitViewColumnWidth(min: 340, ideal: 420, max: 560)
                        #if os(macOS)
                        // On Mac the switcher, filter and search sit at the top of this column, as in Day One.
                        .safeAreaInset(edge: .top, spacing: 0) { MiddleColumnBar(savingSearch: $savingSearch) }
                        #else
                        .searchable(text: $model.searchText, prompt: "Search entries") {
                            ForEach(tagSuggestions) { item in
                                Label("\(item.tag)  \(item.count)", systemImage: "tag")
                                    .onTapGesture { model.showEntries(withTag: item.tag) }
                            }
                        }
                        .toolbar {
                            ToolbarItem(placement: .principal) {
                                if model.sidebarSelection != .stats && model.sidebarSelection != .trash && model.sidebarSelection != .prompts {
                                    BrowseModePicker()
                                }
                            }
                            ToolbarItemGroup(placement: .primaryAction) {
                                FilterMenu(savingSearch: $savingSearch)
                                // On iPhone the entry pane's + isn't on screen with the list, so offer it here.
                                if horizontalSizeClass == .compact {
                                    Menu("More", systemImage: "ellipsis.circle") {
                                        newEntryMenu
                                        Divider()
                                        Button("Export…", systemImage: "square.and.arrow.up") { model.showingExport = true }
                                        Button("Import Day One Export…", systemImage: "square.and.arrow.down") { model.showingImportPicker = true }
                                    }
                                    Button("New Entry", systemImage: "square.and.pencil") { model.newEntry() }
                                }
                            }
                        }
                        #endif
                        .alert("Save Search", isPresented: $savingSearch) {
                            TextField("Name", text: $savedSearchName)
                            Button("Save") {
                                model.saveCurrentSearch(named: savedSearchName.isEmpty ? (model.searchText.isEmpty ? "Search" : model.searchText) : savedSearchName)
                                savedSearchName = ""
                            }
                            Button("Cancel", role: .cancel) { savedSearchName = "" }
                        } message: {
                            Text("Keeps the current words and filters in the sidebar.")
                        }
                } detail: {
                    if let id = model.selectedEntryID, model.entry(id: id) != nil {
                        EntryEditorView(entryID: id)
                            .id(id)
                    } else if let id = model.selectedEntryID, let trashed = model.trashedEntry(id: id) {
                        TrashedEntryView(entry: trashed)
                    } else {
                        EmptyDetailView()
                    }
                }
                .onChange(of: model.selectedEntryID) { _, id in
                    if id != nil { compactColumn = .detail }
                }
                .onChange(of: model.sidebarSelection) { _, _ in
                    compactColumn = .content
                }
                #if os(iOS)
                .onChange(of: compactColumn) { _, column in
                    // Back from the editor on iPhone: clear the pick so the same entry can be opened again.
                    if horizontalSizeClass == .compact, column != .detail { model.selectedEntryID = nil }
                }
                #endif
            }
        }
        .fileImporter(isPresented: $model.showingImportPicker, allowedContentTypes: [.zip]) { result in
            if case .success(let url) = result {
                Task { await model.openDayOneExport(url) }
            }
        }
        .fileImporter(isPresented: $model.showingFolderPicker, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.chooseFolder(url) }
        }
        .sheet(isPresented: Binding(get: { model.isImportFlowActive },
                                    set: { if !$0 { model.cancelImport() } })) {
            ImportFlowView()
        }
        .sheet(isPresented: $model.showingSettings) {
            NavigationStack { SettingsView() }
        }
        .sheet(isPresented: $model.showingExport) {
            ExportSheet()
        }
        .entrySheets()
        .onOpenURL { model.handle(url: $0) }
        .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil },
                                                             set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var contentColumn: some View {
        switch (model.sidebarSelection, model.browseMode) {
        case (.stats, _): StatsView()
        case (.prompts, _): PromptsView()
        case (.trash, _): EntryListView()
        case (_, .calendar): CalendarView()
        case (_, .map): EntryMapView()
        case (_, .media): MediaGridView()
        default: EntryListView()
        }
    }

    private var tagSuggestions: [TagCount] {
        let text = model.searchText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return [] }
        return Array(model.tagCounts.filter { $0.tag.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }.prefix(5))
    }

    /// Blank entry, or start from a template.
    @ViewBuilder
    private var newEntryMenu: some View {
        Button("New Entry", systemImage: "square.and.pencil") { model.newEntry() }
        Menu("New from Template", systemImage: "doc.on.doc") {
            ForEach(model.templates) { template in
                Button(template.name) { model.newEntry(from: template) }
            }
        }
    }
}

struct BrowseModePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Picker("View", selection: $model.browseMode) {
            ForEach(BrowseMode.allCases) { mode in
                Label(mode.title, systemImage: mode.icon).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .fixedSize()
    }
}

// MARK: - When nothing is selected

/// The big journal icon with its numbers: entries, streak, media, days and On This Day.
struct EmptyDetailView: View {
    @Environment(AppModel.self) private var model

    private var journal: String? { if case .journal(let name)? = model.sidebarSelection { return name }; return nil }
    private var summary: JournalSummary? { model.summaries[journal ?? ""] }

    var body: some View {
        let color = journal.map { model.style(for: $0).swiftUIColor } ?? Color(red: 0.25, green: 0.7, blue: 1.0)
        VStack(spacing: 14) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8).fill(color.gradient).frame(width: 112, height: 150)
                RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.18)).frame(width: 6, height: 150).offset(x: 7)
            }
            Text(journal ?? "All Entries").font(.system(size: 40, weight: .bold)).multilineTextAlignment(.center)
            if let first = summary?.firstYear, let last = summary?.lastYear {
                Text(first == last ? String(first) : "\(first) – \(last)").font(.title3).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(stats.enumerated()), id: \.offset) { index, item in
                        if index > 0 { divider }
                        stat(item.0, item.1)
                    }
                }
                // A narrow pane: two rows instead of squeezing the numbers.
                Grid(horizontalSpacing: 28, verticalSpacing: 18) {
                    GridRow { ForEach(0..<3, id: \.self) { stat(stats[$0].0, stats[$0].1) } }
                    GridRow { ForEach(3..<5, id: \.self) { stat(stats[$0].0, stats[$0].1) } }
                }
            }
            .padding(.top, 16)
            if summary == nil && !model.entries.isEmpty {
                ProgressView().controlSize(.small).padding(.top, 8)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }

    private var stats: [(String, Int)] {
        [("ENTRIES", summary?.entries ?? model.journalCounts[journal ?? ""] ?? 0),
         ("CURRENT STREAK", summary?.currentStreak ?? 0),
         ("MEDIA", summary?.media ?? 0),
         ("DAYS", summary?.days ?? 0),
         ("ON THIS DAY", summary?.onThisDay ?? 0)]
    }

    private var divider: some View {
        Rectangle().fill(.quaternary).frame(width: 1, height: 44).padding(.horizontal, 18)
    }

    private func stat(_ title: String, _ value: Int) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).tracking(0.6).lineLimit(1)
            Text(value.formatted()).font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit().lineLimit(1)
        }
        .fixedSize()
    }
}

// MARK: - Mac middle column bar and search

#if os(macOS)
/// Top of the middle column on Mac: list / media / map / calendar, filter, and search.
struct MiddleColumnBar: View {
    @Environment(AppModel.self) private var model
    @Binding var savingSearch: Bool
    @State private var searching = false

    var body: some View {
        HStack(spacing: 10) {
            if model.sidebarSelection != .stats && model.sidebarSelection != .trash && model.sidebarSelection != .prompts {
                BrowseModePicker()
            }
            Spacer()
            FilterMenu(savingSearch: $savingSearch)
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
                .fixedSize()
            Button { searching.toggle() } label: {
                Label("Search", systemImage: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
            .keyboardShortcut("f", modifiers: .command)
            .help("Search entries (⌘F)")
            .popover(isPresented: $searching, arrowEdge: .bottom) {
                SearchPopover { searching = false }
            }
        }
        .font(.title3)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
#endif

/// Search as you type: matching tags first, then entries with the words, with a snippet around the match.
/// Click a tag for its entries; "Apply Filter" narrows the list to the search.
struct SearchPopover: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void
    @State private var query = ""
    @State private var results: (tags: [TagCount], hits: [SearchHit], total: Int) = ([], [], 0)
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title2)
                    .focused($focused)
                    .onSubmit { apply() }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
                }
            }
            .padding(14)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(results.tags) { item in
                        Button {
                            model.showEntries(withTag: item.tag)
                            close()
                        } label: {
                            HStack {
                                Image(systemName: "tag.fill").foregroundStyle(.tint)
                                Text(item.tag).fontWeight(.semibold)
                                Spacer()
                                Text(item.count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                    if !results.hits.isEmpty {
                        HStack {
                            Text("Journal Entries").font(.headline)
                            Spacer()
                            Button("Apply Filter (\(results.total.formatted()))") { apply() }.buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.quaternary.opacity(0.5))
                        ForEach(results.hits) { hit in
                            Button {
                                model.selectedEntryID = hit.entry.id
                                close()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hit.snippet).lineLimit(2).multilineTextAlignment(.leading)
                                    Text(hit.entry.date.formatted(date: .long, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    } else if !query.isEmpty && results.tags.isEmpty {
                        Text("No matches").foregroundStyle(.secondary).padding(20).frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .frame(width: 380, height: 460)
        .onAppear {
            query = model.searchText
            focused = true
        }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            results = model.searchResults(for: query)
        }
    }

    private func apply() {
        model.searchText = query
        close()
    }
}

// MARK: - A journal in its own window (Mac)

struct JournalWindowView: View {
    @Environment(AppModel.self) private var model
    let journal: String
    @State private var selected: String?

    var body: some View {
        NavigationSplitView {
            List(selection: $selected) {
                ForEach(model.entries.filter { $0.journal == journal && !$0.isConflictCopy }) { entry in
                    EntryRow(entry: entry, badge: false)
                        .tag(entry.id)
                }
            }
            .navigationTitle(journal)
            .navigationSplitViewColumnWidth(min: 280, ideal: 340)
            .toolbar {
                ToolbarItem {
                    Button("New Entry", systemImage: "square.and.pencil") { model.newEntry(in: journal) }
                }
            }
        } detail: {
            if let selected, model.entry(id: selected) != nil {
                EntryEditorView(entryID: selected, inWindow: true).id(selected)
            } else {
                ContentUnavailableView(journal, systemImage: "book.closed", description: Text("Pick an entry."))
            }
        }
    }
}
