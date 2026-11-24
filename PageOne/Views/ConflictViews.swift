import PageOneCore
import SwiftUI

/// Shown at the top of a conflict copy: explains what happened and lets the user pick a version.
struct ConflictBanner: View {
    @Environment(AppModel.self) private var model
    let copy: Entry
    /// Saves any pending edits to the copy before a choice is applied.
    let beforeResolving: () -> Void
    @State private var comparing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Changed on two devices", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text(model.original(of: copy) == nil
                 ? "This is another device's version of an entry that no longer exists. Keep it to make it a normal entry."
                 : "This entry was edited on two devices at the same time, so Page One kept both versions. This is the other device's version; nothing has been lost.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                if model.original(of: copy) != nil {
                    Button("Compare", systemImage: "rectangle.split.2x1") { comparing = true }
                    Button("Keep This Version") { resolve(.copy) }
                        .buttonStyle(.borderedProminent)
                    Button("Keep the Other") { resolve(.original) }
                } else {
                    Button("Keep as Entry") { resolve(.copy) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .sheet(isPresented: $comparing) {
            if let original = model.original(of: copy) {
                ConflictCompareView(original: original, copy: copy) { choice in
                    comparing = false
                    resolve(choice)
                }
            }
        }
    }

    private func resolve(_ choice: ConflictChoice) {
        beforeResolving()
        let latest = model.entry(id: copy.id) ?? copy
        model.resolveConflict(latest, keep: choice)
    }
}

/// Both versions side by side (stacked on iPhone), with a button under each.
struct ConflictCompareView: View {
    let original: Entry
    let copy: Entry
    let choose: (ConflictChoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        NavigationStack {
            Group {
                if sizeClass == .compact {
                    ScrollView {
                        VStack(spacing: 16) {
                            column(original, title: "In your journal", choice: .original)
                            column(copy, title: "Other device", choice: .copy)
                        }
                        .padding()
                    }
                } else {
                    HStack(alignment: .top, spacing: 16) {
                        ScrollView { column(original, title: "In your journal", choice: .original) }
                        Divider()
                        ScrollView { column(copy, title: "Other device", choice: .copy) }
                    }
                    .padding()
                }
            }
            .navigationTitle("Compare Versions")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 720, minHeight: 480)
        #endif
    }

    private func column(_ entry: Entry, title: String, choice: ConflictChoice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text("Saved \(entry.modified.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !entry.tags.isEmpty {
                Text(entry.tags.map { "#\($0)" }.joined(separator: " "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(entry.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            Button("Keep This Version") { choose(choice) }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
