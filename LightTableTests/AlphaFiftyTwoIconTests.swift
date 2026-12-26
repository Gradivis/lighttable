//
//  AlphaFiftyTwoIconTests.swift
//  LightTableTests
//
//  The app icon, drawn by tools/lighttable_ring_icon.py, placed on the standard macOS icon
//  grid (824 of 1024, centred, transparent around it). Every one of the ten Mac sizes is
//  there at its pixel size, and none is blank. Read only.
//

import ImageIO
import XCTest

final class AlphaFiftyTwoIconTests: XCTestCase {
    private let set = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "LightTable/Assets.xcassets/AppIcon.appiconset", directoryHint: .isDirectory)

    /// RGBA bytes of the image, drawn unscaled.
    private func pixels(_ url: URL) throws -> (width: Int, height: Int, rgba: [UInt8]) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil), url.lastPathComponent)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), url.lastPathComponent)
        var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = try XCTUnwrap(CGContext(data: &rgba, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (image.width, image.height, rgba)
    }

    func testAllTenMacSizesAreThereAtTheirPixelSizesAndNoneIsBlank() throws {
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                let (w, h, rgba) = try pixels(set.appending(path: name))
                XCTAssertEqual(w, base * scale, name)
                XCTAssertEqual(h, base * scale, name)
                let opaque = stride(from: 3, to: rgba.count, by: 4).filter { rgba[$0] > 0 }.count
                XCTAssertGreaterThan(opaque, w * h / 4, "\(name) is not blank")
                var colours = Set<Int>()
                for at in stride(from: 0, to: rgba.count, by: 4) {
                    let red = Int(rgba[at]), green = Int(rgba[at + 1]), blue = Int(rgba[at + 2])
                    colours.insert(red << 16 | green << 8 | blue)
                }
                XCTAssertGreaterThan(colours.count, 1, "\(name) is not one flat colour")
            }
        }
    }

    func testTheArtworkSitsOnTheMacIconGrid() throws {
        let (w, _, rgba) = try pixels(set.appending(path: "icon_512x512@2x.png"))
        func alpha(_ x: Int, _ y: Int) -> UInt8 { rgba[(y * w + x) * 4 + 3] }
        // Outside the centred 824-point square: transparent. A few points inside its edge: the artwork.
        for (x, y) in [(0, 0), (1023, 0), (0, 1023), (1023, 1023), (50, 512), (512, 50), (980, 512), (512, 980)] {
            XCTAssertEqual(alpha(x, y), 0, "transparent at \(x),\(y)")
        }
        XCTAssertGreaterThan(alpha(512, 512), 0, "the artwork at the centre")
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "docs/icon/AppIcon-source-1024.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "the artwork is kept in the repo")
    }
}
