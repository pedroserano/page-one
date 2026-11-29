import CoreLocation
import LocalAuthentication
import PageOneCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Settings, organised like Day One's: General, Sync, Journals, Appearance, Reminders, Security,
/// Support, Templates, Location, Labs. Tabs on Mac; a list of panes on iPhone and iPad.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general = "General", folder = "Folder", journals = "Journals", appearance = "Appearance", reminders = "Reminders"
    case security = "Security", support = "Support", templates = "Templates", location = "Location", labs = "Labs"
    var id: Self { self }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .folder: "folder"
        case .journals: "bookmark"
        case .appearance: "textformat"
        case .reminders: "bell"
        case .security: "lock"
        case .support: "bubble.left"
        case .templates: "list.bullet"
        case .location: "mappin.and.ellipse"
        case .labs: "flask"
        }
    }

    @ViewBuilder @MainActor
    var view: some View {
        switch self {
        case .general: GeneralPane()
        case .folder: FolderPane()
        case .journals: JournalsPane()
        case .appearance: AppearancePane()
        case .reminders: RemindersPane()
        case .security: SecurityPane()
        case .support: SupportPane()
        case .templates: TemplatesPane()
        case .location: LocationPane()
        case .labs: LabsPane()
        }
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    #if os(macOS)
    @State private var selection: SettingsPane = {
        #if DEBUG
        if let name = ProcessInfo.processInfo.environment["PAGEONE_DEBUG_PANE"], let pane = SettingsPane(rawValue: name) { return pane }
        #endif
        return .general
    }()
    #endif

    var body: some View {
        #if os(macOS)
        // A sidebar of panes, like System Settings: a fixed window, so no pane ever collapses or stretches it.
        HStack(spacing: 0) {
            List(SettingsPane.allCases, selection: $selection) { pane in
                Label(pane.rawValue, systemImage: pane.icon).tag(pane)
            }
            .listStyle(.sidebar)
            .frame(width: 190)
            Divider()
            VStack(spacing: 0) {
                Text(selection.rawValue)
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.top, 18)
                    .padding(.bottom, 6)
                selection.view
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 800, height: 560)
        #else
        List(SettingsPane.allCases) { pane in
            NavigationLink {
                pane.view.navigationTitle(pane.rawValue)
            } label: {
                Label(pane.rawValue, systemImage: pane.icon)
            }
        }
        .navigationTitle("Settings")
        .toolbar { Button("Done") { dismiss() } }
        #endif
    }
}

/// Form styling shared by panes: right-aligned labels with controls beside them on Mac, grouped lists on iOS.
struct PaneForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        Form { Section { content } }
            .formStyle(.grouped)
        #else
        Form { content }.formStyle(.grouped)
        #endif
    }
}

/// A labelled row: the label sits in the left column, the control in the right.
struct PrefRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        LabeledContent(label) { content }
    }
}

/// A checkbox row: the label sits in the left column, the box and its explanation in the right.
struct PrefCheck: View {
    let label: String
    let text: String
    @Binding var isOn: Bool

    init(_ label: String, _ text: String = "", _ isOn: Binding<Bool>) {
        self.label = label
        self.text = text
        _isOn = isOn
    }

    var body: some View {
        #if os(macOS)
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                if !text.isEmpty { Text(text).font(.callout).foregroundStyle(.secondary) }
            }
        }
        #else
        Toggle(label, isOn: $isOn)
        #endif
    }
}

/// A grey explanation under a group of settings.
struct PrefNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - General

