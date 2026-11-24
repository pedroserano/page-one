import SwiftUI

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
                Text("Your journal is a folder of Markdown files and photos that you own. Pick where it lives — iCloud Drive, this device, or an Obsidian vault.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 460)
            }
            VStack(spacing: 12) {
                if model.iCloudContainerAvailable {
                    Button {
                        model.useICloudFolder()
                    } label: {
                        Label("Use iCloud Drive", systemImage: "icloud")
                            .frame(maxWidth: 280)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                Button {
                    choosingFolder = true
                } label: {
                    Label("Choose a Folder…", systemImage: "folder")
                        .frame(maxWidth: 280)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    model.useDefaultFolder()
                } label: {
                    Text("Use the Page One folder in Documents")
                        .frame(maxWidth: 280)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            Text(model.iCloudContainerAvailable
                 ? "You can import a Day One JSON export once your folder is set up."
                 : "To sync with iCloud, choose a folder in iCloud Drive. You can import a Day One JSON export once your folder is set up.")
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
}
