import LocalAuthentication
import ImageIO
import PageOneCore
import SwiftUI

/// Square thumbnail of an attachment: a photo, a video frame, or an icon for audio and PDFs.
struct AttachmentThumbnail: View {
    let url: URL
    let size: CGFloat
    /// Fill the space it is given instead of using a fixed size (for grids).
    var fill = false
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { proxy in
            Group {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                        .overlay(Image(systemName: icon).font(.title3).foregroundStyle(.secondary))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .frame(width: fill ? nil : size, height: fill ? nil : size)
        .clipShape(RoundedRectangle(cornerRadius: fill ? 0 : 8))
        .task(id: url) {
            image = await ThumbnailCache.shared.image(for: url, maxPixels: size * 2)
            // Still in iCloud: ask for it, then try again once it lands.
            guard image == nil, MediaKind(link: url.lastPathComponent) == .photo, !FileManager.default.fileExists(atPath: url.path) else { return }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            for _ in 0..<30 where image == nil {
                try? await Task.sleep(for: .seconds(2))
                if FileManager.default.fileExists(atPath: url.path) {
                    image = await ThumbnailCache.shared.image(for: url, maxPixels: size * 2)
                }
            }
        }
    }

    private var icon: String {
        switch MediaKind(link: url.lastPathComponent) {
        case .video: "video"
        case .audio: "waveform"
        case .pdf: "doc.text"
        default: "photo"
        }
    }

    nonisolated static func thumbnail(url: URL, maxPixels: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
