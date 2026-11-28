import SwiftUI
#if os(macOS)
import AppKit
#endif

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var choosingFolder = false

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "book.pages")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            VStack(spacing: 8) {
                Text("Welcome to Page One")
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                Text("Your journal is a folder of Markdown files and photos that you own. Keep it in iCloud Drive so every device has it, or choose any folder, including an Obsidian vault.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 460)
            }
            if let message = model.onboardingMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(12)
                    .frame(maxWidth: 460, alignment: .leading)
                    .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }
            VStack(spacing: 12) {
                Button {
                    useICloudDrive()
                } label: {
                    Label("Use iCloud Drive", systemImage: "icloud")
                        .frame(maxWidth: 280)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    choosingFolder = true
                } label: {
                    Label("Choose a Folder…", systemImage: "folder")
                        .frame(maxWidth: 280)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button("Keep it on this device only") { model.useDefaultFolder(localOnly: true) }
                    #if os(macOS)
                    .buttonStyle(.link)
                    #else
                    .buttonStyle(.borderless)
                    #endif
            }
            Text("You can import a Day One JSON export once your folder is set up.")
                .multilineTextAlignment(.center)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.chooseFolder(url) }
        }
    }

    /// The app's own iCloud container when this build has one; otherwise a folder inside iCloud Drive.
    private func useICloudDrive() {
        Task {
            if let url = await AppModel.iCloudFolder() { model.chooseFolder(url); return }
            #if os(macOS)
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents/com~apple~CloudDocs")
            panel.message = "Choose or create a folder in iCloud Drive for your journal"
            panel.prompt = "Use This Folder"
            guard panel.runModal() == .OK, var url = panel.url else { return }
            // Picking iCloud Drive itself: keep the journal tidy in its own folder.
            if url.lastPathComponent == "com~apple~CloudDocs" {
                url = url.appending(path: "Page One", directoryHint: .isDirectory)
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
            model.chooseFolder(url)
            #else
            choosingFolder = true
            #endif
        }
    }
}
