import PageOneCore
import SwiftUI

/// Day One import in one sheet: reading the export → choosing journals → progress → report.
struct ImportFlowView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.isOpeningExport {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Reading the Day One export…")
                        .foregroundStyle(.secondary)
                }
                .padding(40)
            } else if let archive = model.pendingImport {
                ImportPreviewView(archive: archive)
            } else if let progress = model.importProgress {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Importing from Day One").font(.title2.bold())
                    ProgressView(value: progress) {
                        Text("Copying entries and media into your folder…")
                    } currentValueLabel: {
                        Text(progress.formatted(.percent.precision(.fractionLength(0))))
                    }
                }
                .padding(24)
            } else if let report = model.importReport {
                ImportReportView(report: report)
            }
        }
        .frame(minWidth: 380)
        .interactiveDismissDisabled(model.importProgress != nil || model.isOpeningExport)
    }
}

/// Lists the journals in the export so the user can skip or rename them before anything is written.
struct ImportPreviewView: View {
    @Environment(AppModel.self) private var model
    let archive: DayOneArchive

    @State private var included: Set<String> = []
    @State private var names: [String: String] = [:]
    @State private var updateIfNewer = true

    private var selected: [DayOneJournalSummary] { archive.journals.filter { included.contains($0.name) } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(archive.journals) { journal in
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: Binding(get: { included.contains(journal.name) },
                                                 set: { if $0 { included.insert(journal.name) } else { included.remove(journal.name) } })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(journal.name).font(.headline)
                                    Text(summary(of: journal))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if included.contains(journal.name) {
                                TextField("Import as", text: Binding(get: { names[journal.name] ?? journal.name },
                                                                     set: { names[journal.name] = $0 }))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.callout)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("Journals in this export")
                } footer: {
                    Text("Each journal becomes a folder of Markdown files. Use the same name as an existing journal to merge into it.")
                }
                Section {
                    Toggle("Update entries that changed in Day One since the last import", isOn: $updateIfNewer)
                } footer: {
                    Text("Entries already imported are never duplicated.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Import from Day One")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelImport() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(importTitle) { startImport() }
                        .disabled(selected.isEmpty)
                }
            }
        }
        .onAppear { included = Set(archive.journals.map(\.name)) }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 420)
        #endif
    }

    private var importTitle: String {
        let count = selected.reduce(0) { $0 + $1.entryCount }
        return count == 1 ? "Import 1 Entry" : "Import \(count) Entries"
    }

    private func summary(of journal: DayOneJournalSummary) -> String {
        var parts = ["\(journal.entryCount) entries", "\(journal.mediaCount) media"]
        if let first = journal.firstDate, let last = journal.lastDate {
            parts.append("\(first.formatted(.dateTime.year().month(.abbreviated))) – \(last.formatted(.dateTime.year().month(.abbreviated)))")
        }
        return parts.joined(separator: " · ")
    }

    private func startImport() {
        var renames: [String: String] = [:]
        for (original, name) in names {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, trimmed != original { renames[original] = trimmed }
        }
        let skipped = Set(archive.journals.map(\.name)).subtracting(included)
        let options = DayOneImportOptions(journalNames: renames, skippedJournals: skipped, updateIfNewer: updateIfNewer)
        Task { await model.runImport(options: options) }
    }
}

struct ImportReportView: View {
    @Environment(AppModel.self) private var model
    let report: DayOneImportReport

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Import Finished").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                GridRow { Text("Imported"); Text("\(report.imported)").bold() }
                GridRow { Text("Updated"); Text("\(report.updated)").bold() }
                GridRow { Text("Already imported"); Text("\(report.skipped)").bold() }
                GridRow { Text("Media copied"); Text("\(report.mediaCopied)").bold() }
                GridRow { Text("Missing media"); Text("\(report.missingMedia)").bold() }
            }
            if !report.errors.isEmpty || !report.warnings.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(report.errors, id: \.self) { Text($0).foregroundStyle(.red) }
                        ForEach(report.warnings, id: \.self) { Text($0).foregroundStyle(.secondary) }
                    }
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 200)
            }
            if report.reportURL != nil {
                Text("A full report was saved in your journal folder under .pageone.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Done") { model.cancelImport() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
    }
}