struct GeneralPane: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Pref.showMenuBarEntry) private var showMenuBarEntry = true
    @AppStorage(Pref.globalShortcut) private var globalShortcut = true
    @AppStorage(Pref.newEntryOpens) private var newEntryOpens = "main"
    @AppStorage(Pref.hashtagTags) private var hashtagTags = true
    @AppStorage(Pref.useFahrenheit) private var useFahrenheit = false
    @AppStorage(Pref.showTimezone) private var showTimezone = true
    @AppStorage(Pref.showDailyPrompt) private var showDailyPrompt = true
    @AppStorage(Pref.promptJournal) private var promptJournal = ""

    var body: some View {
        PaneForm {
            #if os(macOS)
            PrefCheck("Show Menu Bar Entry", "", $showMenuBarEntry)
            PrefCheck("Quick Entry Shortcut", "Global shortcut ⌃⇧D", $globalShortcut)
            PrefRow("New Entry Opens") {
                Picker("", selection: $newEntryOpens) {
                    Text("In main app").tag("main")
                    Text("In separate window").tag("window")
                }
                .labelsHidden()
                .fixedSize()
            }
            #endif
            PrefCheck("Create Tags from Hashtags", "", $hashtagTags)
            PrefCheck("Use Fahrenheit", "", $useFahrenheit)
            PrefCheck("Show Timezone", "", $showTimezone)
            PrefCheck("Show Daily Prompt", "", $showDailyPrompt)
            PrefRow("Prompt Entries Go To") {
                Picker("", selection: $promptJournal) {
                    Text("Current journal").tag("")
                    ForEach(model.journals, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!showDailyPrompt)
            }
        }
    }
}

// MARK: - Folder

/// Where the journal lives. Page One doesn't sync anything itself; the folder's provider (iCloud Drive,
/// Dropbox…) moves the files between devices.
struct FolderPane: View {
    @Environment(AppModel.self) private var model
    @State private var movingFolder = false

    var body: some View {
        @Bindable var model = model
        PaneForm {
            PrefRow("Journal Folder") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.folderURL?.path(percentEncoded: false) ?? "None").textSelection(.enabled)
                    Text(model.folderDisplayName).font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Show in Finder") { model.openFolder() }
                Button("Reload from Disk") { Task { await model.reload() } }
                    .disabled(model.isScanning)
                Spacer()
            }
            HStack {
                Button("Move Journal to Another Folder…") { movingFolder = true }
                Button("Choose a Different Folder…") { model.forgetFolder() }
                Spacer()
            }
            if model.folderIsInICloud {
                PrefCheck("Keep Downloaded", "Keep all entries and photos on this device", $model.keepEverythingDownloaded)
            }
            PrefNote("Your journal is plain Markdown files and photos in this folder. If the folder is in iCloud Drive, Dropbox or another service, that service keeps your devices up to date.")
        }
        .fileImporter(isPresented: $movingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let parent) = result { Task { await model.moveJournalFolder(to: parent) } }
        }
    }
}

// MARK: - Journals

