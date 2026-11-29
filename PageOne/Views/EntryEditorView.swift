import PageOneCore
import Photos
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
#if canImport(JournalingSuggestions) && os(iOS)
import JournalingSuggestions
#endif
#if canImport(MapKit)
import MapKit
#endif

struct EntryEditorView: View {
    @Environment(AppModel.self) private var model
    let entryID: String
    /// True in an entry's own window (close closes the window instead of clearing the selection).
    var inWindow = false

    @State private var draft: Entry?
    @State private var lastModelBody = ""
    @State private var saveTask: Task<Void, Never>?
    @State private var photoItem: PhotosPickerItem?
    @State private var selection: TextSelection?
    @State private var reading = false
    @State private var revealed = false
    @State private var quickLookURL: URL?
    @State private var choosingFile = false
    @State private var recordingVideo = false
    @State private var recordingAudio = false
    @State private var scanning = false
    @State private var choosingPhoto = false
    @State private var editingDate = false
    @State private var editingTags = false
    @State private var showingFormatBar = Pref.bool(Pref.showFormattingBar)
    @FocusState private var bodyFocused: Bool

    var body: some View {
        Group {
            if let draft {
                editor(for: draft)
            } else {
                ProgressView()
            }
        }
        .onAppear(perform: load)
        .onDisappear {
            flush()
            model.discardIfEmpty(id: entryID)
        }
        // Changes made from menus (pin, tags, move, date…) arrive through the model; take them into the draft.
        .onChange(of: model.entry(id: entryID)) { _, latest in
            guard let latest, let current = draft, latest != current else { lastModelBody = latest?.body ?? lastModelBody; return }
            if current.body == lastModelBody {
                draft = latest
            } else {
                var merged = current
                merged.tags = latest.tags; merged.starred = latest.starred; merged.pinned = latest.pinned
                merged.journal = latest.journal; merged.date = latest.date; merged.location = latest.location
                merged.weather = latest.weather; merged.extraFrontMatter = latest.extraFrontMatter
                merged.relativePath = latest.relativePath; merged.modified = latest.modified
                draft = merged
            }
            lastModelBody = latest.body
        }
    }

    private var bodyBinding: Binding<String> {
        Binding(get: { draft?.body ?? "" }, set: { draft?.body = $0; scheduleSave() })
    }

    private var concealed: Bool {
        guard let draft else { return false }
        return model.journalStyles[draft.journal]?.concealContent == true && !revealed
    }

    private func editor(for entry: Entry) -> some View {
        VStack(spacing: 0) {
            #if os(macOS)
            header(for: entry)
            #endif
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if entry.isConflictCopy {
                        ConflictBanner(copy: entry) { flush() }
                    }
                    if reading {
                        MarkdownPreview(entry: entry) { quickLookURL = $0 }
                            .contentShape(Rectangle())
                            .onTapGesture { startEditing() }
                    } else {
                        if showingFormatBar { FormatBar { apply($0) } }
                        TextEditor(text: bodyBinding, selection: $selection)
                            .font(Self.bodyFont)
                            .lineSpacing(4)
                            .focused($bodyFocused)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 360)
                            .accessibilityLabel("Entry text")
                        attachmentStrip(for: entry)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .overlay {
                if concealed {
                    ZStack {
                        Rectangle().fill(.background)
                        VStack(spacing: 10) {
                            Image(systemName: "eye.slash").font(.largeTitle).foregroundStyle(.secondary)
                            Text("This journal's content is concealed").foregroundStyle(.secondary)
                            Button("Reveal") { revealed = true }.buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
            bottomBar(for: entry)
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar(for: entry) }
        #endif
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await addPhoto(item) }
        }
        .photosPicker(isPresented: $choosingPhoto, selection: $photoItem, matching: .any(of: [.images, .videos]))
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.item]) { result in
            guard case .success(let url) = result else { return }
            attach { model.addAttachment(file: url, to: $0) }
        }
        .sheet(isPresented: $recordingAudio) {
            AudioRecorderSheet { file, transcript in
                attach { model.addAttachment(file: file, to: $0, label: "Audio recording",
                                             extraText: transcript.map { "> " + $0.replacingOccurrences(of: "\n", with: "\n> ") }) }
            }
        }
        #if os(macOS)
        .sheet(isPresented: $recordingVideo) {
            VideoRecorderSheet { file in attach { model.addAttachment(file: file, to: $0) } }
        }
        #else
        .fullScreenCover(isPresented: $recordingVideo) {
            VideoCaptureView { file in attach { model.addAttachment(file: file, to: $0) } }
                .ignoresSafeArea()
        }
        #endif
        #if os(iOS)
        .fullScreenCover(isPresented: $scanning) {
            DocumentScannerView { pdf in
                attach { model.addAttachment(data: pdf, ext: "pdf", to: $0, label: "Scanned document") }
            }
            .ignoresSafeArea()
        }
        #endif
        .quickLookPreview($quickLookURL)
    }

