import PageOneCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The "Page One" share sheet target. Saves shared text, links, photos and files to the App Group inbox;
/// the app turns them into entries the next time it opens.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        let host = UIHostingController(rootView: ShareView(providers: providers) { [weak self] saved in
            if saved {
                self?.extensionContext?.completeRequest(returningItems: nil)
            } else {
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

struct ShareView: View {
    let providers: [NSItemProvider]
    let finish: (Bool) -> Void

    @State private var text = ""
    @State private var files: [URL] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text).frame(minHeight: 140)
                } footer: {
                    Text("Becomes a new entry in your first journal the next time you open Page One.")
                }
                if !files.isEmpty {
                    Section("\(files.count) attachment\(files.count == 1 ? "" : "s")") {
                        ForEach(files, id: \.self) { Label($0.lastPathComponent, systemImage: "paperclip") }
                    }
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .navigationTitle("Page One")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { finish(false) } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(loading || (text.isEmpty && files.isEmpty))
                }
            }
            .overlay { if loading { ProgressView() } }
        }
        .task { await load() }
    }

    private func load() async {
        defer { loading = false }
        var parts: [String] = []
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier), !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
               let url = await Self.load(URL.self, from: provider) {
                parts.append("[\(url.host() ?? url.absoluteString)](\(url.absoluteString))")
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                      let string = await Self.load(String.self, from: provider) {
                parts.append(string)
            } else if let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) || $0.conforms(to: .movie) || $0.conforms(to: .data) }),
                      let data = await Self.load(Data.self, from: provider) {
                let file = FileManager.default.temporaryDirectory
                    .appending(path: "\(UUID().uuidString).\(type.preferredFilenameExtension ?? "dat")")
                if (try? data.write(to: file)) != nil { files.append(file) }
            }
        }
        text = parts.joined(separator: "\n\n")
    }

    private static func load<T: Transferable & Sendable>(_ type: T.Type, from provider: NSItemProvider) async -> T? {
        await withCheckedContinuation { continuation in
            _ = provider.loadTransferable(type: type) { result in
                continuation.resume(returning: try? result.get())
            }
        }
    }

    private func save() {
        do {
            try SharedContainer.addToInbox(text: text, files: files)
            finish(true)
        } catch {
            self.error = "Couldn't save: \(error.localizedDescription)"
        }
    }
}
