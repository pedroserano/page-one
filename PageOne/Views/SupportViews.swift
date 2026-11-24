import ImageIO
import PageOneCore
import SwiftUI

/// Square thumbnail of a photo attachment, decoded at display size.
struct AttachmentThumbnail: View {
    let url: URL
    let size: CGFloat
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                    .overlay(Image(systemName: icon).foregroundStyle(.secondary))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: url) {
            image = Self.thumbnail(url: url, maxPixels: size * 3)
            // Still in iCloud: ask for it, then try again once it lands.
            guard image == nil, !FileManager.default.fileExists(atPath: url.path) else { return }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            for _ in 0..<30 where image == nil {
                try? await Task.sleep(for: .seconds(2))
                if FileManager.default.fileExists(atPath: url.path) {
                    image = Self.thumbnail(url: url, maxPixels: size * 3)
                }
            }
        }
    }

    private var icon: String {
        switch url.pathExtension.lowercased() {
        case "mov", "mp4", "m4v": "video"
        case "m4a", "mp3", "aac", "wav": "waveform"
        case "pdf": "doc"
        default: "photo"
        }
    }

    static func thumbnail(url: URL, maxPixels: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

struct ImportProgressView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Day One Import").font(.title2.bold())
            if let progress = model.importProgress {
                ProgressView(value: progress) {
                    Text("Importing entries and media…")
                } currentValueLabel: {
                    Text(progress.formatted(.percent.precision(.fractionLength(0))))
                }
            } else if let report = model.importReport {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                    GridRow { Text("Imported"); Text("\(report.imported)").bold() }
                    GridRow { Text("Updated"); Text("\(report.updated)").bold() }
                    GridRow { Text("Already imported"); Text("\(report.skipped)").bold() }
                    GridRow { Text("Media copied"); Text("\(report.mediaCopied)").bold() }
                    GridRow { Text("Missing media"); Text("\(report.missingMedia)").bold() }
                }
                if !report.errors.isEmpty || !report.warnings.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(report.errors, id: \.self) { Text($0).foregroundStyle(.red) }
                            ForEach(report.warnings, id: \.self) { Text($0).foregroundStyle(.secondary) }
                        }
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                }
                if report.reportURL != nil {
                    Text("A full report was saved in your journal folder under .pageone.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Done") {
                        model.importReport = nil
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(minWidth: 360)
        .interactiveDismissDisabled(model.importProgress != nil)
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Journal Folder") {
                if let url = model.folderURL {
                    LabeledContent("Location", value: url.path(percentEncoded: false))
                        .textSelection(.enabled)
                    LabeledContent("Sync", value: model.folderIsInICloud ? "iCloud Drive" : "This device only, or your sync app")
                }
                Button("Choose a Different Folder…") { model.forgetFolder(); dismiss() }
            }
            if model.folderIsInICloud {
                Section {
                    Toggle("Keep all entries and photos downloaded", isOn: $model.keepEverythingDownloaded)
                } footer: {
                    Text("Entries always download when needed. Turn this on to keep every photo on this device for offline use.")
                }
            }
            Section {
                Toggle("Let Siri and Apple Intelligence use your journal", isOn: $model.siriIndexingEnabled)
            } header: {
                Text("Siri & Search")
            } footer: {
                Text("Entries are indexed on this device so Siri, Spotlight and Shortcuts can find them. Turning this off removes them from the index.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        #if os(macOS)
        .frame(width: 520, height: 380)
        #else
        .toolbar { Button("Done") { dismiss() } }
        #endif
    }
}
