import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var showingZipPicker = false
    @State private var showingSettings = false

    var body: some View {
        @Bindable var model = model
        Group {
            if model.folderURL == nil {
                OnboardingView()
            } else {
                NavigationSplitView {
                    SidebarView()
                } content: {
                    EntryListView()
                        .toolbar {
                            ToolbarItem(placement: .primaryAction) {
                                Button("New Entry", systemImage: "square.and.pencil") { model.newEntry() }
                            }
                            ToolbarItem {
                                Menu("More", systemImage: "ellipsis.circle") {
                                    Button("Import Day One Export…", systemImage: "square.and.arrow.down") { showingZipPicker = true }
                                    #if os(iOS)
                                    Button("Settings", systemImage: "gear") { showingSettings = true }
                                    #endif
                                }
                            }
                        }
                } detail: {
                    if let id = model.selectedEntryID, model.entry(id: id) != nil {
                        EntryEditorView(entryID: id)
                            .id(id)
                    } else {
                        ContentUnavailableView("No Entry Selected", systemImage: "book.closed",
                                               description: Text("Pick an entry or start a new one."))
                    }
                }
            }
        }
        .fileImporter(isPresented: $showingZipPicker, allowedContentTypes: [.zip]) { result in
            if case .success(let url) = result {
                Task { await model.importDayOne(from: url) }
            }
        }
        .sheet(isPresented: Binding(get: { model.importProgress != nil || model.importReport != nil },
                                    set: { if !$0 { model.importReport = nil } })) {
            ImportProgressView()
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack { SettingsView() }
        }
        .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil },
                                                             set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}
