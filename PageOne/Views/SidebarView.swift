import Charts
import PageOneCore
import SwiftUI

extension JournalStyle {
    var swiftUIColor: Color {
        switch color {
        case "red": .red
        case "pink": .pink
        case "purple": .purple
        case "indigo": .indigo
        case "blue": Color(red: 0.25, green: 0.7, blue: 1.0)
        case "teal": .teal
        case "green": .green
        case "yellow": .yellow
        case "brown": .brown
        case "gray": .gray
        default: .orange
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @State private var addingJournal = false
    @State private var newJournalName = ""
    @State private var editingJournal: String?
    @State private var showingMore = false

    var body: some View {
        @Bindable var model = model
        List(selection: $model.sidebarSelection) {
            Section {
                Label("Today", systemImage: "sun.horizon").tag(SidebarItem.today)
                Button {
                    withAnimation { showingMore.toggle() }
                } label: {
                    HStack {
                        Label("More", systemImage: "ellipsis.circle")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(showingMore ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showingMore {
                    Group {
                        Label("Favorites", systemImage: "star").tag(SidebarItem.starred)
                        Label("Stats", systemImage: "chart.bar").tag(SidebarItem.stats)
                        Label("Writing Prompts", systemImage: "lightbulb").tag(SidebarItem.prompts)
                        ForEach(model.savedSearches) { search in
                            Label(search.name, systemImage: "magnifyingglass")
                                .tag(SidebarItem.saved(search.id))
                                .contextMenu {
                                    Button("Delete Saved Search", systemImage: "trash", role: .destructive) { model.deleteSavedSearch(search) }
                                }
                        }
                        Button { model.showingExport = true } label: { Label("Export…", systemImage: "square.and.arrow.up") }
                            .buttonStyle(.plain)
                        Button { model.showingImportPicker = true } label: { Label("Import from Day One…", systemImage: "square.and.arrow.down") }
                            .buttonStyle(.plain)
                    }
                    .padding(.leading, 14)
                }
                Label("On This Day", systemImage: "calendar.badge.clock")
                    .badge(model.summaries[""]?.onThisDay ?? 0)
                    .tag(SidebarItem.onThisDay)
                if !model.conflicts.isEmpty {
                    Label("Conflicts", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .badge(model.conflicts.count)
                        .tag(SidebarItem.conflicts)
                }
            }

            Section {
                JournalRow(name: "All Entries", color: .secondary, count: model.journalCounts.values.reduce(0, +))
                    .tag(SidebarItem.all)
                ForEach(model.journals, id: \.self) { journal in
                    JournalRow(name: journal, color: model.style(for: journal).swiftUIColor, count: model.journalCounts[journal] ?? 0)
                        .tag(SidebarItem.journal(journal))
                        .contextMenu { journalMenu(journal) }
                }
                .onMove { model.moveJournals(from: $0, to: $1) }
            } header: {
                HStack {
                    Text("Journals")
                    Spacer(minLength: 8)
                    Button { addingJournal = true } label: {
                        Label("Add", systemImage: "plus.circle").labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.borderless)
                    .font(.callout.weight(.medium))
                    .textCase(nil)
                    .fixedSize()
                    .help("New journal")
                }
                .padding(.trailing, 6)
            }

            Section {
                Label("Trash", systemImage: "trash")
                    .badge(model.trashed.count)
                    .tag(SidebarItem.trash)
                #if os(macOS)
                SettingsLink { Label("Settings", systemImage: "gearshape") }
                    .buttonStyle(.plain)
                #else
                Button { model.showingSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                    .foregroundStyle(.primary)
                #endif
            }
        }
        .navigationTitle("Page One")
        .safeAreaInset(edge: .bottom) { FolderFooter().padding(.horizontal, 16).padding(.vertical, 10) }
        #if os(macOS)
        .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        #endif
        .alert("New Journal", isPresented: $addingJournal) {
            TextField("Name", text: $newJournalName)
            Button("Create") {
                model.createJournal(named: newJournalName)
                newJournalName = ""
            }
            Button("Cancel", role: .cancel) { newJournalName = "" }
        }
        .sheet(item: Binding(get: { editingJournal.map(JournalName.init) }, set: { editingJournal = $0?.name })) { item in
            JournalEditSheet(journal: item.name)
        }
    }

    /// Right-click menu for a journal, like Day One's (without Export / Open In: the files are already Markdown).
    @ViewBuilder
    private func journalMenu(_ journal: String) -> some View {
        Button("New Entry") { model.newEntry(in: journal) }
        Divider()
        Button("Journal Settings") { editingJournal = journal }
        Menu("Sort By") {
            ForEach(JournalSort.allCases) { sort in
                Button {
                    var style = model.style(for: journal)
                    style.sort = sort
                    model.updateJournal(journal, newName: journal, style: style)
                } label: {
                    if model.style(for: journal).sort == sort { Label(sort.rawValue, systemImage: "checkmark") } else { Text(sort.rawValue) }
                }
            }
        }
        Divider()
        #if os(macOS)
        Button("Open in New Window") { openWindow(id: "journal", value: journal) }
        Divider()
        #endif
        Button("Move Up") { model.moveJournal(journal, by: -1) }.disabled(model.journals.first == journal)
        Button("Move Down") { model.moveJournal(journal, by: 1) }.disabled(model.journals.last == journal)
    }
}

private struct JournalName: Identifiable {
    let name: String
    var id: String { name }
}

/// A journal in the sidebar: a coloured chip, the name, and how many entries it has.
struct JournalRow: View {
    let name: String
    let color: Color
    let count: Int

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 4)
                .fill(color.gradient)
                .frame(width: 12, height: 22)
            Text(name)
            Spacer()
            Text(count.formatted())
                .font(.callout.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Bottom of the sidebar: where the journal folder is. Click to open it in Finder (or Files).
struct FolderFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Button { model.openFolder() } label: {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                    Text(model.folderDisplayName).lineLimit(1).truncationMode(.middle)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(model.folderURL.map { "\($0.path(percentEncoded: false))\nClick to open in Finder" } ?? "")
            Spacer(minLength: 4)
            if model.isScanning {
                if let progress = model.scanProgress {
                    Text("\(progress.done.formatted()) / \(progress.total.formatted())").monospacedDigit()
                }
                ProgressView().controlSize(.mini).help("Reading your journal folder…")
            }
            let streak = model.stats.currentStreak
            if streak > 0 {
                Label("\(streak)", systemImage: "flame.fill").foregroundStyle(.orange).help("\(streak)-day streak")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private var icon: String {
        if model.folderProblem != nil { return "exclamationmark.triangle.fill" }
        return model.folderIsInICloud ? "icloud" : "folder"
    }
}

/// Edit a journal: name, description, colour, sort order, where it shows up, default template and more.
struct JournalEditSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let journal: String
    @State private var name = ""
    @State private var style = JournalStyle()
    @State private var confirmingDelete = false

    var body: some View {
        let summary = model.summaries[journal]
        VStack(spacing: 14) {
            Text("\((summary?.entries ?? model.journalCounts[journal] ?? 0).formatted()) entries • \((summary?.media ?? 0).formatted()) photos")
                .font(.headline)
            Form {
                TextField("Journal Name:", text: $name)
                LabeledContent("Description:") {
                    TextEditor(text: $style.summary)
                        .frame(height: 70)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(.quaternary))
                }
                Picker("Color:", selection: $style.color) {
                    ForEach(JournalStyle.colors, id: \.self) { color in
                        Label {
                            Text(color.capitalized)
                        } icon: {
                            Circle().fill(JournalStyle(color: color).swiftUIColor).frame(width: 12, height: 12)
                        }
                        .tag(color)
                    }
                }
                Picker("Sort Order:", selection: $style.sort) {
                    ForEach(JournalSort.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Show in All Entries:", isOn: $style.showInAllEntries)
                Toggle("Show in On This Day:", isOn: $style.showInOnThisDay)
                Toggle("Show in Calendar Day View:", isOn: $style.showInCalendar)
                Picker("Default Template:", selection: Binding(get: { style.defaultTemplate ?? "" }, set: { style.defaultTemplate = $0.isEmpty ? nil : $0 })) {
                    Text("None").tag("")
                    ForEach(model.templates) { Text($0.name).tag($0.name) }
                }
                Toggle("Conceal Content:", isOn: $style.concealContent)
            }
            #if os(macOS)
            .formStyle(.columns)
            #else
            .formStyle(.grouped)
            #endif
            HStack {
                Button("Delete Journal", role: .destructive) { confirmingDelete = true }
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Update") {
                    model.updateJournal(journal, newName: name, style: style)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        #if os(macOS)
        .frame(width: 480)
        #endif
        .onAppear {
            name = journal
            style = model.style(for: journal)
        }
        .confirmationDialog("Delete \u{201C}\(journal)\u{201D}?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Move Journal Folder to Trash", role: .destructive) {
                model.deleteJournal(journal)
                dismiss()
            }
        } message: {
            Text("The journal's folder and all its entries move to the Trash. You can put the folder back from there.")
        }
    }
}

// MARK: - Stats

/// Year at a glance: totals, streaks, and entries per month. Worked out in the background.
struct StatsView: View {
    @Environment(AppModel.self) private var model
    @State private var year = Calendar.current.component(.year, from: .now)
    @State private var stats: JournalStats?

    private struct MonthCount: Identifiable {
        let month: Int
        let count: Int
        var id: Int { month }
        var name: String { Calendar.current.shortMonthSymbols[month] }
    }

    private struct Key: Equatable { let year: Int; let entries: Int }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Button("Previous Year", systemImage: "chevron.left") { year -= 1 }.labelStyle(.iconOnly)
                    Text(String(year)).font(.title2.bold().monospacedDigit())
                    Button("Next Year", systemImage: "chevron.right") { year += 1 }.labelStyle(.iconOnly)
                        .disabled(year >= Calendar.current.component(.year, from: .now))
                    if stats == nil { ProgressView().controlSize(.small) }
                }
                .buttonStyle(.borderless)
                let s = stats ?? JournalStats()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                    tile("Entries", s.entries, "square.and.pencil")
                    tile("Days Journaled", s.daysJournaled, "calendar")
                    tile("Words", s.words, "text.word.spacing")
                    tile("Photos & Media", s.media, "photo")
                    tile("Current Streak", s.currentStreak, "flame")
                    tile("Longest Streak", s.longestStreak, "trophy")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Entries by month").font(.headline)
                    let months = s.entriesByMonth.enumerated().map { MonthCount(month: $0.offset, count: $0.element) }
                    Chart(months) { item in
                        BarMark(x: .value("Month", item.name), y: .value("Entries", item.count)).foregroundStyle(.tint)
                    }
                    .chartXScale(domain: months.map(\.name))
                    .frame(height: 200)
                }
            }
            .padding()
        }
        .navigationTitle("Stats")
        .task(id: Key(year: year, entries: model.entries.count)) {
            let snapshot = model.entries
            let chosen = year
            stats = await Task.detached(priority: .userInitiated) {
                StatsCalculator.stats(snapshot.filter { !$0.isConflictCopy }, year: chosen)
            }.value
        }
    }

    private func tile(_ title: String, _ value: Int, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value.formatted()).font(.title.bold().monospacedDigit())
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Writing prompts

/// Every prompt, to start an entry from. (Prompts no longer appear in every new entry.)
struct PromptsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section("Today's prompt") {
                promptRow(Prompts.prompt(for: .now), highlighted: true)
            }
            Section("More prompts") {
                ForEach(Prompts.all, id: \.self) { promptRow($0, highlighted: false) }
            }
        }
        .navigationTitle("Writing Prompts")
    }

    private func promptRow(_ prompt: String, highlighted: Bool) -> some View {
        Button {
            model.newEntry(body: "# \(prompt)\n\n")
        } label: {
            HStack {
                Text(prompt).font(highlighted ? .headline : .body).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "square.and.pencil").foregroundStyle(.tint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