struct JournalsPane: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Pref.defaultJournal) private var defaultJournal = ""
    @State private var editing: String?
    @State private var adding = false
    @State private var newName = ""
    @State private var selection: String?

    var body: some View {
        PaneForm {
            VStack(alignment: .leading, spacing: 0) {
                    List(selection: $selection) {
                        ForEach(model.journals, id: \.self) { journal in
                            let style = model.style(for: journal)
                            HStack {
                                RoundedRectangle(cornerRadius: 3).fill(style.swiftUIColor).frame(width: 10, height: 20)
                                Text(journal).foregroundStyle(style.swiftUIColor)
                                Spacer()
                                Text("\(model.journalCounts[journal] ?? 0)").foregroundStyle(.secondary).monospacedDigit()
                                Button("Edit…") { editing = journal }
                            }
                            .tag(journal)
                        }
                        .onMove { model.moveJournals(from: $0, to: $1) }
                    }
                    .frame(height: 190)
                    HStack(spacing: 4) {
                        Button("Add Journal", systemImage: "plus") { adding = true }
                        Button("Move Up", systemImage: "arrow.up") { if let selection { model.moveJournal(selection, by: -1) } }
                            .disabled(selection == nil)
                        Button("Move Down", systemImage: "arrow.down") { if let selection { model.moveJournal(selection, by: 1) } }
                            .disabled(selection == nil)
                    }
                    .labelStyle(.iconOnly)
                    .padding(.top, 6)
            }
            PrefRow("New Entries Go To") {
                Picker("", selection: $defaultJournal) {
                    Text("First journal").tag("")
                    ForEach(model.journals, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            PrefNote("Each journal is a folder. Drag journals in the sidebar or here to put them in the order you like.")
        }
        .sheet(item: Binding(get: { editing.map(JournalRef.init) }, set: { editing = $0?.name })) { JournalEditSheet(journal: $0.name) }
        .alert("New Journal", isPresented: $adding) {
            TextField("Name", text: $newName)
            Button("Create") { model.createJournal(named: newName); newName = "" }
            Button("Cancel", role: .cancel) { newName = "" }
        }
    }

    struct JournalRef: Identifiable { let name: String; var id: String { name } }
}

// MARK: - Appearance

struct AppearancePane: View {
    @AppStorage(Pref.fontFamily) private var fontFamily = "System"
    @AppStorage(Pref.fontSize) private var fontSize = 15.0
    @AppStorage(Pref.autoTitle) private var autoTitle = true
    @AppStorage(Pref.showFormattingBar) private var showFormattingBar = false
    @AppStorage(Pref.showPhotosInCalendar) private var showPhotosInCalendar = true
    @AppStorage(Pref.showWordCount) private var showWordCount = true
    @AppStorage(Pref.showPinnedInAll) private var showPinnedInAll = true
    @AppStorage(Pref.theme) private var theme = "system"

    var body: some View {
        PaneForm {
            PrefRow("Font") {
                Picker("", selection: $fontFamily) {
                    ForEach(Pref.fontFamilies, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            PrefRow("Size") {
                HStack {
                    TextField("", value: $fontSize, format: .number)
                        .frame(width: 50)
                        .multilineTextAlignment(.trailing)
                    Text("pts")
                    Stepper("", value: $fontSize, in: 11...28).labelsHidden()
                }
            }
            PrefRow("Preview") {
                Text("The light was lovely and I want to remember how it felt.")
                    .font(EditorFont.font(family: fontFamily, size: fontSize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PrefRow("Theme") {
                Picker("", selection: $theme) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)
            }
            PrefCheck("Auto Title", "H1 applied if < 100 characters", $autoTitle)
            PrefCheck("Show Formatting Bar", "", $showFormattingBar)
            PrefCheck("Show Photos in Calendar", "", $showPhotosInCalendar)
            PrefCheck("Show Word Count", "", $showWordCount)
            PrefCheck("Show Pinned Entries", "In All Entries", $showPinnedInAll)
        }
    }
}

/// The body font chosen in Appearance.
enum EditorFont {
    static func font(family: String, size: Double) -> Font {
        switch family {
        case "System": .system(size: size)
        case "New York": .system(size: size, design: .serif)
        case "Rounded": .system(size: size, design: .rounded)
        case "Monospaced": .system(size: size, design: .monospaced)
        default: .custom(family, size: size)
        }
    }

    static var current: Font {
        let defaults = UserDefaults.standard
        return font(family: defaults.string(forKey: Pref.fontFamily) ?? "System", size: defaults.double(forKey: Pref.fontSize))
    }
}

// MARK: - Reminders

struct RemindersPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        PaneForm {
            PrefCheck("Daily Reminder", "", $model.dailyReminderEnabled)
            PrefRow("Time") {
                DatePicker("", selection: $model.dailyReminderTime, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .disabled(!model.dailyReminderEnabled)
            }
            PrefCheck("On This Day", "Notify me at 9 AM", $model.onThisDayNotificationsEnabled)
            PrefNote("On This Day notifications arrive on days you wrote in past years. They're paused while the app lock is on.")
        }
    }
}

// MARK: - Security

struct SecurityPane: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Pref.lockDelay) private var lockDelay = 0.0

    var body: some View {
        @Bindable var model = model
        PaneForm {
            PrefCheck("App Lock", "Require \(biometryName)", $model.appLockEnabled)
            PrefRow("Lock After") {
                Picker("", selection: $lockDelay) {
                    Text("Immediately").tag(0.0)
                    Text("1 minute").tag(60.0)
                    Text("5 minutes").tag(300.0)
                    Text("15 minutes").tag(900.0)
                    Text("1 hour").tag(3600.0)
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!model.appLockEnabled)
            }
            PrefCheck("Siri & Apple Intelligence", "Let them use your journal", $model.siriIndexingEnabled)
            PrefNote("While locked, entries are hidden from the app switcher, widgets and notifications. Your files are protected by your device's encryption and, in iCloud Drive, by Advanced Data Protection if you've turned it on.")
        }
    }

    private var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Passcode"
        }
    }
}

// MARK: - Support

struct SupportPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @AppStorage(Pref.detailedLogging) private var detailedLogging = false
    @State private var rebuilding = false
    @State private var diagnosticsFile: URL?
    @State private var savingDiagnostics = false
    @State private var message: String?

    var body: some View {
        PaneForm {
            PrefRow("Help") {
                HStack {
                    Button("Help Guide") { openURL(URL(string: "https://github.com/pedroserano/page-one#readme")!) }
                    Button("Report a Problem") { openURL(URL(string: "https://github.com/pedroserano/page-one/issues")!) }
                }
            }
            PrefNote("Page One never collects usage data.")
            PrefRow("Welcome Guide") {
                Button("Add Welcome Guide to Journal") { model.addWelcomeGuide(); message = "Added the welcome guide." }
            }
            PrefRow("Search") {
                HStack {
                    Button("Rebuild Search Index") {
                        rebuilding = true
                        Task {
                            await model.rebuildSearchIndex()
                            rebuilding = false
                            message = "Search index rebuilt (\(model.searchIndex?.count ?? 0) entries)."
                        }
                    }
                    .disabled(rebuilding)
                    if rebuilding { ProgressView().controlSize(.small) }
                }
            }
            PrefNote("If search isn't finding what you expect, rebuild the search index from your files.")
            PrefRow("Diagnostics") {
                Button("Export Diagnostics…") {
                    let url = FileManager.default.temporaryDirectory.appending(path: "Page One Diagnostics.txt")
                    try? model.diagnostics().write(to: url, atomically: true, encoding: .utf8)
                    diagnosticsFile = url
                    savingDiagnostics = true
                }
            }
            PrefNote("App details and recent log lines to share when reporting a problem. Never includes entry text, titles or places.")
            PrefCheck("Detailed Logging", "Record more in the diagnostics log", $detailedLogging)
            if let message { PrefNote(message) }
        }
        .fileMover(isPresented: $savingDiagnostics, file: diagnosticsFile) { _ in }
    }
}

// MARK: - Templates

struct TemplatesPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selection: EntryTemplate.ID?
    @State private var editing: TemplateDraft?
    @State private var showingGallery = false
    @State private var confirmingRemove = false

    struct TemplateDraft: Identifiable {
        var id: String { fileName ?? "new" }
        var fileName: String?
        var name: String
        var text: String
    }

    private var selected: EntryTemplate? { model.templates.first { $0.id == selection } }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Table(model.templates, selection: $selection) {
                TableColumn("Name", value: \.name)
                TableColumn("Count") { Text("\(model.templateUseCount($0))").monospacedDigit() }
                    .width(80)
            }
            .frame(minHeight: 260)
            VStack(spacing: 10) {
                Button("Gallery") { showingGallery = true }.frame(maxWidth: .infinity)
                Button("Edit") { edit() }.disabled(selected == nil).frame(maxWidth: .infinity)
                Button("View Entries") { viewEntries() }.disabled(selected == nil).frame(maxWidth: .infinity)
                Button("Remove") { confirmingRemove = true }.disabled(selected == nil).frame(maxWidth: .infinity)
                Button("New Entry") { if let selected { model.newEntry(from: selected); dismiss() } }
                    .disabled(selected == nil).frame(maxWidth: .infinity)
                Spacer()
                Button("New") { editing = TemplateDraft(name: "New Template", text: "# {{date}}\n\n") }.frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .frame(width: 150)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $editing) { TemplateEditor(draft: $0) }
        .sheet(isPresented: $showingGallery) { TemplateGallerySheet() }
        .confirmationDialog("Remove \u{201C}\(selected?.name ?? "")\u{201D}?", isPresented: $confirmingRemove) {
            Button("Remove Template", role: .destructive) { if let selected { model.deleteTemplate(selected); selection = nil } }
        } message: {
            Text("Deletes its file from the Templates folder. Entries made from it stay as they are.")
        }
    }

    private func edit() {
        guard let selected, let store = model.store else { return }
        editing = TemplateDraft(fileName: selected.fileName, name: selected.name, text: store.templateText(fileName: selected.fileName))
    }

    private func viewEntries() {
        guard let selected else { return }
        model.filter = EntryFilter()
        model.filter.template = selected.name
        model.sidebarSelection = .all
        model.browseMode = .list
        dismiss()
    }
}

