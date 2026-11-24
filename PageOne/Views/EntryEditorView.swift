import PageOneCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct EntryEditorView: View {
    @Environment(AppModel.self) private var model
    let entryID: String

    @State private var draft: Entry?
    @State private var tagsText = ""
    @State private var saveTask: Task<Void, Never>?
    @State private var photoItem: PhotosPickerItem?

    var body: some View {
        Group {
            if let draft {
                editor(for: draft)
            } else {
                ProgressView()
            }
        }
        .onAppear(perform: load)
        .onDisappear(perform: flush)
    }

    private func editor(for entry: Entry) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if entry.isConflictCopy {
                    ConflictBanner(copy: entry) { flush() }
                }
                header(for: entry)
                TextEditor(text: Binding(get: { draft?.body ?? "" }, set: { draft?.body = $0; scheduleSave() }))
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 320)
                if !entry.attachmentPaths.isEmpty {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(entry.attachmentPaths, id: \.self) { link in
                                if let url = model.attachmentURL(link, for: entry) {
                                    AttachmentThumbnail(url: url, size: 120)
                                }
                            }
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle(entry.title.isEmpty ? "New Entry" : entry.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItemGroup {
                PhotosPicker(selection: $photoItem, matching: .any(of: [.images, .videos])) {
                    Label("Add Photo", systemImage: "photo.badge.plus")
                }
                Button(entry.starred ? "Unstar" : "Star", systemImage: entry.starred ? "star.fill" : "star") {
                    draft?.starred.toggle()
                    scheduleSave(immediately: true)
                }
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await addPhoto(item) }
        }
    }

    private func header(for entry: Entry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                DatePicker("Date", selection: Binding(get: { draft?.date ?? .now }, set: { draft?.date = $0; scheduleSave() }))
                    .labelsHidden()
                    .environment(\.timeZone, entry.timeZone)
                Spacer()
                Picker("Journal", selection: Binding(get: { draft?.journal ?? "" }, set: { draft?.journal = $0; scheduleSave(immediately: true) })) {
                    ForEach(model.journals, id: \.self) { Text($0).tag($0) }
                }
                .fixedSize()
            }
            TextField("Tags, separated by commas", text: $tagsText)
                .textFieldStyle(.roundedBorder)
                .onSubmit(applyTags)
                .onChange(of: tagsText) { _, _ in scheduleSave() }
            HStack(spacing: 16) {
                if let place = entry.location?.displayName {
                    Label(place, systemImage: "mappin.and.ellipse")
                }
                if let weather = entry.weather, let temp = weather.temperatureCelsius {
                    Label("\(Int(temp.rounded()))°C \(weather.conditions ?? "")", systemImage: "cloud.sun")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: Saving

    private func load() {
        guard draft == nil, let entry = model.entry(id: entryID) else { return }
        draft = entry
        tagsText = entry.tags.joined(separator: ", ")
    }

    private func applyTags() {
        draft?.tags = tagsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Autosaves about a second after typing stops.
    private func scheduleSave(immediately: Bool = false) {
        saveTask?.cancel()
        saveTask = Task {
            if !immediately { try? await Task.sleep(for: .seconds(1)) }
            guard !Task.isCancelled else { return }
            flush()
        }
    }

    private func flush() {
        guard var entry = draft else { return }
        applyTags()
        entry.tags = draft?.tags ?? entry.tags
        // Gone from the model (trashed, or a conflict that was just resolved): never write it back.
        guard let current = model.entry(id: entryID), entry != current else { return }
        if let saved = model.save(entry) {
            draft?.relativePath = saved.relativePath
            draft?.modified = saved.modified
        }
    }

    private func addPhoto(_ item: PhotosPickerItem) async {
        defer { photoItem = nil }
        flush()
        guard let data = try? await item.loadTransferable(type: Data.self), let entry = draft else { return }
        let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
        if let updated = model.addPhoto(data, ext: ext, to: entry) {
            draft = updated
        }
    }
}
