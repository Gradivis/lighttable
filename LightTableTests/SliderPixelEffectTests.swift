import XCTest
import CoreGraphics
import ImageIO
import LightTableKit
import UniformTypeIdentifiers

//
//  SliderPixelEffectTests.swift
//  LightTableTests
//
//  Shadows, Whites, Clarity and Vibrance at full size (1:1) on a synthetic picture made in the test, in both
//  directions: each must change the pixels of the region it targets and move that region's measure in opposite senses.
//  The picture has four vertical bands (so the measure does not depend on which way up the engine hands rows back):
//  dark greys, a mid-grey checker, bright greys, and low-saturation colours. Nothing outside this run's own temporary
//  folder is read or written, and nothing is deleted.
//

final class SliderPixelEffectTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private static let size = (width: 384, height: 256)

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableSliderPixels/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try writePicture(to: original)
    }

    private var original: URL { folder.appending(path: "SYNTH.JPG") }

    // MARK: The picture

    private enum Band: Int { case shadows = 0, mids, highlights, muted }

    private func writePicture(to url: URL) throws {
        let (w, h) = Self.size
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            let t = Double(y) / Double(h - 1)
            for x in 0..<w {
                let rgb: (Double, Double, Double)
                switch x * 4 / w {
                case 0: let v = 0.04 + 0.16 * t; rgb = (v, v, v)
                case 1: let v = ((x / 12) + (y / 12)) % 2 == 0 ? 0.40 : 0.60; rgb = (v, v, v)
                case 2: let v = 0.80 + 0.17 * t; rgb = (v, v, v)
                default: rgb = Self.hsv(hue: t, saturation: 0.18, value: 0.6)
                }
                let i = (y * w + x) * 4
                bytes[i] = UInt8((rgb.0 * 255).rounded())
                bytes[i + 1] = UInt8((rgb.1 * 255).rounded())
                bytes[i + 2] = UInt8((rgb.2 * 255).rounded())
            }
        }
        let ctx = try XCTUnwrap(CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(ctx.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private static func hsv(hue: Double, saturation s: Double, value v: Double) -> (Double, Double, Double) {
        let h = (hue.truncatingRemainder(dividingBy: 1)) * 6
        let c = v * s, x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)), m = v - c
        let (r, g, b): (Double, Double, Double) = switch Int(h) {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        return (r + m, g + m, b + m)
    }

    // MARK: Measures (0...255 scale), over a band's inner area, away from JPEG bleed at the band edges

    private struct Pixels {
        let width: Int, height: Int, stride: Int, bytes: [UInt8]

        init(_ image: RenderedImage) {
            width = image.width
            height = image.height
            stride = image.stride
            bytes = [UInt8](image.rgba)
        }

        func points(in band: Band) -> [(r: Double, g: Double, b: Double)] {
            let x0 = width * (band.rawValue * 100 + 6) / 400, x1 = width * (band.rawValue * 100 + 94) / 400
            let y0 = height * 5 / 100, y1 = height * 95 / 100
            var out: [(r: Double, g: Double, b: Double)] = []
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let i = y * stride + x * 4
                    out.append((Double(bytes[i]), Double(bytes[i + 1]), Double(bytes[i + 2])))
                }
            }
            return out
        }
    }

    private static func luma(_ p: (r: Double, g: Double, b: Double)) -> Double { 0.2126 * p.r + 0.7152 * p.g + 0.0722 * p.b }

    private static func meanLuma(_ points: [(r: Double, g: Double, b: Double)]) -> Double {
        points.map(luma).reduce(0, +) / Double(points.count)
    }

    private static func lumaSpread(_ points: [(r: Double, g: Double, b: Double)]) -> Double {
        let values = points.map(luma)
        let mean = values.reduce(0, +) / Double(values.count)
        return (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
    }

    private static func meanChroma(_ points: [(r: Double, g: Double, b: Double)]) -> Double {
        points.map { max($0.r, $0.g, $0.b) - min($0.r, $0.g, $0.b) }.reduce(0, +) / Double(points.count)
    }

    private static func meanAbsoluteDifference(_ a: [(r: Double, g: Double, b: Double)], _ b: [(r: Double, g: Double, b: Double)]) -> Double {
        zip(a, b).map { abs($0.r - $1.r) + abs($0.g - $1.g) + abs($0.b - $1.b) }.reduce(0, +) / Double(3 * a.count)
    }

    // MARK: The renders

    private struct Effect {
        let plusValue: Double, minusValue: Double
        let zero: Double, plus: Double, minus: Double
        let plusDifference: Double, minusDifference: Double

        var summary: String {
            String(format: "zero %.3f, +%.2f -> %.3f (mean abs diff %.3f), %.2f -> %.3f (mean abs diff %.3f)",
                   zero, plusValue, plus, plusDifference, minusValue, minus, minusDifference)
        }
    }

    /// Renders the picture at its own size with `controlID` at its default, then at 60% of the way to its maximum and to
    /// its minimum (+60 and -60 on a -100...100 scale), and measures `band` in each.
    private func effect(of controlID: String, in band: Band,
                        measure: ([(r: Double, g: Double, b: Double)]) -> Double) async throws -> Effect {
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        let control = try XCTUnwrap(catalogue[controlID], "\(controlID) is not in the engine's catalogue")
        let plusValue = control.defaultValue + 0.6 * (control.max - control.defaultValue)
        let minusValue = control.defaultValue + 0.6 * (control.min - control.defaultValue)
        XCTAssertGreaterThan(plusValue, control.defaultValue, "\(controlID) has room above its default")
        XCTAssertLessThan(minusValue, control.defaultValue, "\(controlID) has room below its default")

        let photo = try await engine.open(original)
        var request: UInt64 = 0
        func render(_ value: Double) async throws -> [(r: Double, g: Double, b: Double)] {
            request += 1
            try await engine.setEdits(values: [controlID: value], of: photo)
            let image = try await engine.render(RenderRequest(photo: photo, width: Self.size.width, height: Self.size.height, requestID: request),
                                                priority: .editor)
            XCTAssertEqual([image.width, image.height], [Self.size.width, Self.size.height], "rendered 1:1")
            return Pixels(image).points(in: band)
        }
        let zero = try await render(control.defaultValue)
        let plus = try await render(plusValue)
        let minus = try await render(minusValue)
        await engine.closePhoto(photo)
        return Effect(plusValue: plusValue, minusValue: minusValue,
                      zero: measure(zero), plus: measure(plus), minus: measure(minus),
                      plusDifference: Self.meanAbsoluteDifference(zero, plus), minusDifference: Self.meanAbsoluteDifference(zero, minus))
    }

    /// Below one level in 255 on average, the change is not one anybody would see.
    private static let visible = 1.0

    private func assertBothDirections(_ name: String, _ e: Effect, file: StaticString = #filePath, line: UInt = #line) {
        print("PIXELS \(name): \(e.summary)")
        XCTAssertGreaterThan(e.plusDifference, Self.visible, "\(name) up changes the pixels: \(e.summary)", file: file, line: line)
        XCTAssertGreaterThan(e.minusDifference, Self.visible, "\(name) down changes the pixels: \(e.summary)", file: file, line: line)
        XCTAssertGreaterThan(e.plus, e.zero, "\(name) up raises the measure: \(e.summary)", file: file, line: line)
        XCTAssertLessThan(e.minus, e.zero, "\(name) down lowers the measure: \(e.summary)", file: file, line: line)
    }

    // MARK: Tests

    func testShadowsBrightenAndDarkenTheDarkBand() async throws {
        let e = try await effect(of: "light.shadows", in: .shadows, measure: Self.meanLuma)
        assertBothDirections("Shadows (dark band, mean luma)", e)
    }

    func testWhitesBrightenAndDarkenTheBrightBand() async throws {
        let e = try await effect(of: "light.whites", in: .highlights, measure: Self.meanLuma)
        assertBothDirections("Whites (bright band, mean luma)", e)
    }

    func testClarityRaisesAndLowersLocalContrastInTheMidCheck() async throws {
        let e = try await effect(of: "effects.clarity", in: .mids, measure: Self.lumaSpread)
        assertBothDirections("Clarity (mid checker, luma standard deviation)", e)
    }

    func testVibranceRaisesAndLowersTheChromaOfMutedColours() async throws {
        let e = try await effect(of: "color.vibrance", in: .muted, measure: Self.meanChroma)
        assertBothDirections("Vibrance (muted colours, mean chroma)", e)
    }
}