    /// The font and size chosen in Settings > Appearance.
    static var bodyFont: Font { EditorFont.current }

    private func dateTitle(_ entry: Entry) -> String {
        entry.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: entry.timeZone).weekday(.abbreviated))
            + (Pref.bool(Pref.showTimezone) ? " " + (entry.timeZone.abbreviation(for: entry.date) ?? "") : "")
    }

    // MARK: Header

    #if os(macOS)
    /// Close (top left), the date, then ••• + and >> on the right, drawn inside the entry pane.
    private func header(for entry: Entry) -> some View {
        HStack(spacing: 12) {
            Button {
                flush()
                if inWindow { NSApp.keyWindow?.performClose(nil) } else { model.selectedEntryID = nil }
            } label: {
                Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 34, height: 34)
                    .background(.quaternary.opacity(0.7), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Close entry")
            dateButton(for: entry)
            Spacer(minLength: 8)
            HStack(spacing: 14) {
                EntryMoreMenu(entry: entry, onToggleReading: { flush(); reading.toggle() })
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                Button { flush(); model.newEntry() } label: { Image(systemName: "plus") }
                    .buttonStyle(.plain)
                    .help("New entry")
            }
            .font(.title3)
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(.quaternary.opacity(0.7), in: Capsule())
            if !inWindow {
                Button {
                    withAnimation { model.columnVisibility = model.focusMode ? .all : .detailOnly }
                } label: {
                    Image(systemName: model.focusMode ? "chevron.left.2" : "chevron.right.2")
                        .font(.title3).frame(width: 34, height: 34)
                        .background(.quaternary.opacity(0.7), in: Circle())
                }
                .buttonStyle(.plain)
                .help(model.focusMode ? "Show sidebar and list" : "Focus on this entry")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
    #else
    @ToolbarContentBuilder
    private func toolbar(for entry: Entry) -> some ToolbarContent {
        ToolbarItem(placement: .principal) { dateButton(for: entry) }
        ToolbarItemGroup(placement: .primaryAction) {
            EntryMoreMenu(entry: entry, onToggleReading: { flush(); reading.toggle() })
            Button("New Entry", systemImage: "plus") { flush(); model.newEntry() }
        }
        ToolbarItem(placement: .primaryAction) {
            Button(model.focusMode ? "Show Sidebar and List" : "Focus on Entry",
                   systemImage: model.focusMode ? "chevron.left.2" : "chevron.right.2") {
                withAnimation { model.columnVisibility = model.focusMode ? .all : .detailOnly }
            }
        }
    }
    #endif

    /// "Sat, Nov 21, 2026 at 2:40 PM EST": click to change the date and time.
    private func dateButton(for entry: Entry) -> some View {
        Button { editingDate = true } label: {
            Text(dateTitle(entry)).font(.headline).lineLimit(1)
        }
        .buttonStyle(.plain)
        .help("Change date and time")
        .popover(isPresented: $editingDate) {
            DatePicker("Date", selection: Binding(get: { draft?.date ?? .now }, set: { draft?.date = $0; scheduleSave() }))
                .datePickerStyle(.graphical)
                .environment(\.timeZone, entry.timeZone)
                .padding()
                .frame(minWidth: 320)
                .presentationCompactAdaptation(.popover)
        }
    }

    // MARK: Bottom bar

    /// Journal, tags, word count, weather, place; then the tag, attach and formatting buttons.
    /// Hovering the details shows more, as in Day One. Clicking a tag lists that tag's entries.
    private func bottomBar(for entry: Entry) -> some View {
        HStack(spacing: 14) {
            Menu {
                ForEach(model.journals, id: \.self) { journal in
                    Button(journal) { draft?.journal = journal; scheduleSave(immediately: true) }
                }
            } label: {
                Text(entry.journal)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .foregroundStyle(model.style(for: entry.journal).swiftUIColor)
            .fixedSize()
            ForEach(entry.tags, id: \.self) { tag in
                Button(tag) { model.showEntries(withTag: tag) }
                    .buttonStyle(.plain)
                    .fontWeight(.bold)
                    .foregroundStyle(.secondary)
                    .help("Show entries tagged \(tag)")
            }
            if Pref.bool(Pref.showWordCount) {
                Text("\(entry.wordCount.formatted()) Words")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .hoverPopover {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(entry.wordCount.formatted()) Words")
                            Text("\(entry.body.count.formatted()) Characters")
                        }
                        .padding(12)
                    }
            }
            if let weather = entry.weather, let temp = weather.temperatureCelsius {
                Text("\(Pref.temperature(temp)) \(weather.conditions ?? "")")
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .hoverPopover { WeatherPopover(weather: weather, date: entry.date).padding(12) }
            }
            if let place = entry.location?.displayName {
                Text(place)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .hoverPopover { PlacePopover(location: entry.location).frame(width: 260, height: 170) }
            }
            Spacer(minLength: 8)
            if entry.starred { Image(systemName: "star.fill").foregroundStyle(.yellow).help("Favorite") }
            if entry.pinned { Image(systemName: "pin.fill").foregroundStyle(.orange).help("Pinned") }
            Button { editingTags = true } label: {
                Image(systemName: "tag")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Tags")
            .popover(isPresented: $editingTags) {
                TagPicker(entry: entry) { editingTags = false }.presentationCompactAdaptation(.popover)
            }
            attachMenu(for: entry)
            #if canImport(JournalingSuggestions) && os(iOS)
            if Pref.bool(Pref.labsSuggestions) {
                JournalingSuggestionsPicker {
                    Image(systemName: "sparkles")
                } onCompletion: { suggestion in
                    // Take what we need out of the suggestion here; it isn't Sendable, so it can't cross to the main actor.
                    nonisolated(unsafe) let suggestion = suggestion
                    let title = suggestion.title
                    let photos = await suggestion.content(forType: JournalingSuggestion.Photo.self)
                    let files = photos.map(\.photo)
                    await useSuggestion(title: title, photoFiles: files)
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("Journaling Suggestions")
            }
            #endif
            formatMenu
        }
        .font(.callout)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }

    /// The paperclip: edit details, add media, apply a template.
    private func attachMenu(for entry: Entry) -> some View {
        Menu {
            Menu("Move") {
                ForEach(model.journals, id: \.self) { journal in
                    Button(journal) { draft?.journal = journal; scheduleSave(immediately: true) }.disabled(journal == entry.journal)
                }
            }
            Button("Tag") { editingTags = true }
            Menu("Location") {
                Button("Use Current Location") { Task { await useCurrentLocation() } }
                if entry.location != nil {
                    Button("Open in Apple Maps") { model.openMap(for: entry, google: false) }
                    Button("Remove") { draft?.location = nil; scheduleSave(immediately: true) }
                }
                Button("Edit…") { flush(); model.entrySheet = .location(entry) }
            }
            Button("Date") { editingDate = true }
            Button(entry.starred ? "Remove Favorite" : "Mark as Favorite") { draft?.starred.toggle(); scheduleSave(immediately: true) }
            Menu("Activity") {
                ForEach(["Stationary", "Biking", "Eating", "Automotive", "Train", "Flying", "Walking", "Running"], id: \.self) { activity in
                    Button {
                        draft?.setDayOneValue("activity", activity)
                        scheduleSave(immediately: true)
                    } label: {
                        if entry.dayOneValue("activity")?.caseInsensitiveCompare(activity) == .orderedSame { Label(activity, systemImage: "checkmark") } else { Text(activity) }
                    }
                }
                if entry.dayOneValue("activity") != nil {
                    Divider()
                    Button("Remove Activity", role: .destructive) { draft?.setDayOneValue("activity", nil); scheduleSave(immediately: true) }
                }
            }
            Menu("Template") {
                if model.templates.isEmpty { Text("No templates") }
                ForEach(model.templates) { template in
                    Button(template.name) { insertTemplate(template) }
                }
            }
            Divider()
            Button("Photo or Video…") { choosingPhoto = true }
            Button("Record Video…") { recordingVideo = true }
            Button("Record Audio…") { recordingAudio = true }
            Button("Browse Files…") { choosingFile = true }
            Button("Add Media from Today") { Task { await addMediaFromToday() } }
            #if os(iOS)
            if DocumentScannerView.isSupported { Button("Scan Document…") { scanning = true } }
            #endif
        } label: {
            Image(systemName: "paperclip")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .fixedSize()
        .accessibilityLabel("Attach and edit")
    }

    /// The "Aa" menu: headings, lists, quotes, code and inline styles. Works in reading mode too.
    private var formatMenu: some View {
        Menu {
            Button("Fonts…", systemImage: "textformat") { openFontSettings() }
            Button("Clear", systemImage: "xmark") { apply(.clear) }
            Divider()
            Button("Code Span", systemImage: "chevron.left.forwardslash.chevron.right") { apply(.code) }
            Divider()
            Button("Quote Block", systemImage: "text.quote") { apply(.quote) }
            Button("Code Block", systemImage: "rectangle") { apply(.codeBlock) }
            Button("Rule Line", systemImage: "minus") { apply(.rule) }
            Divider()
            Button("List", systemImage: "list.bullet") { apply(.bullet) }
            Button("Check List", systemImage: "checklist") { apply(.checklist) }
            Button("Numbered List", systemImage: "list.number") { apply(.numbered) }
            Divider()
            ForEach(1...6, id: \.self) { level in
                Button("Header \(level)") { apply(.heading(level)) }
            }
            Divider()
            Button("Bold", systemImage: "bold") { apply(.bold) }.keyboardShortcut("b", modifiers: .command)
            Button("Italic", systemImage: "italic") { apply(.italic) }.keyboardShortcut("i", modifiers: .command)
            Button("Highlight", systemImage: "highlighter") { apply(.highlight) }
            Menu("Text & Highlight Color", systemImage: "paintpalette") {
                Section("Text") {
                    ForEach(FormatPalette.colors, id: \.name) { color in
                        Button(color.name) { apply(.textColor(color.hex)) }
                    }
                }
                Section("Highlight") {
                    ForEach(FormatPalette.highlights, id: \.name) { color in
                        Button(color.name) { apply(.highlightColor(color.hex)) }
                    }
                }
            }
            Button("Strikethrough", systemImage: "strikethrough") { apply(.strike) }
            Button("Underline", systemImage: "underline") { apply(.underline) }
            Button("Link", systemImage: "link") { apply(.link) }.keyboardShortcut("k", modifiers: .command)
        } label: {
            Text("Aa")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .fixedSize()
        .help("Formatting")
    }

    private func openFontSettings() {
        #if os(macOS)
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        #else
        model.showingSettings = true
        #endif
    }

    @ViewBuilder
    private func attachmentStrip(for entry: Entry) -> some View {
        if !entry.attachmentPaths.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(entry.attachmentPaths, id: \.self) { link in
                        if let url = model.attachmentURL(link, for: entry) {
                            Button { quickLookURL = url } label: { AttachmentThumbnail(url: url, size: 120) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Open \((link as NSString).lastPathComponent)")
                        }
                    }
                }
            }
        }
    }

    // MARK: Formatting

    private func startEditing() {
        reading = false
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            bodyFocused = true
        }
    }

    private func apply(_ format: MarkdownFormat) {
        guard var text = draft?.body else { return }
        if reading { reading = false }
        var range = text.endIndex..<text.endIndex
        if case .selection(let selected) = selection?.indices,
           selected.lowerBound >= text.startIndex, selected.upperBound <= text.endIndex {
            range = selected
        }
        let newRange = format.apply(to: &text, range: range)
        draft?.body = text
        selection = TextSelection(range: newRange)
        bodyFocused = true
        scheduleSave()
    }

    private func insertTemplate(_ template: EntryTemplate) {
        guard var d = draft else { return }
        let rendered = template.render(date: d.date)
        d.body += (d.body.isEmpty || d.body.hasSuffix("\n\n") ? "" : "\n\n") + rendered
        for tag in template.tags where !d.tags.contains(tag) { d.tags.append(tag) }
        draft = d
        if reading { reading = false }
        scheduleSave(immediately: true)
    }

    private func useCurrentLocation() async {
        let (place, _) = await MetadataCapture.capture(location: true, weather: false)
        guard let place else { return }
        draft?.location = place
        scheduleSave(immediately: true)
    }

    /// Adds the photos taken on the entry's day from the Photos library.
    private func addMediaFromToday() async {
        guard let entry = draft else { return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            model.errorMessage = "Page One needs access to your photos to add media from today. You can allow it in System Settings > Privacy."
            return
        }
        var calendar = Calendar.current
        calendar.timeZone = entry.timeZone
        let start = calendar.startOfDay(for: entry.date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@ AND mediaType == %d", start as NSDate, end as NSDate, PHAssetMediaType.image.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let assets = PHAsset.fetchAssets(with: options)
        guard assets.count > 0 else { model.errorMessage = "No photos from that day were found."; return }
        var added = 0
        for index in 0..<min(assets.count, 30) {
            let asset = assets.object(at: index)
            let result: (Data, String)? = await withCheckedContinuation { continuation in
                let request = PHImageRequestOptions()
                request.isNetworkAccessAllowed = true
                request.deliveryMode = .highQualityFormat
                PHImageManager.default().requestImageDataAndOrientation(for: asset, options: request) { data, uti, _, _ in
                    guard let data else { continuation.resume(returning: nil); return }
                    let ext = uti.flatMap { UTType($0)?.preferredFilenameExtension } ?? "jpg"
                    continuation.resume(returning: (data, ext))
                }
            }
            if let (data, ext) = result {
                attach { model.addAttachment(data: data, ext: ext, to: $0) }
                added += 1
            }
        }
        AppLog.shared.info("Added \(added) photos from \(start.formatted(.iso8601.year().month().day()))")
    }

    // MARK: Saving

    private func load() {
        guard draft == nil, let entry = model.entry(id: entryID) else { return }
        draft = entry
        lastModelBody = entry.body
        reading = !entry.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !entry.isConflictCopy
        // A blank entry opens with the cursor ready at the top of the page, with no click needed.
        if entry.body.isEmpty {
            Task {
                for delay in [0.05, 0.2, 0.5, 1.0] {
                    try? await Task.sleep(for: .seconds(delay))
                    selection = TextSelection(insertionPoint: draft?.body.startIndex ?? "".startIndex)
                    bodyFocused = true
                }
            }
        }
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
        guard let entry = draft else { return }
        // Gone from the model (trashed, or a conflict that was just resolved): never write it back.
        guard let current = model.entry(id: entryID) else { return }
        var toSave = entry
        // Location and weather can arrive after the editor opened.
        if toSave.location == nil { toSave.location = current.location }
        if toSave.weather == nil { toSave.weather = current.weather }
        guard toSave != current else { return }
        if let saved = model.save(toSave) {
            draft?.relativePath = saved.relativePath
            draft?.modified = saved.modified
            draft?.tags = saved.tags
            lastModelBody = saved.body
        }
    }

    /// Saves pending edits, runs an attachment action, and takes the updated entry as the new draft.
    private func attach(_ action: (Entry) -> Entry?) {
        flush()
        guard let entry = draft, let updated = action(entry) else { return }
        draft = updated
        lastModelBody = updated.body
    }

    private func addPhoto(_ item: PhotosPickerItem) async {
        defer { photoItem = nil }
        guard let data = try? await item.loadTransferable(type: Data.self) else { return }
        let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
        attach { model.addAttachment(data: data, ext: ext, to: $0) }
    }

    #if canImport(JournalingSuggestions) && os(iOS)
    /// Starts from an Apple Journaling Suggestion: its title, plus any photos.
    private func useSuggestion(title: String, photoFiles: [URL]) async {
        if draft?.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            draft?.body = "# \(title)\n\n"
            flush()
        }
        for file in photoFiles {
            attach { model.addAttachment(file: file, to: $0) }
        }
    }
    #endif
}

// MARK: - Hover popovers

/// Shows a popover while the pointer rests on a view (Mac); a tap shows it on touch screens.
struct HoverPopover<Bubble: View>: ViewModifier {
    @State private var shown = false
    @State private var task: Task<Void, Never>?
    @ViewBuilder let bubble: () -> Bubble

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                task?.cancel()
                task = Task {
                    try? await Task.sleep(for: .milliseconds(inside ? 400 : 120))
                    if !Task.isCancelled { shown = inside }
                }
            }
            #if os(iOS)
            .onTapGesture { shown.toggle() }
            #endif
            .popover(isPresented: $shown, arrowEdge: .top) {
                bubble().presentationCompactAdaptation(.popover).allowsHitTesting(false)
            }
    }
}

extension View {
    func hoverPopover<Bubble: View>(@ViewBuilder _ bubble: @escaping () -> Bubble) -> some View {
        modifier(HoverPopover(bubble: bubble))
    }
}

/// Temperature, conditions and the moon phase for the entry's date.
struct WeatherPopover: View {
    let weather: EntryWeather
    let date: Date

    var body: some View {
        let moon = Self.moon(on: date)
        VStack(alignment: .leading, spacing: 10) {
            Label {
                VStack(alignment: .leading) {
                    if let temp = weather.temperatureCelsius { Text(Pref.temperature(temp)) }
                    Text(weather.conditions ?? "").foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: Self.symbol(for: weather)).font(.title2)
            }
            Label {
                VStack(alignment: .leading) {
                    Text(String(format: "%.2f", moon.phase).replacingOccurrences(of: "0.", with: "."))
                    Text(moon.name).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: moon.symbol).font(.title2)
            }
        }
    }

    static func symbol(for weather: EntryWeather) -> String {
        let text = ((weather.conditions ?? "") + " " + (weather.code ?? "")).lowercased()
        if text.contains("rain") || text.contains("drizzle") { return "cloud.rain" }
        if text.contains("snow") { return "cloud.snow" }
        if text.contains("thunder") || text.contains("storm") { return "cloud.bolt" }
        if text.contains("fog") || text.contains("mist") { return "cloud.fog" }
        if text.contains("clear") || text.contains("sunny") { return "sun.max" }
        if text.contains("partly") { return "cloud.sun" }
        return "cloud"
    }

    /// Moon phase from the date (0 = new, 0.5 = full), without any network.
    static func moon(on date: Date) -> (phase: Double, name: String, symbol: String) {
        let synodic = 29.530588853
        let days = (date.timeIntervalSince1970 - 947_182_440) / 86_400   // from the new moon of 6 Jan 2000
        var age = days.truncatingRemainder(dividingBy: synodic)
        if age < 0 { age += synodic }
        let phase = age / synodic
        switch phase {
        case ..<0.03: return (phase, "New Moon", "moonphase.new.moon")
        case ..<0.22: return (phase, "Waxing Crescent", "moonphase.waxing.crescent")
        case ..<0.28: return (phase, "First Quarter", "moonphase.first.quarter")
        case ..<0.47: return (phase, "Waxing Gibbous", "moonphase.waxing.gibbous")
        case ..<0.53: return (phase, "Full Moon", "moonphase.full.moon")
        case ..<0.72: return (phase, "Waning Gibbous", "moonphase.waning.gibbous")
        case ..<0.78: return (phase, "Last Quarter", "moonphase.last.quarter")
        case ..<0.97: return (phase, "Waning Crescent", "moonphase.waning.crescent")
        default: return (phase, "New Moon", "moonphase.new.moon")
        }
    }
}

/// A small map of the entry's place.
struct PlacePopover: View {
    let location: EntryLocation?

    var body: some View {
        if let lat = location?.latitude, let lon = location?.longitude {
            Map(initialPosition: .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                                            span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)))) {
                Marker(location?.displayName ?? "Entry", coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
            }
            .mapControls {}
        } else {
            Text(location?.displayName ?? "").padding()
        }
    }
}

