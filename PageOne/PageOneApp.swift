import CoreSpotlight
import PageOneCore
import SwiftUI
import UserNotifications

@main
struct PageOneApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Pref.theme) private var theme = "system"
    @AppStorage(Pref.showMenuBarEntry) private var showMenuBarEntry = true

    init() {
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .lockable(model: model, scenePhase: scenePhase)
                .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
                .task {
                    model.bootstrap()
                    #if DEBUG && os(macOS)
                    DebugSnapshot.settingsIfRequested(model: model)
                    #endif
                    NotificationRouter.shared.open = { [weak model] url in model?.handle(url: url) }
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        model.didBecomeActive()
                        // Follow the folder if it was moved, and pick up edits made in Obsidian, Finder or on another device.
                        model.refreshFolderLocation()
                        Task { await model.reload() }
                    case .background:
                        model.didEnterBackground()
                    default:
                        break
                    }
                }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    if let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
                        model.selectedEntryID = id
                    }
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Entry") { model.newEntry() }
                    .keyboardShortcut("n")
                    .disabled(model.folderURL == nil || model.isLocked)
                Button("New Entry from Prompt") { model.handle(url: URL(string: "pageone://prompt")!) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(model.folderURL == nil || model.isLocked)
            }
            CommandGroup(after: .importExport) {
                Button("Import Day One Export…") { model.showingImportPicker = true }
                    .disabled(model.folderURL == nil)
                Button("Export…") { model.showingExport = true }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.folderURL == nil)
            }
            CommandGroup(after: .appSettings) {
                Button("Lock Journal") { model.lockIfEnabled() }
                    .keyboardShortcut("l", modifiers: [.command, .control])
                    .disabled(!model.appLockEnabled)
            }
        }

        #if os(macOS)
        // An entry in its own window (File > Open in New Window, or the list's context menu).
        WindowGroup("Entry", id: "entry", for: String.self) { $id in
            NavigationStack {
                if let id, model.entry(id: id) != nil {
                    EntryEditorView(entryID: id, inWindow: true)
                } else {
                    ContentUnavailableView("Entry Not Found", systemImage: "book.closed")
                }
            }
            .environment(model)
            .lockable(model: model, scenePhase: scenePhase)
            .frame(minWidth: 480, minHeight: 520)
        }

        // A journal in its own window (right-click a journal > Open in New Window).
        WindowGroup("Journal", id: "journal", for: String.self) { $name in
            if let name {
                JournalWindowView(journal: name)
                    .environment(model)
                    .lockable(model: model, scenePhase: scenePhase)
                    .frame(minWidth: 760, minHeight: 520)
            }
        }

        // Quick entry from the menu bar, without bringing up the main window.
        MenuBarExtra("Page One", systemImage: "book.pages", isInserted: $showMenuBarEntry) {
            QuickEntryView()
                .environment(model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
        }
        #endif
    }
}

extension View {
    /// Covers the view with the lock screen while locked, and blanks it when the app isn't in front.
    func lockable(model: AppModel, scenePhase: ScenePhase) -> some View {
        overlay {
            if model.isLocked {
                LockView().environment(model)
            } else if model.appLockEnabled && scenePhase != .active {
                Rectangle().fill(.background).ignoresSafeArea()
            }
        }
    }
}

struct LockView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text("Page One is locked")
                .font(.title2.bold())
            Button("Unlock") { Task { await model.unlock() } }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .task { await model.unlock() }
    }
}

/// Opens the right place when a reminder or On This Day notification is tapped.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationRouter()
    @MainActor var open: ((URL) -> Void)?

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let route = response.notification.request.content.userInfo["route"] as? String ?? "new"
        guard let url = URL(string: "pageone://\(route)") else { return }
        await MainActor.run { open?(url) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

#if os(macOS)
/// The menu bar window: type, pick a journal, save. The entry is a normal file like any other.
struct QuickEntryView: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var journal = ""
    @State private var saved = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isLocked {
                Label("Page One is locked", systemImage: "lock.fill")
                Button("Unlock") { Task { await model.unlock() } }
            } else if model.folderURL == nil {
                Text("Open Page One to choose a journal folder.")
            } else {
                Text(saved ? "Saved." : Prompts.prompt(for: .now))
                    .font(.headline)
                    .foregroundStyle(saved ? .green : .primary)
                TextEditor(text: $text)
                    .font(.body)
                    .focused($focused)
                    .frame(height: 160)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                HStack {
                    Picker("Journal", selection: $journal) {
                        ForEach(model.journals, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    Button("Save Entry") { save() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(14)
        .frame(width: 360)
        .onAppear {
            if journal.isEmpty { journal = model.journals.first ?? "Journal" }
            saved = false
            focused = true
        }
    }

    private func save() {
        guard let store = model.store else { return }
        do {
            let entry = try store.save(Entry(journal: journal, body: text))
            model.entries.insert(entry, at: 0)
            text = ""
            saved = true
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}
#endif

#if DEBUG && os(macOS)
/// QA aid: with PAGEONE_DEBUG_SNAPSHOT=<file.png> it shows Settings in its own window and writes that window to a PNG.
enum DebugSnapshot {
    @MainActor static func settingsIfRequested(model: AppModel) {
        guard let path = ProcessInfo.processInfo.environment["PAGEONE_DEBUG_SNAPSHOT"] else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            let host = NSHostingController(rootView: SettingsView().environment(model))
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable]
            window.setContentSize(host.view.fittingSize)
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(3))
            if let view = window.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            NSApp.terminate(nil)
        }
    }
}
#endif
