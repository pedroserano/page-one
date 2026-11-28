// Draws the Page One app icon: a minimal bookmark on a rounded tile.
//
//   swift Config/make_icon.swift <output.png>          iOS/iPadOS: full-bleed 1024×1024 (the system rounds it)
//   swift Config/make_icon.swift <output.png> --mac    macOS: the standard rounded shape with margins and shadow
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size: CGFloat = 1024
let forMac = CommandLine.arguments.contains("--mac")
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

let tile = forMac ? CGRect(x: 100, y: 100, width: 824, height: 824) : CGRect(x: 0, y: 0, width: size, height: size)
let tileRadius: CGFloat = forMac ? 185 : 0
let unit = tile.width / 1024

if forMac {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.30))
    ctx.addPath(roundedRect(tile, tileRadius))
    ctx.setFillColor(rgb(0x2F6FEB))
    ctx.fillPath()
    ctx.restoreGState()
}

ctx.saveGState()
ctx.addPath(roundedRect(tile, tileRadius))
ctx.clip()
let gradient = CGGradient(colorsSpace: space, colors: [rgb(0x5B9BFF), rgb(0x2A5FE0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: tile.midX, y: tile.maxY), end: CGPoint(x: tile.midX, y: tile.minY), options: [])

// Bookmark: a ribbon hanging from the top edge, centred, with a notched bottom.
let w = 340 * unit, h = 620 * unit, notch = 140 * unit
let x0 = tile.midX - w / 2, top = tile.maxY + 20 * unit, bottom = tile.maxY - h
let ribbon = CGMutablePath()
ribbon.move(to: CGPoint(x: x0, y: top))
ribbon.addLine(to: CGPoint(x: x0 + w, y: top))
ribbon.addLine(to: CGPoint(x: x0 + w, y: bottom))
ribbon.addLine(to: CGPoint(x: tile.midX, y: bottom + notch))
ribbon.addLine(to: CGPoint(x: x0, y: bottom))
ribbon.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14 * unit), blur: 30 * unit, color: rgb(0x0B2A7A, 0.35))
ctx.addPath(ribbon)
ctx.setFillColor(rgb(0xFFFFFF))
ctx.fillPath()
ctx.restoreGState()
ctx.restoreGState()

let image = ctx.makeImage()!
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
print("wrote \(url.path)")
