import PageOneCore
import SwiftUI
import UniformTypeIdentifiers
#if canImport(FoundationModels)
import FoundationModels
#endif
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The items of Day One's entry menu, used for both the right-click menu and the ••• button:
/// counts, Edit ▸ (Move, Copy, Tag, Date, Location ▸, Pin, Favorite), Version History, Copy Entry URL, Share,
/// Export ▸, Open In ▸, Create Entry Image, Entry Highlights, Trash.
struct EntryMenuContent: View {
    @Environment(AppModel.self) private var model
    let entry: Entry
    /// In the editor, "Read" / "Edit" lives at the top of the menu; in the list it's omitted.
    let onToggleReading: (() -> Void)?

    private var fileURL: URL? {
        guard let path = entry.relativePath else { return nil }
        return model.store?.url(for: path)
    }

    var body: some View {
        // The entry as it is now (the menu may have been built from an older copy).
        let entry = model.entry(id: entry.id) ?? entry
        Section {
            Text("Words  \(entry.wordCount.formatted())")
            Text("Characters  \(entry.body.count.formatted())")
        }
        Section {
            if let onToggleReading {
                Button("Read / Edit", systemImage: "book") { onToggleReading() }
            }
            Menu("Edit", systemImage: "pencil") {
                Menu("Move to…") {
                    ForEach(model.journals, id: \.self) { journal in
                        Button(journal) { model.move(entry, to: journal) }.disabled(journal == entry.journal)
                    }
                }
                Menu("Copy to…") {
                    ForEach(model.journals, id: \.self) { journal in
                        Button(journal) { model.copy(entry, to: journal) }
                    }
                }
                Button("Tag") { model.entrySheet = .tags(entry) }
                Button("Date") { model.entrySheet = .date(entry) }
                Menu("Location") {
                    if entry.location != nil {
                        Button("Open in Apple Maps") { model.openMap(for: entry, google: false) }
                        Button("Open in Google Maps") { model.openMap(for: entry, google: true) }
                        Divider()
                        Button("Copy Address") { model.copyAddress(for: entry) }
                        Divider()
                        Button("Remove") { model.removeLocation(entry) }
                    }
                    Button(entry.location == nil ? "Add Location…" : "Edit") { model.entrySheet = .location(entry) }
                }
                Button(entry.pinned ? "Unpin" : "Pin") { model.togglePin(entry) }
                Button(entry.starred ? "Unfavorite" : "Favorite") { model.toggleFavorite(entry) }
            }
            Button("Version History", systemImage: "clock.arrow.circlepath") { model.entrySheet = .versions(entry) }
        }
        Section {
            Button("Copy Entry URL", systemImage: "doc.on.doc") { copy("pageone://entry/\(entry.id)") }
            if let fileURL {
                ShareLink(item: fileURL) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            Menu("Export", systemImage: "arrow.up.doc") {
                ForEach(ExportFormat.allCases) { format in
                    Button(format.rawValue) { Task { await export(entry, format) } }
                }
            }
            Menu("Open In…", systemImage: "arrow.up.forward.app") {
                openInItems
            }
        }
        Section {
            Button("Create Entry Image") { model.entrySheet = .image(entry) }
            Button("Entry Highlights") { model.entrySheet = .highlights(entry) }
        }
        Section {
            Button("Trash", systemImage: "trash", role: .destructive) { model.delete(entry) }
        }
    }

    @ViewBuilder
    private var openInItems: some View {
        if let fileURL {
            #if os(macOS)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
            Button("Default Markdown App") { NSWorkspace.shared.open(fileURL) }
            #endif
            Button("Obsidian") {
                var components = URLComponents(string: "obsidian://open")!
                components.queryItems = [URLQueryItem(name: "path", value: fileURL.path(percentEncoded: false))]
                if let url = components.url {
                    #if os(macOS)
                    NSWorkspace.shared.open(url)
                    #else
                    UIApplication.shared.open(url)
                    #endif
                }
            }
        }
    }

    private func copy(_ string: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        #else
        UIPasteboard.general.string = string
        #endif
    }

    private func export(_ entry: Entry, _ format: ExportFormat) async {
        do {
            let url = try await model.export([entry], format: format, name: entry.title.isEmpty ? "Entry" : entry.title)
            #if os(macOS)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            #endif
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}

/// The ••• button.
struct EntryMoreMenu: View {
    let entry: Entry
    let onToggleReading: () -> Void

    var body: some View {
        Menu {
            EntryMenuContent(entry: entry, onToggleReading: onToggleReading)
        } label: {
            Label("More", systemImage: "ellipsis")
        }
    }
}

/// Presents whichever sheet the menus asked for.
struct EntrySheetHost: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var model = model
        content.sheet(item: $model.entrySheet) { sheet in
            switch sheet {
            case .versions(let e): VersionHistoryView(entry: e)
            case .image(let e): EntryImageSheet(entry: e)
            case .highlights(let e): HighlightsSheet(entry: e)
            case .date(let e): EntryDateSheet(entry: e)
            case .tags(let e): TagPickerSheet(entry: e)
            case .copyTo(let e): EntryDateSheet(entry: e)
            case .location(let e): LocationEditSheet(entry: e)
            }
        }
    }
}

extension View {
    func entrySheets() -> some View { modifier(EntrySheetHost()) }
}

struct EntryDateSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let entry: Entry
    @State private var date = Date.now

