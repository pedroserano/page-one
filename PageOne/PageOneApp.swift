import CoreSpotlight
import SwiftUI

@main
struct PageOneApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .task { model.bootstrap() }
                .onChange(of: scenePhase) { _, phase in
                    // Pick up edits made in Obsidian, Finder or on another device.
                    if phase == .active { Task { await model.reload() } }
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
                    .disabled(model.folderURL == nil)
            }
        }

        #if os(macOS)
        Settings {
            SettingsView()
                .environment(model)
        }
        #endif
    }
}
