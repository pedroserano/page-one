import PageOneCore
import SwiftUI

struct EntryListView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingEmptyTrash = false

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selectedEntryID) {
            if let problem = model.folderProblem {
                FolderProblemBanner(message: problem)
            }
            if let tag = model.tagFilter {
                filterHeader(icon: "tag", text: "Tag: \(tag)") { model.tagFilter = nil }
            }
            if !model.searchText.isEmpty {
                filterHeader(icon: "magnifyingglass", text: "Search: \(model.searchText)") { model.searchText = "" }
            }
            if model.sidebarSelection == .today {
                TodayHeader()
            }
            if model.sidebarSelection == .trash, !model.trashed.isEmpty {
                HStack {
                    Text("Entries here are deleted for good after 30 days.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Empty Trash", role: .destructive) { confirmingEmptyTrash = true }
                        .buttonStyle(.borderless)
                }
            }
            if !model.conflicts.isEmpty && model.sidebarSelection != .conflicts {
                Button {
                    model.sidebarSelection = .conflicts
                } label: {
                    Label(model.conflicts.count == 1
                          ? "1 entry was changed on two devices. Review it."
                          : "\(model.conflicts.count) entries were changed on two devices. Review them.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            }
            if model.entriesDownloading > 0 || model.attachmentsDownloading > 0 {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(downloadText).font(.callout).foregroundStyle(.secondary)
                }
            }
            ForEach(model.visibleSections) { section in
                Section {
                    ForEach(section.rows) { row in
                        EntryRow(entry: row.entry, badge: row.badge, pinnedSection: section.isPinned)
                            .tag(row.entry.id)
                            .contextMenu {
                                if model.sidebarSelection == .trash {
                                    Button("Restore", systemImage: "arrow.uturn.backward") { model.restoreFromTrash(row.entry) }
                                } else {
                                    EntryMenuContent(entry: row.entry, onToggleReading: nil)
                                }
                            }
                            #if os(iOS)
                            .swipeActions {
                                if model.sidebarSelection == .trash {
                                    Button("Restore", systemImage: "arrow.uturn.backward") { model.restoreFromTrash(row.entry) }.tint(.green)
                                } else {
                                    Button("Delete", systemImage: "trash", role: .destructive) { model.delete(row.entry) }
                                }
                            }
                            .swipeActions(edge: .leading) {
                                if model.sidebarSelection != .trash {
                                    Button(row.entry.pinned ? "Unpin" : "Pin", systemImage: row.entry.pinned ? "pin.slash" : "pin") {
                                        model.togglePin(row.entry)
                                    }
                                    .tint(.orange)
                                }
                            }
                            #endif
                    }
                } header: {
                    if !section.title.isEmpty {
                        Text(section.title)
                            .font(.title.bold())
                            .foregroundStyle(.primary)
                            .textCase(nil)
                            .padding(.vertical, 4)
                    }
                }
            }
        }
        .navigationTitle(title)
        .confirmationDialog("Delete \(model.trashed.count) entries forever?", isPresented: $confirmingEmptyTrash, titleVisibility: .visible) {
            Button("Empty Trash", role: .destructive) { model.emptyTrash() }
        } message: {
            Text("Their files and photos are removed from your journal folder. This can't be undone.")
        }
        .overlay {
            if model.visibleSections.isEmpty {
                if model.isScanning || model.isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Reading your journal…").foregroundStyle(.secondary)
                        if let progress = model.scanProgress {
                            Text("\(progress.done.formatted()) of \(progress.total.formatted()) entries").font(.callout).foregroundStyle(.tertiary)
                        }
                    }
                } else if !model.searchText.isEmpty || model.tagFilter != nil || model.filter.isActive {
                    ContentUnavailableView("No Matches", systemImage: "magnifyingglass", description: Text("Nothing matches the current search or filters."))
                } else {
                    ContentUnavailableView("No Entries", systemImage: "square.and.pencil",
                                           description: Text("Write your first entry, or import a Day One export."))
                }
            }
        }
    }

    private func filterHeader(icon: String, text: String, clear: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Button(action: clear) { Image(systemName: "xmark").font(.body.weight(.semibold)) }
                .buttonStyle(.plain)
                .help("Clear")
            Label(text, systemImage: icon).font(.headline).lineLimit(1)
            Spacer()
            Text("\(model.visibleEntries.count)").foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 4)
    }

    private var title: String {
        switch model.sidebarSelection {
        case .journal(let name): name
        case .starred: "Favorites"
        case .onThisDay: "On This Day"
        case .conflicts: "Conflicts"
        case .today: "Today"
        case .trash: "Trash"
        case .saved(let id): model.savedSearches.first { $0.id == id }?.name ?? "Search"
        default: "All Entries"
        }
    }

    private var downloadText: String {
        var parts: [String] = []
        if model.entriesDownloading > 0 {
            parts.append(model.entriesDownloading == 1 ? "1 entry" : "\(model.entriesDownloading) entries")
        }
        if model.attachmentsDownloading > 0 {
            parts.append(model.attachmentsDownloading == 1 ? "1 photo" : "\(model.attachmentsDownloading) photos")
        }
        return "Downloading \(parts.joined(separator: " and ")) from iCloud…"
    }
}