    var body: some View {
        VStack(spacing: 14) {
            Text("Entry Date").font(.headline)
            DatePicker("Date", selection: $date)
                .datePickerStyle(.graphical)
                .environment(\.timeZone, entry.timeZone)
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Save") {
                    model.change(entry) { $0.date = date }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 340)
        .onAppear { date = entry.date }
    }
}

struct LocationEditSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let entry: Entry
    @State private var name = ""
    @State private var latitude = ""
    @State private var longitude = ""

    var body: some View {
        VStack(spacing: 14) {
            Text("Location").font(.headline)
            Form {
                TextField("Place:", text: $name)
                TextField("Latitude:", text: $latitude)
                TextField("Longitude:", text: $longitude)
            }
            #if os(macOS)
            .formStyle(.columns)
            #endif
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Save") {
                    model.change(entry) {
                        let lat = Double(latitude), lon = Double(longitude)
                        if name.isEmpty && lat == nil { $0.location = nil; return }
                        var l = $0.location ?? EntryLocation()
                        l.name = name.isEmpty ? nil : name
                        l.latitude = lat
                        l.longitude = lon
                        $0.location = l
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 340)
        .onAppear {
            name = entry.location?.name ?? ""
            latitude = entry.location?.latitude.map { String($0) } ?? ""
            longitude = entry.location?.longitude.map { String($0) } ?? ""
        }
    }
}

// MARK: - Tags

/// Add and remove an entry's tags: search, sort by name / count / recent, tap a tag to toggle it.
struct TagPicker: View {
    @Environment(AppModel.self) private var model
    let entry: Entry
    var onClose: (() -> Void)?
    @State private var query = ""
    @State private var sort = Sort.count

    enum Sort: String, CaseIterable, Identifiable {
        case name = "textformat", count = "number", recent = "clock"
        var id: String { rawValue }
    }

