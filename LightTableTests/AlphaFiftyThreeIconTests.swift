//
//  AlphaFiftyThreeIconTests.swift
//  LightTableTests
//
//  tools/lighttable_ring_icon.py fills Apple's continuous rounded square (824 of 1024, corner radius 185) with near
//  black and draws a ring of light trails on it, teal at the upper left to amber at the lower right: opaque inside the
//  shape, at most a faint black shadow outside it, a dark centre and a bright ring. Read only.
//

import ImageIO
import XCTest

final class AlphaFiftyThreeIconTests: XCTestCase {
    private let set = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "LightTable/Assets.xcassets/AppIcon.appiconset", directoryHint: .isDirectory)

    private func pixels(_ name: String) throws -> (width: Int, rgba: [UInt8]) {
        let url = set.appending(path: name)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil), name)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), name)
        var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = try XCTUnwrap(CGContext(data: &rgba, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (image.width, rgba)
    }

    func testTheTileFillsTheMacShapeWithOnlyASoftShadowOutside() throws {
        let (w, rgba) = try pixels("icon_512x512@2x.png")
        func at(_ x: Int, _ y: Int) -> (alpha: Int, light: Int) {
            let i = (y * w + x) * 4
            return (Int(rgba[i + 3]), (Int(rgba[i]) + Int(rgba[i + 1]) + Int(rgba[i + 2])) / 3)
        }
        func shadow(_ x: Int, _ y: Int) {
            XCTAssertLessThan(at(x, y).alpha, 100, "no more than the shadow at \(x),\(y)")
            XCTAssertEqual(at(x, y).light, 0, "the shadow is black at \(x),\(y)")
        }
        // Each corner of the 824 square: the continuous corner crosses the diagonal 54 points in.
        for (cx, cy, dx, dy) in [(100, 100, 1, 1), (923, 100, -1, 1), (100, 923, 1, -1), (923, 923, -1, -1)] {
            shadow(cx + dx * 46, cy + dy * 46)
            XCTAssertEqual(at(cx + dx * 62, cy + dy * 62).alpha, 255, "the tile fills the shape at corner \(cx),\(cy)")
        }
        // Each side: the shadow just outside, the opaque tile just inside.
        for (out, inn) in [((512, 97), (512, 103)), ((512, 926), (512, 920)), ((97, 512), (103, 512)), ((926, 512), (920, 512))] {
            shadow(out.0, out.1)
            XCTAssertEqual(at(inn.0, inn.1).alpha, 255, "opaque inside at \(inn)")
        }
    }

    func testTheRingRunsFromTealToAmberRoundADarkCentre() throws {
        let (w, rgba) = try pixels("icon_512x512@2x.png")
        func rgb(_ x: Int, _ y: Int) -> (red: Int, green: Int, blue: Int) {
            let i = (y * w + x) * 4
            return (Int(rgba[i]), Int(rgba[i + 1]), Int(rgba[i + 2]))
        }
        let centre = rgb(512, 512)
        XCTAssertLessThan(max(centre.red, centre.green, centre.blue), 40, "the dark centre")
        let gap = rgb(600, 200)
        XCTAssertLessThan(max(gap.red, gap.green, gap.blue), 60, "the opening at the upper right")
        for (x, y) in [(512, 684), (684, 512)] {
            let edge = rgb(x, y)
            XCTAssertGreaterThan(min(edge.red, edge.green, edge.blue), 200, "the ring's bright inner edge at \(x),\(y)")
        }
        let teal = rgb(230, 330), amber = rgb(780, 700)
        XCTAssertGreaterThan(teal.green, teal.red + 100, "teal at the upper left")
        XCTAssertGreaterThan(teal.blue, teal.red + 100, "teal at the upper left")
        XCTAssertGreaterThan(amber.red, amber.blue + 60, "amber at the lower right")
    }

    func testOnlyShadowInTheCornersAtAnySize() throws {
        for (name, size) in [("icon_16x16.png", 16), ("icon_32x32.png", 32), ("icon_128x128.png", 128), ("icon_256x256.png", 256), ("icon_512x512.png", 512)] {
            let (w, rgba) = try pixels(name)
            XCTAssertEqual(w, size, name)
            let s = Double(size) / 1024
            // The four corners of the 824 square, 10 points in along the diagonal: outside the continuous corner, and at
            // 16 pixels still a whole pixel clear of it.
            for (x, y) in [(110.0, 110.0), (913.0, 110.0), (110.0, 913.0), (913.0, 913.0)] {
                let (px, py) = (Int(x * s), Int(y * s))
                XCTAssertLessThan(rgba[(py * w + px) * 4 + 3], 40, "\(name) corner \(px),\(py)")
            }
        }
    }
}
