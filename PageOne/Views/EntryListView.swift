import PageOneCore
import SwiftUI

struct EntryListView: View {
    @Environment(AppModel.self) private var model

    private struct MonthSection: Identifiable {
        let id: String
        let entries: [Entry]
    }

    private var sections: [MonthSection] {
        var order: [String] = []
        var groups: [String: [Entry]] = [:]
        for entry in model.visibleEntries {
            let key = entry.pinned ? "Pinned" : entry.date.formatted(.dateTime.month(.wide).year())
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(entry)
        }
        return order.map { MonthSection(id: $0, entries: groups[$0] ?? []) }
    }

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selectedEntryID) {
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
                    Text(downloadText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(sections) { section in
                Section(section.id) {
                    ForEach(section.entries) { entry in
                        EntryRow(entry: entry)
                            .tag(entry.id)
                            .contextMenu { actions(for: entry) }
                            #if os(iOS)
                            .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { model.delete(entry) } }
                            #endif
                    }
                }
            }
        }
        .searchable(text: $model.searchText, prompt: "Search entries")
        .navigationTitle(title)
        .overlay {
            if model.visibleEntries.isEmpty && !model.isLoading {
                if model.searchText.isEmpty {
                    ContentUnavailableView("No Entries", systemImage: "square.and.pencil",
                                           description: Text("Write your first entry, or import a Day One export."))
                } else {
                    ContentUnavailableView.search(text: model.searchText)
                }
            }
        }
        #if os(macOS)
        .navigationSplitViewColumnWidth(min: 260, ideal: 320)
        #endif
    }

    private var title: String {
        switch model.sidebarSelection {
        case .journal(let name): name
        case .starred: "Starred"
        case .onThisDay: "On This Day"
        case .conflicts: "Conflicts"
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

    @ViewBuilder
    private func actions(for entry: Entry) -> some View {
        Button(entry.starred ? "Unstar" : "Star", systemImage: entry.starred ? "star.slash" : "star") {
            var e = entry
            e.starred.toggle()
            model.save(e)
        }
        Button(entry.pinned ? "Unpin" : "Pin", systemImage: entry.pinned ? "pin.slash" : "pin") {
            var e = entry
            e.pinned.toggle()
            model.save(e)
        }
        Divider()
        Button("Move to Trash", systemImage: "trash", role: .destructive) { model.delete(entry) }
    }
}

struct EntryRow: View {
    @Environment(AppModel.self) private var model
    let entry: Entry

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.title.isEmpty ? "Untitled" : entry.title)
                        .font(.headline)
                        .lineLimit(1)
                    if entry.starred {
                        Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption)
                    }
                }
                Text(entry.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: entry.timeZone)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !entry.excerpt.isEmpty {
                    Text(entry.excerpt)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let place = entry.location?.displayName {
                    Label(place, systemImage: "mappin")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let first = entry.attachmentPaths.first, let url = model.attachmentURL(first, for: entry) {
                AttachmentThumbnail(url: url, size: 56)
            }
        }
        .padding(.vertical, 2)
    }
}