    var body: some View {
        let entry = model.entry(id: entry.id) ?? entry
        let current = Set(entry.tags.map { $0.lowercased() })
        VStack(spacing: 0) {
            HStack {
                Text(entry.tags.isEmpty ? "No tags" : entry.tags.joined(separator: ", ")).font(.headline).lineLimit(1)
                Spacer()
                if let onClose { Button(action: onClose) { Image(systemName: "xmark") }.buttonStyle(.plain) }
            }
            .padding(12)
            Divider()
            HStack {
                TextField("Search or add a tag", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addTyped(entry) }
                Picker("Sort", selection: $sort) {
                    ForEach(Sort.allCases) { Image(systemName: $0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(10)
            List {
                let typed = query.trimmingCharacters(in: .whitespaces)
                if !typed.isEmpty, !model.tagCounts.contains(where: { $0.tag.caseInsensitiveCompare(typed) == .orderedSame }) {
                    Button { addTyped(entry) } label: { Label("Add \u{201C}\(typed)\u{201D}", systemImage: "plus") }
                }
                ForEach(tags) { item in
                    Button {
                        model.change(entry) { e in
                            if let index = e.tags.firstIndex(where: { $0.caseInsensitiveCompare(item.tag) == .orderedSame }) { e.tags.remove(at: index) } else { e.tags.append(item.tag) }
                        }
                    } label: {
                        HStack {
                            Text(item.tag).fontWeight(current.contains(item.tag.lowercased()) ? .bold : .regular)
                            if current.contains(item.tag.lowercased()) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            Spacer()
                            Text("\(item.count)").foregroundStyle(.tint).monospacedDigit()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
        }
        .frame(minWidth: 300, idealWidth: 320, minHeight: 360, idealHeight: 420)
    }

    private var tags: [TagCount] {
        var list = model.tagCounts
        let typed = query.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty { list = list.filter { $0.tag.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
        switch sort {
        case .name: return list.sorted { $0.tag.localizedStandardCompare($1.tag) == .orderedAscending }
        case .count: return list
        case .recent:
            let recent = model.entries.prefix(400).flatMap(\.tags)
            var seen: [String] = []
            for tag in recent where !seen.contains(tag) { seen.append(tag) }
            let rank = Dictionary(uniqueKeysWithValues: seen.enumerated().map { ($1, $0) })
            return list.sorted { (rank[$0.tag] ?? 9_999) < (rank[$1.tag] ?? 9_999) }
        }
    }

    private func addTyped(_ entry: Entry) {
        let typed = query.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard !typed.isEmpty else { return }
        model.change(entry) { if !$0.tags.contains(where: { $0.caseInsensitiveCompare(typed) == .orderedSame }) { $0.tags.append(typed) } }
        query = ""
    }
}

struct TagPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let entry: Entry

    var body: some View {
        TagPicker(entry: entry) { dismiss() }
    }
}

// MARK: - Version history

/// Earlier versions of the entry's file kept by iCloud Drive (or the file provider), newest first.
struct VersionHistoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let entry: Entry

    struct Version: Identifiable {
        let id: Int
        let date: Date
        let device: String
        let text: String
        let version: NSFileVersion
    }

    @State private var versions: [Version] = []
    @State private var selected: Int?

    var body: some View {
        NavigationStack {
            Group {
                if versions.isEmpty {
                    ContentUnavailableView("No Earlier Versions", systemImage: "clock.arrow.circlepath",
                                           description: Text("Earlier versions appear here when your journal folder is in iCloud Drive or another provider that keeps file versions."))
                } else {
                    List(selection: $selected) {
                        ForEach(versions) { version in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(version.date.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                                Text(version.device).font(.caption).foregroundStyle(.secondary)
                                Text(EntryCodec.decode(version.text, relativePath: "v.md", journal: "").excerpt)
                                    .font(.callout).lineLimit(3)
                            }
                            .tag(version.id)
                        }
                    }
                }
            }
            .navigationTitle("Version History")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Restore") { restore() }.disabled(selected == nil)
                }
            }
        }
        .frame(minWidth: 420, minHeight: 420)
        .task { load() }
    }

    private func load() {
        guard let path = entry.relativePath, let url = model.store?.url(for: path) else { return }
        let others = NSFileVersion.otherVersionsOfItem(at: url) ?? []
        versions = others.enumerated().compactMap { index, version in
            guard let text = try? String(contentsOf: version.url, encoding: .utf8) else { return nil }
            return Version(id: index, date: version.modificationDate ?? .distantPast,
                           device: version.localizedNameOfSavingComputer ?? "This device", text: text, version: version)
        }
        .sorted { $0.date > $1.date }
    }

    private func restore() {
        guard let selected, let version = versions.first(where: { $0.id == selected }),
              let path = entry.relativePath, let url = model.store?.url(for: path) else { return }
        do {
            try version.version.replaceItem(at: url, options: [])
            Task { await model.reload() }
            dismiss()
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Entry image

/// A shareable card: the entry's photo, title, date, place and opening lines.
struct EntryImageSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let entry: Entry
    @State private var rendered: URL?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            ScrollView {
                card.frame(width: 360).clipShape(RoundedRectangle(cornerRadius: 16)).shadow(radius: 8).padding()
            }
            .navigationTitle("Entry Image")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .confirmationAction) {
                    if let rendered {
                        ShareLink(item: rendered) { Label("Share", systemImage: "square.and.arrow.up") }
                        Button("Save…") { saving = true }
                    }
                }
            }
            .fileMover(isPresented: $saving, file: rendered) { _ in }
        }
        .frame(minWidth: 420, minHeight: 600)
        .task { render() }
    }

    private var photo: CGImage? {
        guard let link = entry.attachmentPaths.first(where: { MediaKind(link: $0) == .photo }),
              let url = model.attachmentURL(link, for: entry) else { return nil }
        return AttachmentThumbnail.thumbnail(url: url, maxPixels: 1080)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let photo {
                Image(decorative: photo, scale: 1).resizable().scaledToFill().frame(width: 360, height: 240).clipped()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(entry.date.formatted(date: .complete, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                Text(entry.title.isEmpty ? "Untitled" : entry.title).font(.title2.bold())
                Text(entry.excerpt).font(.callout).lineLimit(6)
                HStack {
                    if let place = entry.location?.displayName { Label(place, systemImage: "mappin").font(.caption) }
                    Spacer()
                    Text("Page One").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                }
                .foregroundStyle(.secondary)
            }
            .padding(18)
        }
        .frame(width: 360)
        .background(Color(red: 1, green: 0.97, blue: 0.93))
        .foregroundStyle(.black)
    }

    @MainActor
    private func render() {
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        guard let image = renderer.cgImage,
              let destination = Optional(FileManager.default.temporaryDirectory.appending(path: "\(entry.title.isEmpty ? "Entry" : EntryFileNaming.sanitize(entry.title)).png")),
              let writer = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(writer, image, nil)
        if CGImageDestinationFinalize(writer) { rendered = destination }
    }
}

// MARK: - Highlights

/// A short on-device summary of the entry, using Apple's on-device model where available.
struct HighlightsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let entry: Entry
    @State private var text: String?
    @State private var message = "Reading your entry…"

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Generated on this device. Nothing leaves it.", systemImage: "lock.shield")
                        .font(.caption).foregroundStyle(.secondary)
                    if let text {
                        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
                            .textSelection(.enabled)
                    } else {
                        HStack { ProgressView(); Text(message).foregroundStyle(.secondary) }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Entry Highlights")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .frame(minWidth: 420, minHeight: 320)
        .task { await generate() }
    }

    private func generate() async {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard SystemLanguageModel.default.isAvailable else {
                text = "Highlights need Apple Intelligence turned on for this device."
                return
            }
            do {
                let session = LanguageModelSession(instructions: "You help someone look back on their own journal. Be warm, brief and specific. Never invent details.")
                let response = try await session.respond(to: """
                    Write three short bullet points (starting with "- ") capturing the highlights of this journal entry, \
                    then one line starting with "Mood:" naming the overall mood in a few words.

                    \(entry.body.prefix(6000))
                    """)
                text = response.content
            } catch {
                text = "Couldn't create highlights: \(error.localizedDescription)"
            }
            return
        }
        #endif
        text = "Entry Highlights need a device with Apple Intelligence (iOS 26 or macOS 26 and later)."
    }
}
