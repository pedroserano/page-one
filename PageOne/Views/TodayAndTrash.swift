import PageOneCore
import SwiftUI

/// Top of the Today list: the date, the streak, the prompt, and anything from this day in past years.
struct TodayHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let memories = EntrySearch.onThisDay(model.entries.filter { !$0.isConflictCopy })
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.title2.bold())
                Spacer()
                if model.stats.currentStreak > 0 {
                    Label("\(model.stats.currentStreak)", systemImage: "flame.fill").foregroundStyle(.orange)
                }
            }
            Button {
                model.newEntry(body: "# \(Prompts.prompt(for: .now))\n\n")
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Today's prompt", systemImage: "lightbulb").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                    Text(Prompts.prompt(for: .now)).font(.headline).foregroundStyle(.primary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            if !memories.isEmpty {
                Button { model.sidebarSelection = .onThisDay } label: {
                    Label("\(memories.count) on this day in past years", systemImage: "calendar.badge.clock")
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 6)
    }
}

/// A deleted entry, read-only, with Restore.
struct TrashedEntryView: View {
    @Environment(AppModel.self) private var model
    let entry: Entry

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label("In the trash", systemImage: "trash").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                MarkdownPreview(entry: entry) { _ in }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .toolbar {
            Button("Restore", systemImage: "arrow.uturn.backward") { model.restoreFromTrash(entry) }
        }
        .navigationTitle(entry.title.isEmpty ? "Untitled" : entry.title)
    }
}
