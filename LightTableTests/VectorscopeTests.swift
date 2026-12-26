//
//  VectorscopeTests.swift
//  LightTableTests
//
//  VEC1: the Vectorscope panel's logic. Known colours land on their targets' angles, greys at the centre, the density
//  shading on empty and solid pictures, sampling through the Histogram's path, the latest picture winning, and the panel
//  in the dock. Synthetic pixels only.
//

import CoreGraphics
import XCTest

@MainActor
final class VectorscopeTests: XCTestCase {
    private func scope(_ pixels: [[UInt8]]) -> Vectorscope {
        let bytes = Array(pixels.map { $0 + [255] }.joined())
        return bytes.withUnsafeBytes { Vectorscope(rgba: $0, width: pixels.count, height: 1, stride: pixels.count * 4) }
    }

    private func angle(_ point: CGPoint) -> Double {
        let degrees = atan2(0.5 - point.y, point.x - 0.5) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    private func flat(width: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: 1))
        return context.makeImage()!
    }

    // MARK: Where colours land

    func testTheSixTargetsSitAtTheirRec709Angles() {
        let expected: [Vectorscope.Target: Double] = [.red: 102.9, .magenta: 49.7, .blue: 354.8, .cyan: 282.9, .green: 229.7, .yellow: 174.8]
        for target in Vectorscope.Target.allCases {
            XCTAssertEqual(angle(target.point), expected[target]!, accuracy: 0.1, "\(target)")
            let radius = hypot(target.point.x - 0.5, target.point.y - 0.5)
            XCTAssertLessThan(radius, 0.5, "\(target): inside the rim")
            XCTAssertGreaterThan(radius, 0.375, "\(target): in the outer quarter")
        }
        XCTAssertEqual(Set(Vectorscope.Target.allCases.map(\.label)).count, 6)
    }

    func testAPurePixelLandsInItsTargetsBin() {
        for target in Vectorscope.Target.allCases {
            let s = scope([target.rgb])
            XCTAssertEqual(s.counts.reduce(0, +), 1)
            XCTAssertEqual(s.counts[Vectorscope.bin(target.point)], 1, "\(target)")
        }
    }

    func testGreysOfEveryLevelLandAtTheCentre() {
        let s = scope([[0, 0, 0], [128, 128, 128], [255, 255, 255], [37, 37, 37]])
        let centre = Vectorscope.bin(CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(centre, Vectorscope.side / 2 * Vectorscope.side + Vectorscope.side / 2)
        XCTAssertEqual(s.counts[centre], 4)
    }

    func testTheSkinLineRunsBetweenRedAndYellow() {
        let skin = angle(Vectorscope.skinLineEnd)
        XCTAssertEqual(skin, Vectorscope.skinAngle, accuracy: 0.001)
        XCTAssertGreaterThan(skin, angle(Vectorscope.Target.red.point))
        XCTAssertLessThan(skin, angle(Vectorscope.Target.yellow.point))
        XCTAssertEqual(hypot(Vectorscope.skinLineEnd.x - 0.5, Vectorscope.skinLineEnd.y - 0.5), 0.5, accuracy: 1e-9, "to the rim")
    }

    // MARK: Skin readout (SKIN-a)

    /// A pixel at the given hue angle (degrees from the Cb axis) and Cb/Cr radius, mid luma, as 8-bit sRGB.
    private func pixel(angle degrees: Double, radius: Double = 0.14, luma: Double = 0.55) -> [UInt8] {
        let cb = radius * cos(degrees * .pi / 180), cr = radius * sin(degrees * .pi / 180)
        let r = luma + 1.5748 * cr, b = luma + 1.8556 * cb
        let g = (luma - 0.2126 * r - 0.0722 * b) / 0.7152
        return [r, g, b].map { UInt8(max(0, min(255, ($0 * 255).rounded()))) }
    }

    func testASkinPatchOnTheLineReadsAboutZero() throws {
        let skin = try XCTUnwrap(scope(Array(repeating: pixel(angle: 123), count: 50) + Array(repeating: [20, 20, 20], count: 50)).skin)
        XCTAssertEqual(skin.deviation, 0, accuracy: 1.0)
        XCTAssertEqual(skin.count, 50)
        XCTAssertEqual(skin.fraction, 0.5, accuracy: 1e-9)
    }

    func testAPatchTurnedTowardRedReadsNegativeAndTowardYellowPositive() throws {
        let red = try XCTUnwrap(scope(Array(repeating: pixel(angle: 113), count: 20)).skin)
        XCTAssertEqual(red.deviation, -10, accuracy: 1.5)
        let yellow = try XCTUnwrap(scope(Array(repeating: pixel(angle: 133), count: 20)).skin)
        XCTAssertEqual(yellow.deviation, 10, accuracy: 1.5)
        XCTAssertEqual(yellow.hue, Vectorscope.skinAngle + yellow.deviation, accuracy: 1e-9)
    }

    func testGreyAndBlueAndTooFewPixelsReadNone() {
        XCTAssertNil(scope(Array(repeating: [128, 128, 128], count: 100)).skin)
        XCTAssertNil(scope(Array(repeating: [20, 40, 220], count: 100)).skin)
        XCTAssertNil(scope(Array(repeating: pixel(angle: 123), count: 1) + Array(repeating: [128, 128, 128], count: 999)).skin, "0.1 percent")
        XCTAssertNil(scope([]).skin)
    }

    func testTheGateRejectsTooPaleTooVividTooDarkAndTooBright() {
        XCTAssertNil(scope(Array(repeating: pixel(angle: 123, radius: 0.01), count: 20)).skin, "chroma floor")
        XCTAssertNil(scope(Array(repeating: pixel(angle: 123, radius: 0.5, luma: 0.5), count: 20)).skin, "chroma ceiling")
        XCTAssertNil(scope(Array(repeating: pixel(angle: 123, luma: 0.03), count: 20)).skin, "near black")
        XCTAssertNil(scope(Array(repeating: pixel(angle: 123, radius: 0.05, luma: 0.99), count: 20)).skin, "near white")
        XCTAssertNil(scope(Array(repeating: pixel(angle: 123 + 60), count: 20)).skin, "hue too far from the line")
    }

    func testSkinWordsReadPlainly() {
        func skin(_ deviation: Double) -> Vectorscope.Skin {
            .init(hue: Vectorscope.skinAngle + deviation, deviation: deviation, count: 10, fraction: 0.1)
        }
        XCTAssertEqual(VectorscopeWords.skin(skin(0.3)), "Skin: on the line")
        XCTAssertEqual(VectorscopeWords.skin(skin(-0.4)), "Skin: on the line")
        XCTAssertEqual(VectorscopeWords.skin(skin(-4.2)), "Skin: 4 deg toward red")
        XCTAssertEqual(VectorscopeWords.skin(skin(9.6)), "Skin: 10 deg toward yellow")
        XCTAssertEqual(VectorscopeWords.skin(nil), "No skin found")
    }

    // MARK: Shading

    func testNothingCountedShadesNothing() {
        let empty = [UInt8]().withUnsafeBytes { Vectorscope(rgba: $0, width: 0, height: 0, stride: 0) }
        XCTAssertEqual(empty.counts.count, Vectorscope.side * Vectorscope.side)
        XCTAssertEqual(empty.densities(), [UInt8](repeating: 0, count: Vectorscope.side * Vectorscope.side))
    }

    func testASolidColourIsOneFullBin() {
        let s = scope([[200, 60, 40], [200, 60, 40], [200, 60, 40]])
        let shades = s.densities()
        XCTAssertEqual(shades.filter { $0 > 0 }, [255])
        XCTAssertNotNil(s.densityImage())
    }

    func testAFainterBinIsDimmerButStillShows() {
        var s = [UInt8]().withUnsafeBytes { Vectorscope(rgba: $0, width: 0, height: 0, stride: 0) }
        s.counts[0] = 1000
        s.counts[1] = 1
        let shades = s.densities()
        XCTAssertEqual(shades[0], 255)
        XCTAssertGreaterThan(shades[1], 0, "one pixel still shows")
        XCTAssertLessThan(shades[1], 255)
    }

    // MARK: Sampling and liveness

    func testAnSRGBPictureIsSampledLikeTheHistogram() throws {
        let s = try XCTUnwrap(Vectorscope.sampled(flat(width: 5, red: 0, green: 0, blue: 1)))
        XCTAssertEqual(s.counts[Vectorscope.bin(Vectorscope.Target.blue.point)], 5)
    }

    func testPicturesSentTogetherAreCountedOnceTheLatest() async {
        let model = PictureCounter<Vectorscope> { Vectorscope.sampled($0) }
        let last = flat(width: 3, red: 0, green: 1, blue: 0)
        model.show(flat(width: 1, red: 1, green: 0, blue: 0))
        model.show(last)
        await model.settled()
        XCTAssertEqual(model.value, Vectorscope.sampled(last))
        model.show(nil)
        XCTAssertNil(model.value)
    }

    // MARK: The dock

    func testTheDefaultLayoutPutsTheVectorscopeUnderTheHistogram() {
        let layout = PanelLayout.spread
        XCTAssertEqual(layout.right, [.histogram, .vectorscope, .presets, .edit])
        XCTAssertFalse(layout.collapsed.contains(.vectorscope), "its switch starts off, so it is not folded too")
        XCTAssertEqual(layout.shown(.right, photoOpen: true, editorOpen: true, histogramOpen: true), [.histogram, .presets, .edit],
                       "off until its switch is on")
        XCTAssertEqual(layout.shown(.right, photoOpen: false, editorOpen: false, vectorscopeOpen: true), [.vectorscope])
        XCTAssertEqual(DockPanel.vectorscope.title, "Vectorscope")
        XCTAssertTrue(DockPanel.vectorscope.collapsible)
        XCTAssertTrue(DockPanel.vectorscope.boxed)
    }

    func testALayoutFromBeforeTheVectorscopeGainsItAbovePresets() throws {
        let old = try XCTUnwrap(PanelLayout(json: ["version": 1, "arrangement": 2, "left": ["photo", "navigator"], "right": ["histogram", "presets", "edit"],
                                                   "collapsed": ["navigator"]] as [String: Any]))
        XCTAssertEqual(old, .spread)
        let moved = try XCTUnwrap(PanelLayout(json: ["arrangement": 2, "left": ["photo", "navigator", "histogram"], "right": ["presets", "edit"]] as [String: Any]))
        XCTAssertEqual(moved.right, [.vectorscope, .presets, .edit])
    }

    func testTheWordsNameTheVectorscope() {
        XCTAssertTrue(DockWords.all.contains("Vectorscope"))
        XCTAssertEqual(VectorscopeWords.all.count, Set(VectorscopeWords.all).count, "no two words alike")
    }
}
