import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var addingJournal = false
    @State private var newJournalName = ""

    var body: some View {
        @Bindable var model = model
        List(selection: $model.sidebarSelection) {
            Section {
                Label("All Entries", systemImage: "tray.full").tag(SidebarItem.all)
                Label("Starred", systemImage: "star").tag(SidebarItem.starred)
                Label("On This Day", systemImage: "calendar.badge.clock").tag(SidebarItem.onThisDay)
                if !model.conflicts.isEmpty {
                    Label("Conflicts", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .badge(model.conflicts.count)
                        .tag(SidebarItem.conflicts)
                }
            }
            Section("Journals") {
                ForEach(model.journals, id: \.self) { journal in
                    Label(journal, systemImage: "book.closed")
                        .badge(model.entries.filter { $0.journal == journal && !$0.isConflictCopy }.count)
                        .tag(SidebarItem.journal(journal))
                }
                Button("New Journal…", systemImage: "plus") { addingJournal = true }
                    .buttonStyle(.borderless)
            }
        }
        .navigationTitle("Page One")
        #if os(macOS)
        .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        #endif
        .alert("New Journal", isPresented: $addingJournal) {
            TextField("Name", text: $newJournalName)
            Button("Create") {
                model.createJournal(named: newJournalName)
                newJournalName = ""
            }
            Button("Cancel", role: .cancel) { newJournalName = "" }
        }
    }
}
