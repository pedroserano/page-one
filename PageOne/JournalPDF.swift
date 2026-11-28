import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PageOneCore

/// Lays entries out as a printable PDF: a cover page, then each entry's text (flowing across pages)
/// followed by its photos, two to a page. Uses Core Text so it works the same on iPhone and Mac.
enum JournalPDF {
    static let page = CGRect(x: 0, y: 0, width: 612, height: 792)   // US Letter, points
    static let margin: CGFloat = 54

    static func render(_ entries: [Entry], store: JournalStore, title: String, to url: URL) throws {
        var box = page
        let info = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Page One"] as CFDictionary
        guard let context = CGContext(url as CFURL, mediaBox: &box, info) else { throw CocoaError(.fileWriteUnknown) }
        let sorted = entries.sorted { $0.date < $1.date }

        // Cover
        context.beginPDFPage(nil)
        var cover = AttributedText()
        cover.append(title, font: font(34, bold: true))
        if let first = sorted.first, let last = sorted.last {
            cover.append("\n\n" + first.date.formatted(date: .long, time: .omitted) + " – " + last.date.formatted(date: .long, time: .omitted),
                         font: font(14), color: gray)
            cover.append("\n\(sorted.count) entries", font: font(14), color: gray)
        }
        draw(cover.string, in: page.insetBy(dx: margin, dy: 260), context: context, from: 0)
        context.endPDFPage()

        let content = page.insetBy(dx: margin, dy: margin)
        for entry in sorted {
            let text = attributed(entry)
            var start = 0
            repeat {
                context.beginPDFPage(nil)
                start += draw(text, in: content, context: context, from: start)
                context.endPDFPage()
            } while start < CFAttributedStringGetLength(text)

            let images = entry.attachmentPaths.compactMap { link -> CGImage? in
                guard let path = entry.relativePath else { return nil }
                return image(at: store.attachmentURL(link, forEntryAt: path))
            }
            for pair in stride(from: 0, to: images.count, by: 2) {
                context.beginPDFPage(nil)
                let slotHeight = (content.height - 18) / 2
                for (i, image) in images[pair..<min(pair + 2, images.count)].enumerated() {
                    let slot = CGRect(x: content.minX, y: content.maxY - CGFloat(i + 1) * slotHeight - CGFloat(i) * 18,
                                      width: content.width, height: slotHeight)
                    context.draw(image, in: fit(CGSize(width: image.width, height: image.height), in: slot))
                }
                context.endPDFPage()
            }
        }
        context.closePDF()
    }

    // MARK: Text

    static func attributed(_ entry: Entry) -> CFAttributedString {
        var text = AttributedText()
        text.append((entry.title.isEmpty ? "Untitled" : entry.title) + "\n", font: font(22, bold: true))
        var meta = [entry.date.formatted(Date.FormatStyle(date: .complete, time: .shortened, timeZone: entry.timeZone))]
        if let place = entry.location?.displayName { meta.append(place) }
        if let weather = entry.weather, let temp = weather.temperatureCelsius {
            meta.append("\(Int(temp.rounded()))°C \(weather.conditions ?? "")")
        }
        text.append(meta.joined(separator: " · ") + "\n", font: font(10), color: gray)
        if !entry.tags.isEmpty { text.append(entry.tags.map { "#\($0)" }.joined(separator: " ") + "\n", font: font(10), color: gray) }
        text.append("\n", font: font(8))

        var lines = entry.body.components(separatedBy: "\n")
        if let first = lines.first, first.hasPrefix("# ") { lines.removeFirst() }
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("![") { continue }                 // photos are drawn on their own pages
            if trimmed.hasPrefix("#") {
                let level = trimmed.prefix { $0 == "#" }.count
                text.append(String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces) + "\n",
                            font: font(level <= 2 ? 16 : 13, bold: true))
            } else if trimmed.hasPrefix("> ") {
                text.append(String(trimmed.dropFirst(2)) + "\n", font: font(12, italic: true), color: gray)
            } else {
                let clean = trimmed
                    .replacingOccurrences(of: "**", with: "")
                    .replacingOccurrences(of: "- [ ] ", with: "☐ ")
                    .replacingOccurrences(of: "- [x] ", with: "☑ ")
                text.append((clean.hasPrefix("- ") ? "•" + clean.dropFirst(1) : clean) + "\n", font: font(12))
            }
        }
        return text.string
    }

    struct AttributedText {
        let string: CFMutableAttributedString = CFAttributedStringCreateMutable(nil, 0)

        mutating func append(_ text: String, font: CTFont, color: CGColor = CGColor(gray: 0.1, alpha: 1)) {
            let paragraph: CTParagraphStyle = {
                var spacing: CGFloat = 3
                return withUnsafeBytes(of: &spacing) { bytes in
                    var setting = CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size,
                                                          value: bytes.baseAddress!)
                    return CTParagraphStyleCreate(&setting, 1)
                }
            }()
            let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color,
                              kCTParagraphStyleAttributeName: paragraph] as CFDictionary
            let piece = CFAttributedStringCreate(nil, text as CFString, attributes)!
            CFAttributedStringReplaceAttributedString(string, CFRange(location: CFAttributedStringGetLength(string), length: 0), piece)
        }
    }

    static let gray = CGColor(gray: 0.45, alpha: 1)

    static func font(_ size: CGFloat, bold: Bool = false, italic: Bool = false) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        var traits: CTFontSymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return base }
        return CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, traits) ?? base
    }

    /// Draws as much of the text as fits, starting at `start`; returns how many characters were drawn.
    @discardableResult
    static func draw(_ text: CFAttributedString, in rect: CGRect, context: CGContext, from start: Int) -> Int {
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: start, length: 0), CGPath(rect: rect, transform: nil), nil)
        CTFrameDraw(frame, context)
        return max(CTFrameGetVisibleStringRange(frame).length, 1)
    }

    // MARK: Images

    static func image(at url: URL) -> CGImage? {
        guard ["jpg", "jpeg", "png", "heic", "heif", "gif", "tiff", "webp"].contains(url.pathExtension.lowercased()),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    static func fit(_ size: CGSize, in rect: CGRect) -> CGRect {
        let scale = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }
}