struct TemplateEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: TemplatesPane.TemplateDraft

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $draft.name)
                Section {
                    TextEditor(text: $draft.text)
                        .font(.body.monospaced())
                        .frame(minHeight: 240)
                } header: {
                    Text("Template")
                } footer: {
                    Text("Markdown. Placeholders: {{date}}, {{time}}, {{weekday}}, {{prompt}}. Front matter tags and journal apply to new entries.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(draft.fileName == nil ? "New Template" : "Edit Template")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        model.saveTemplate(name: draft.name, text: draft.text, replacing: draft.fileName)
                        dismiss()
                    }
                    .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .frame(minWidth: 480, minHeight: 440)
    }
}

struct TemplateGallerySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(TemplateGallery.items, id: \.name) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.headline)
                        Text(TemplateRenderer.render(FrontMatter.split(item.body).body, date: .now, prompt: Prompts.prompt(for: .now)))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    if model.templates.contains(where: { $0.name == item.name }) {
                        Label("Added", systemImage: "checkmark").labelStyle(.iconOnly).foregroundStyle(.green)
                    } else {
                        Button("Add") { model.saveTemplate(name: item.name, text: item.body) }
                    }
                }
            }
            .navigationTitle("Template Gallery")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .frame(minWidth: 460, minHeight: 480)
    }
}