/// Shown when the journal folder can't be read. The list keeps showing what was there last time.
struct FolderProblemBanner: View {
    @Environment(AppModel.self) private var model
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Can't read your journal folder", systemImage: "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(.orange)
            Text(message).font(.callout).foregroundStyle(.secondary)
            Text("The entries below are what Page One last saw. Nothing has been deleted.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Try Again") { Task { await model.reload() } }
                Button("Choose Folder…") { model.showingFolderPicker = true }
                if model.folderURL != nil { Button("Show in Finder") { model.openFolder() } }
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .listRowSeparator(.hidden)
    }
}

/// Day One's filter menu: each item narrows the list; Clear All Filters resets them.
struct FilterMenu: View {
    @Environment(AppModel.self) private var model
    @Binding var savingSearch: Bool

    var body: some View {
        @Bindable var model = model
        Menu {
            Section("Filter by:") {
                Toggle("Photo", isOn: $model.filter.photo)
                Toggle("Audio", isOn: $model.filter.audio)
                Toggle("Video", isOn: $model.filter.video)
                Toggle("PDF", isOn: $model.filter.pdf)
                Toggle("Place", isOn: $model.filter.place)
                Toggle("Favorite", isOn: $model.filter.favorite)
                Menu("Tags") {
                    if model.allTags.isEmpty { Text("No tags yet") }
                    ForEach(model.allTags, id: \.self) { tag in
                        Toggle(tag, isOn: Binding(get: { model.filter.tags.contains(tag) },
                                                  set: { if $0 { model.filter.tags.insert(tag) } else { model.filter.tags.remove(tag) } }))
                    }
                }
                Toggle("Untagged", isOn: $model.filter.untagged)
                Menu("Date") {
                    Picker("Date", selection: $model.filter.range) {
                        ForEach(DateRangeFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
                Toggle("Checklist", isOn: $model.filter.checklist)
                Menu("Activity") {
                    if model.allActivities.isEmpty { Text("No activities (imported from Day One)") }
                    ForEach(model.allActivities, id: \.self) { activity in
                        Toggle(activity.capitalized, isOn: Binding(get: { model.filter.activities.contains(activity) },
                                                                   set: { if $0 { model.filter.activities.insert(activity) } else { model.filter.activities.remove(activity) } }))
                    }
                }
                Toggle("Music", isOn: $model.filter.music)
                Toggle("On This Day", isOn: $model.filter.onThisDay)
            }
            Divider()
            Button("Save Search…") { savingSearch = true }
                .disabled(!model.filter.isActive && model.searchText.isEmpty)
            Button("Clear All Filters", role: .destructive) { model.filter = EntryFilter() }
                .disabled(!model.filter.isActive)
        } label: {
            Label("Filter", systemImage: model.filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
    }
}

struct EntryRow: View {
    @Environment(AppModel.self) private var model
    let entry: Entry
    /// The weekday + date block, shown on the most recent entry of each day.
    let badge: Bool
    var pinnedSection = false

    var body: some View {
        let concealed = model.journalStyles[entry.journal]?.concealContent == true
        HStack(alignment: .top, spacing: 12) {
            if badge { DayBadge(entry: entry) }
            VStack(alignment: .leading, spacing: 3) {
                let text = RowText(entry: entry)
                if let title = text.title {
                    HStack(spacing: 6) {
                        Text(title).font(.headline).lineLimit(1)
                        if entry.starred { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption) }
                    }
                }
                if concealed {
                    Text("Content hidden").font(.callout).foregroundStyle(.secondary).italic()
                } else if !text.excerpt.isEmpty {
                    Text(text.excerpt)
                        .font(.body)
                        .foregroundStyle(text.title == nil ? .primary : .secondary)
                        .lineLimit(text.title == nil ? 3 : 2)
                }
                footer
            }
            Spacer(minLength: 0)
            if !concealed, let link = entry.attachmentPaths.first(where: { MediaKind(link: $0) == .photo }),
               let url = model.attachmentURL(link, for: entry) {
                AttachmentThumbnail(url: url, size: 64)
                    .overlay(alignment: .bottomLeading) {
                        let photos = entry.attachmentPaths.filter { MediaKind(link: $0) == .photo }.count
                        if photos > 1 {
                            Label("\(photos)", systemImage: "photo")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(.black.opacity(0.55), in: Capsule())
                                .foregroundStyle(.white)
                                .padding(4)
                        }
                    }
            }
        }
        .padding(.vertical, 3)
    }

    private var footer: some View {
        HStack(spacing: 0) {
            if pinnedSection { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).padding(.trailing, 4) }
            if !entry.tags.isEmpty {
                Text(entry.tags.joined(separator: ", ") + ", ").foregroundStyle(.tint)
            }
            Text(details).foregroundStyle(.secondary)
        }
        .font(.caption)
        .lineLimit(1)
    }

    private var details: String {
        var parts: [String] = []
        if pinnedSection || !badge && false {
            parts.append(entry.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: entry.timeZone).weekday(.abbreviated)) + zone)
        } else {
            parts.append(entry.date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: entry.timeZone)) + zone)
        }
        if let place = entry.location?.displayName { parts.append(place) }
        if let temp = entry.weather?.temperatureCelsius {
            parts.append("\(Pref.temperature(temp)) \(entry.weather?.conditions ?? "")".trimmingCharacters(in: .whitespaces))
        }
        return parts.joined(separator: ", ")
    }

    private var zone: String {
        Pref.bool(Pref.showTimezone) ? " " + (entry.timeZone.abbreviation(for: entry.date) ?? "") : ""
    }
}