// MARK: - Formatting

/// A Markdown edit applied to the selection (or the cursor's line).
enum MarkdownFormat: Hashable, Identifiable {
    case bold, italic, strike, underline, highlight, code, codeBlock, quote, rule, bullet, checklist, numbered, link, clear
    case heading(Int)
    case textColor(String), highlightColor(String)
    var id: Self { self }

    static var barItems: [MarkdownFormat] { [.bold, .italic, .heading(2), .bullet, .checklist, .quote, .link] }

    var title: String {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .strike: "Strikethrough"
        case .underline: "Underline"
        case .highlight: "Highlight"
        case .code: "Code Span"
        case .codeBlock: "Code Block"
        case .quote: "Quote"
        case .rule: "Rule Line"
        case .bullet: "Bulleted List"
        case .checklist: "Checklist"
        case .numbered: "Numbered List"
        case .link: "Link"
        case .clear: "Clear Formatting"
        case .heading(let n): "Header \(n)"
        case .textColor: "Text Color"
        case .highlightColor: "Highlight Color"
        }
    }

    var icon: String {
        switch self {
        case .bold: "bold"
        case .italic: "italic"
        case .strike: "strikethrough"
        case .underline: "underline"
        case .highlight: "highlighter"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .codeBlock: "rectangle"
        case .quote: "text.quote"
        case .rule: "minus"
        case .bullet: "list.bullet"
        case .checklist: "checklist"
        case .numbered: "list.number"
        case .link: "link"
        case .clear: "xmark"
        case .heading: "textformat.size"
        case .textColor: "paintpalette"
        case .highlightColor: "highlighter"
        }
    }

    /// Changes `text` and returns the range to select afterwards.
    func apply(to text: inout String, range: Range<String.Index>) -> Range<String.Index> {
        let lower = text.distance(from: text.startIndex, to: range.lowerBound)
        let upper = text.distance(from: text.startIndex, to: range.upperBound)
        func index(_ offset: Int) -> String.Index { text.index(text.startIndex, offsetBy: min(max(offset, 0), text.count)) }

        func wrap(_ open: String, _ close: String) -> Range<String.Index> {
            let selected = String(text[range])
            // Wrapped already? Take the markers off again.
            if selected.hasPrefix(open), selected.hasSuffix(close), selected.count >= open.count + close.count {
                let inner = String(selected.dropFirst(open.count).dropLast(close.count))
                text.replaceSubrange(range, with: inner)
                return index(lower)..<index(lower + inner.count)
            }
            text.replaceSubrange(range, with: open + selected + close)
            return index(lower + open.count)..<index(upper + open.count)
        }

        switch self {
        case .bold: return wrap("**", "**")
        case .italic: return wrap("*", "*")
        case .strike: return wrap("~~", "~~")
        case .underline: return wrap("<u>", "</u>")
        case .highlight: return wrap("==", "==")
        case .textColor(let hex): return wrap("<span style=\"color:\(hex)\">", "</span>")
        case .highlightColor(let hex): return wrap("<mark style=\"background:\(hex)\">", "</mark>")
        case .code: return wrap("`", "`")
        case .codeBlock:
            let selected = String(text[range])
            let block = "```\n" + selected + "\n```"
            text.replaceSubrange(range, with: block)
            return index(lower + 4)..<index(lower + 4 + selected.count)
        case .rule:
            let insertion = "\n\n---\n\n"
            text.replaceSubrange(range, with: insertion)
            return index(lower + insertion.count)..<index(lower + insertion.count)
        case .link:
            let selected = String(text[range])
            let label = selected.isEmpty ? "link" : selected
            text.replaceSubrange(range, with: "[\(label)](https://)")
            let urlStart = lower + label.count + 3
            return index(urlStart)..<index(urlStart + "https://".count)
        case .clear:
            var selected = String(text[range])
            for marker in ["**", "~~", "==", "<u>", "</u>", "</span>", "</mark>", "`", "*"] { selected = selected.replacingOccurrences(of: marker, with: "") }
            selected = selected.replacingOccurrences(of: #"<(span|mark) style="[^"]*">"#, with: "", options: .regularExpression)
            let lines = selected.components(separatedBy: "\n").map(Self.strippingLinePrefix)
            let cleaned = lines.joined(separator: "\n")
            text.replaceSubrange(range, with: cleaned)
            return index(lower)..<index(lower + cleaned.count)
        case .heading, .quote, .bullet, .checklist, .numbered:
            // Every line the selection touches gets (or loses) the prefix.
            var lineStart = text[..<range.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
            var added = 0
            var addedBeforeCursor = 0
            var number = 1
            while true {
                let lineEnd = text[lineStart...].firstIndex(of: "\n") ?? text.endIndex
                let start = text.distance(from: text.startIndex, to: lineStart)
                let line = String(text[lineStart..<lineEnd])
                let wanted = prefix(number: number)
                let stripped = Self.strippingLinePrefix(line)
                let newLine = line.hasPrefix(wanted) ? stripped : wanted + stripped
                let delta = newLine.count - line.count
                text.replaceSubrange(lineStart..<lineEnd, with: newLine)
                added += delta
                if start <= lower { addedBeforeCursor += delta }
                number += 1
                let nextEnd = text[index(start)...].firstIndex(of: "\n") ?? text.endIndex
                if nextEnd == text.endIndex || text.distance(from: text.startIndex, to: nextEnd) >= upper + added { break }
                lineStart = text.index(after: nextEnd)
            }
            return index(lower + addedBeforeCursor)..<index(upper + added)
        }
    }

    private func prefix(number: Int) -> String {
        switch self {
        case .heading(let level): String(repeating: "#", count: level) + " "
        case .quote: "> "
        case .bullet: "- "
        case .checklist: "- [ ] "
        case .numbered: "\(number). "
        default: ""
        }
    }

    /// The line without a leading heading, quote, list or checklist marker.
    static func strippingLinePrefix(_ line: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"^(#{1,6} |> |- \[[ xX]\] |[-*+] |\d+\. )"#) else { return line }
        let range = NSRange(location: 0, length: (line as NSString).length)
        return regex.stringByReplacingMatches(in: line, range: range, withTemplate: "")
    }
}

/// A row of formatting buttons above the editor (Settings > Appearance > Show Formatting Bar).
struct FormatBar: View {
    let action: (MarkdownFormat) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(MarkdownFormat.barItems) { format in
                    Button(format.title, systemImage: format.icon) { action(format) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(format.title)
                }
            }
        }
    }
}

