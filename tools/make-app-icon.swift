// Draws the LightTable Mobile app icon. The whole icon is geometry in this file: a lit panel on a dark tile with four
// frames on it, one lighter as a pick (the same idea as `LogoMark` in the app). The Mac app's icon is drawn by
// lighttable_ring_icon.py.
//
//   swift tools/make-app-icon.swift <path to the LightTable Mobile checkout>
//
// Writes <mobile>/LightTableMobile/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let full = CGRect(x: 0, y: 0, width: 1024, height: 1024)
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func colour(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: sRGB, components: [r, g, b, a])! }

func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil) }

func gradient(_ ctx: CGContext, in path: CGPath, _ top: CGColor, _ bottom: CGColor) {
    let box = path.boundingBox
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(CGGradient(colorsSpace: sRGB, colors: [top, bottom] as CFArray, locations: [0, 1])!,
                           start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY), options: [])
    ctx.restoreGState()
}

/// The dark tile behind everything.
func background(_ ctx: CGContext, _ path: CGPath) { gradient(ctx, in: path, colour(0.20, 0.21, 0.23), colour(0.07, 0.075, 0.085)) }

/// The lit panel and its four frames, in the square `r`.
func lightTable(_ ctx: CGContext, in r: CGRect) {
    let s = r.width
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: r.minX + x * s, y: r.minY + y * s, width: w * s, height: h * s) }
    let panel = rounded(box(0.17, 0.17, 0.66, 0.66), 0.10 * s)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 0.09 * s, color: colour(0.80, 0.96, 0.93, 0.55))
    ctx.addPath(panel)
    ctx.setFillColor(colour(0.94, 0.98, 0.97))
    ctx.fillPath()
    ctx.restoreGState()
    gradient(ctx, in: panel, colour(1, 1, 1), colour(0.86, 0.94, 0.93))
    let (cell, gap): (CGFloat, CGFloat) = (0.235, 0.05)
    let start = 0.5 - cell - gap / 2
    for column in 0..<2 {
        for row in 0..<2 {
            let frame = rounded(box(start + CGFloat(column) * (cell + gap), start + CGFloat(row) * (cell + gap), cell, cell), 0.04 * s)
            let pick = column == 1 && row == 1
            gradient(ctx, in: frame, pick ? colour(0.98, 0.72, 0.33) : colour(0.21, 0.54, 0.52), pick ? colour(0.93, 0.55, 0.20) : colour(0.12, 0.38, 0.37))
        }
    }
}

func picture(_ size: Int, alpha: Bool, draw: (CGContext) -> Void) -> CGImage {
    let info = alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: info.rawValue)!
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    draw(ctx)
    return ctx.makeImage()!
}

func write(_ size: Int, alpha: Bool, to url: URL, draw: (CGContext) -> Void) {
    // Always drawn once at 1024 and scaled down, so every size has the same shape.
    let master = picture(1024, alpha: alpha, draw: draw)
    let image = size == 1024 ? master : picture(size, alpha: alpha) { $0.draw(master, in: full) }
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { fatalError("write \(url.path)") }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("write \(url.path)") }
    print(url.path)
}

func square(_ ctx: CGContext) {
    background(ctx, CGPath(rect: full, transform: nil))
    lightTable(ctx, in: full)
}

guard CommandLine.arguments.count > 1 else { fatalError("give the path to the LightTable Mobile checkout") }
let mobile = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
write(1024, alpha: false, to: mobile.appending(path: "LightTableMobile/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"), draw: square)
