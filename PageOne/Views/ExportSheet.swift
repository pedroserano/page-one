import PageOneCore
import SwiftUI

/// Export everything, one journal, or what's in the list now, as PDF, Markdown or Day One JSON.
struct ExportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    enum Scope: Hashable { case all, current, journal(String) }

    @State private var scope = Scope.all
    @State private var format = ExportFormat.pdf
    @State private var working = false
    @State private var exported: URL?
    @State private var saving = false

    private var selection: [Entry] {
        switch scope {
        case .all: model.entries.filter { !$0.isConflictCopy }
        case .current: model.visibleEntries
        case .journal(let name): model.entries.filter { $0.journal == name && !$0.isConflictCopy }
        }
    }

    private var name: String {
        switch scope {
        case .all: "Page One Journal"
        case .current: "Page One Selection"
        case .journal(let name): name
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Entries", selection: $scope) {
                    Text("All Entries").tag(Scope.all)
                    Text("Current List (\(model.visibleEntries.count))").tag(Scope.current)
                    ForEach(model.journals, id: \.self) { Text($0).tag(Scope.journal($0)) }
                }
                Picker("Format", selection: $format) {
                    ForEach(ExportFormat.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Section {
                    Text(description).font(.callout).foregroundStyle(.secondary)
                }
                if let exported {
                    Section {
                        Label(exported.lastPathComponent, systemImage: "doc.fill")
                        ShareLink(item: exported) { Label("Share…", systemImage: "square.and.arrow.up") }
                        Button("Save to Files…", systemImage: "folder") { saving = true }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Export")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Export \(selection.count)") { Task { await run() } }
                            .disabled(selection.isEmpty)
                    }
                }
            }
            .fileMover(isPresented: $saving, file: exported) { result in
                if case .success = result { dismiss() }
            }
            .onChange(of: scope) { _, _ in exported = nil }
            .onChange(of: format) { _, _ in exported = nil }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 360)
        #endif
    }

    private var description: String {
        switch format {
        case .pdf: "A printable book: a cover page, each entry with its date, place and weather, and its photos."
        case .markdown: "One Markdown file with every entry, plus an attachments folder, zipped together."
        case .dayOne: "A Day One JSON export. Import it in Day One with Settings > Import > Day One JSON."
        }
    }

    private func run() async {
        working = true
        defer { working = false }
        do {
            exported = try await model.export(selection, format: format, name: name)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}