// MARK: - Reading view

/// Renders an entry's Markdown for reading: headings, lists, quotes, inline styles and photos.
struct MarkdownPreview: View {
    @Environment(AppModel.self) private var model
    let entry: Entry
    let open: (URL) -> Void

    var body: some View {
        let lines = entry.body.components(separatedBy: "\n")
        // Auto Title: a short first line that isn't already a heading is shown as the title.
        let titleIndex = Pref.bool(Pref.autoTitle)
            ? lines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.flatMap { index -> Int? in
                let t = lines[index].trimmingCharacters(in: .whitespaces)
                return !t.hasPrefix("#") && !t.hasPrefix("![") && t.count < 100 ? index : nil
            }
            : nil
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                if index == titleIndex {
                    inline(line.trimmingCharacters(in: .whitespaces)).font(.largeTitle.bold()).padding(.bottom, 4)
                } else {
                    block(for: line)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func block(for line: String) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            EmptyView()
        } else if let link = imageLink(trimmed), let url = model.attachmentURL(link, for: entry) {
            Button { open(url) } label: { AttachmentImage(url: url) }
                .buttonStyle(.plain)
        } else if trimmed.hasPrefix("#") {
            let level = trimmed.prefix { $0 == "#" }.count
            inline(String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces))
                .font(level == 1 ? .largeTitle.bold() : level == 2 ? .title2.bold() : .title3.bold())
                .padding(.bottom, level == 1 ? 4 : 0)
        } else if trimmed.hasPrefix("> ") {
            inline(String(trimmed.dropFirst(2)))
                .italic()
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(.tint).frame(width: 3) }
        } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") {
            Label { inline(String(trimmed.dropFirst(6))) } icon: { Image(systemName: trimmed.hasPrefix("- [x]") ? "checkmark.square" : "square") }
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•"); inline(String(trimmed.dropFirst(2))) }
        } else {
            inline(trimmed)
                .font(EntryEditorView.bodyFont)
                .lineSpacing(4)
        }
    }

    private func inline(_ text: String) -> Text {
        Text(RichInline.attributed(text))
    }

    private func imageLink(_ line: String) -> String? {
        guard line.hasPrefix("!["), let open = line.range(of: "]("), line.hasSuffix(")") else { return nil }
        return String(line[open.upperBound..<line.index(before: line.endIndex)])
    }
}