// MARK: - Location

struct LocationPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var status = CLLocationManager().authorizationStatus

    var body: some View {
        @Bindable var model = model
        PaneForm {
            PrefCheck("New Entries", "Add location", $model.captureLocation)
            PrefCheck("", "Add weather", $model.captureWeather)
            PrefRow("Location Access") { Text(statusText) }
            PrefRow("") { Button("Open Location Settings") { openSettings() } }
            PrefRow("Places") { Text("\(Set(model.entries.compactMap { $0.location?.displayName }).count) in your journal") }
            PrefRow("") {
                Button("Show Map") {
                    model.sidebarSelection = .all
                    model.browseMode = .map
                }
            }
        }
    }

    private var statusText: String {
        switch status {
        case .notDetermined: "Not asked yet"
        case .denied: "Off"
        case .restricted: "Restricted"
        default: "Allowed"
        }
    }

    private func openSettings() {
        #if os(macOS)
        openURL(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
        #else
        openURL(URL(string: UIApplication.openSettingsURLString)!)
        #endif
    }
}

// MARK: - Labs

struct LabsPane: View {
    @AppStorage(Pref.labsHighlights) private var highlights = true
    @AppStorage(Pref.labsSuggestions) private var suggestions = true

    var body: some View {
        PaneForm {
            PrefNote("Features that are new or use Apple Intelligence. They run on this device.")
            PrefCheck("Entry Highlights", "Summarise an entry", $highlights)
            #if os(iOS)
            PrefCheck("Journaling Suggestions", "", $suggestions)
            #endif
            PrefRow("Command Line") {
                Text("pageone new \"text\" -j Journal -t tag").font(.callout.monospaced()).textSelection(.enabled)
            }
            PrefRow("AI Assistants (MCP)") {
                Text("pageone mcp").font(.callout.monospaced()).textSelection(.enabled)
            }
        }
    }
}