/// Title and preview lines for a list row, following Settings > Appearance > Auto Title.
struct RowText {
    let title: String?
    let excerpt: String

    init(entry: Entry) {
        var lines: [String] = []
        for raw in entry.body.prefix(700).split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("![") || line.hasPrefix("> Missing") { continue }
            lines.append(line)
            if lines.count >= 5 { break }
        }
        guard let first = lines.first else { title = nil; excerpt = ""; return }
        var heading: String?
        if first.hasPrefix("#") {
            heading = first.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
        } else if Pref.bool(Pref.autoTitle), first.count < 100 {
            heading = first
        }
        let rest = (heading != nil ? Array(lines.dropFirst()) : lines).prefix(3).map { line -> String in
            if line.hasPrefix("- [ ] ") { return "☐ " + line.dropFirst(6) }
            if line.hasPrefix("- [x] ") { return "☑ " + line.dropFirst(6) }
            if line.hasPrefix("- ") || line.hasPrefix("* ") { return "• " + line.dropFirst(2) }
            return line
        }
        title = heading.flatMap { $0.isEmpty ? nil : String($0.replacingOccurrences(of: "**", with: "").prefix(100)) }
        excerpt = rest.joined(separator: "\n").replacingOccurrences(of: "**", with: "")
    }
}

/// "SAT / 21": the weekday and day of the month, on the most recent entry of each day.
struct DayBadge: View {
    let entry: Entry

    var body: some View {
        VStack(spacing: 0) {
            Text(weekday).font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            Text(day).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .frame(width: 52, height: 56)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.date.formatted(Date.FormatStyle(date: .complete, time: .omitted, timeZone: entry.timeZone)))
    }

    private var weekday: String {
        entry.date.formatted(Date.FormatStyle(timeZone: entry.timeZone).weekday(.abbreviated)).uppercased()
    }

    private var day: String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = entry.timeZone
        return String(format: "%02d", cal.component(.day, from: entry.date))
    }
}