/// A full-width photo for the reading view.
struct AttachmentImage: View {
    let url: URL
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                AttachmentThumbnail(url: url, size: 120)
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: url) { image = AttachmentThumbnail.thumbnail(url: url, maxPixels: 1400) }
    }
}

/// Lets a view switch label styles at runtime.
struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView

    init<S: LabelStyle>(_ style: S) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }

    func makeBody(configuration: Configuration) -> some View {
        make(configuration)
    }
}

// MARK: - Colors and inline styles

enum FormatPalette {
    static let colors: [(name: String, hex: String)] = [
        ("Red", "#E5484D"), ("Orange", "#F76B15"), ("Green", "#30A46C"), ("Blue", "#0091FF"), ("Purple", "#8E4EC6"), ("Gray", "#8B8D98")
    ]
    static let highlights: [(name: String, hex: String)] = [
        ("Yellow", "#FFE770"), ("Green", "#A9E8B8"), ("Blue", "#A9D4FF"), ("Pink", "#FFC2D4"), ("Orange", "#FFD0A0")
    ]
}

/// Inline Markdown plus the few HTML spans Page One writes (`<span style="color:…">`, `<mark style="background:…">`, `<u>`) and `==highlight==`.
enum RichInline {
    nonisolated(unsafe) private static let span = try! NSRegularExpression(
        pattern: #"<(span|mark) style="(?:color|background):([#A-Za-z0-9]+)">(.*?)</\1>|<u>(.*?)</u>|==(.+?)=="#)

    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        func markdown(_ s: String) -> AttributedString { (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s) }
        let ns = text as NSString
        var result = AttributedString()
        var cursor = 0
        for match in span.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > cursor { result += markdown(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))) }
            var piece: AttributedString
            if match.range(at: 1).location != NSNotFound {
                piece = markdown(ns.substring(with: match.range(at: 3)))
                let color = Color(hex: ns.substring(with: match.range(at: 2)))
                if ns.substring(with: match.range(at: 1)) == "span" { piece.foregroundColor = color } else { piece.backgroundColor = color.opacity(0.85); piece.foregroundColor = .black }
            } else if match.range(at: 4).location != NSNotFound {
                piece = markdown(ns.substring(with: match.range(at: 4)))
                piece.underlineStyle = .single
            } else {
                piece = markdown(ns.substring(with: match.range(at: 5)))
                piece.backgroundColor = Color(hex: "#FFE770").opacity(0.85)
                piece.foregroundColor = .black
            }
            result += piece
            cursor = match.range.upperBound
        }
        if cursor < ns.length { result += markdown(ns.substring(from: cursor)) }
        return result
    }
}

extension Color {
    /// `#RRGGBB`, or a CSS color name for the handful Page One writes.
    init(hex: String) {
        let names = ["yellow": "#FFE770", "red": "#E5484D", "green": "#30A46C", "blue": "#0091FF", "orange": "#F76B15", "purple": "#8E4EC6", "gray": "#8B8D98"]
        let value = (names[hex.lowercased()] ?? hex).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let n = UInt32(value, radix: 16) ?? 0x888888
        self.init(.sRGB, red: Double((n >> 16) & 0xFF) / 255, green: Double((n >> 8) & 0xFF) / 255, blue: Double(n & 0xFF) / 255)
    }
}
