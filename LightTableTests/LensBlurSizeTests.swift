//
//  LensBlurSizeTests.swift
//  LightTableTests
//
//  LB-SIZE: the Lens Blur brush's Size slider takes the heal slider's mapping (BrushSize, HEAL-SIZE), shows its size
//  beside it, and the ring drawn over the crop-off picture is the radius the engine paints, at every zoom and on a
//  cropped, straightened photo. The pictures are made-up grey PNGs in this run's own temporary folder; nothing of his is
//  read and nothing is deleted.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class LensBlurSizeTests: XCTestCase {
    private let range = LensBlurBrush.sizeRange
    private let scale = LensBlurBrush.sizeScale
    /// The shortest track a brush Size slider has (heal's: 96 wide less THUMB1's 19-point inset on each side); the Lens
    /// Blur track fills the panel and is longer, so its points are finer still.
    private let shortestTrack = 96.0 - 2 * 19

    // MARK: The mapping

    func testTheSizeSliderSharesTheHealMappingAndIsMonotonic() {
        XCTAssertEqual(scale, .logarithmic)
        XCTAssertEqual(scale, HealToolModel.sizeScale, "one mapping for every brush")
        var last = -1.0
        for step in 0...1000 {
            let size = range.lowerBound + (range.upperBound - range.lowerBound) * Double(step) / 1000
            let p = scale.position(of: size, min: range.lowerBound, max: range.upperBound)
            XCTAssertGreaterThan(p, last, "size \(size)")
            last = p
        }
        XCTAssertEqual(scale.position(of: range.lowerBound, min: range.lowerBound, max: range.upperBound), 0, accuracy: 1e-12)
        XCTAssertEqual(scale.position(of: range.upperBound, min: range.lowerBound, max: range.upperBound), 1, accuracy: 1e-12)
    }

    func testOnePointOfTrackIsAFineStepAtEverySize() {
        let point = 1 / shortestTrack
        for size in [0.005, 0.01, 0.03, 0.1, 0.2] {
            let p = scale.position(of: size, min: range.lowerBound, max: range.upperBound)
            let next = scale.value(at: p + point, min: range.lowerBound, max: range.upperBound)
            XCTAssertLessThan(next / size, 1.08, "a point of track at \(size) is under an 8% step")
        }
        let linear = SliderScale.linear.value(at: point, min: range.lowerBound, max: range.upperBound) - range.lowerBound
        XCTAssertGreaterThan(linear / range.lowerBound, 0.8, "the old mapping: one point at the small end nearly doubled it")
        let middle = scale.position(of: LensBlurBrush.defaultSize, min: range.lowerBound, max: range.upperBound)
        XCTAssertGreaterThan(middle, 0.4, "the default size sits near the middle of the track")
        XCTAssertLessThan(middle, 0.55)
    }

    /// Stored and default sizes keep their value: only where the thumb sits changed.
    func testSizesRoundTripThroughTheSlider() {
        for size in [0.005, 0.0137, LensBlurBrush.defaultSize, 0.0625, 0.25] {
            let p = scale.position(of: size, min: range.lowerBound, max: range.upperBound)
            XCTAssertEqual(scale.value(at: p, min: range.lowerBound, max: range.upperBound), size, accuracy: size * 1e-9)
        }
        XCTAssertEqual(scale.position(of: 0.5, min: range.lowerBound, max: range.upperBound), 1)
        XCTAssertEqual(scale.position(of: 0.001, min: range.lowerBound, max: range.upperBound), 0)
        XCTAssertEqual(LensBlurBrushTool().size, 0.03, "the tool starts at the engine's own default")
    }

    func testTheSizeIsShownAsAPercentageOfTheLongEdge() {
        XCTAssertEqual(BrushSize.text(0.005), "0.50%")
        XCTAssertEqual(BrushSize.text(LensBlurBrush.defaultSize), "3.0%")
        XCTAssertEqual(BrushSize.text(0.125), "12%")
        XCTAssertEqual(BrushSize.text(0.25), "25%")
        XCTAssertEqual(BrushSize.text(0.0047), HealToolModel.sizeText(0.0047), "the heal slider shows sizes the same way")
    }

    /// The stroke the brush sends carries the size as it is: the slider is not in the engine command.
    func testTheStrokeCarriesTheSizeUnchanged() throws {
        let params = try XCTUnwrap(LensBlurBrush.strokeParams(.focus, points: [CGPoint(x: 0.5, y: 0.5)], size: 0.0137, feather: 50, flow: 100))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(params.utf8)) as? [String: Any])
        XCTAssertEqual(json["size"] as? Double, 0.0137)
    }

    // MARK: The ring against the engine

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableLBSize/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// 400 x 300 of 4-pixel horizontal stripes, dark and bright: a row inside a band is one tone along its length, and any
    /// blur pulls it towards the middle grey.
    private func stripes() throws -> URL {
        let (width, height) = (400, 300)
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = (y / 4) % 2 == 1 ? 220 : 40 } }
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let url = folder.appending(path: "stripes.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func grey(_ image: RenderedImage, _ x: Int, _ y: Int) -> Double { Double(image.rgba[y * image.stride + x * 4]) }

    /// The crop-off picture, as the loupe shows it while a Lens Blur brush is chosen.
    private func cropOff(_ engine: EmbeddedRenderEngine, _ photo: PhotoID, width: Int, id: UInt64) async throws -> RenderedImage {
        try await engine.render(RenderRequest(photo: photo, width: width, height: width, flags: [], requestID: id), priority: .editor)
    }

    /// Paints one Focus dab (feather 0) outside a Round focus, with everything else fully blurred, and checks that the ring
    /// LensBlurBrushOverlay draws for its size, on the crop-off picture drawn at `width` pixels (one point a pixel), is the
    /// radius the engine keeps sharp.
    private func checkRing(crop: String?, widths: [Int], size: Double) async throws {
        let url = try stripes()
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(url, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        let photo = try await engine.open(url)
        if let crop {
            let cropped = try await session.perform("crop.set", params: crop)
            XCTAssertTrue(cropped)
        }
        try await engine.setEdits(session.renderArguments, of: photo)
        var sharp: [RenderedImage] = []
        for (n, width) in widths.enumerated() { sharp.append(try await cropOff(engine, photo, width: width, id: UInt64(10 + n))) }

        let amount = try XCTUnwrap(catalogue[LensBlurSubject.amountID])
        let transition = try XCTUnwrap(catalogue["lensBlur.transition"])
        session.edit { $0.set(amount, to: 100) }
        session.edit { $0.set(transition, to: 0) }
        let shaped = try await session.setLensBlurShape(.round)
        XCTAssertTrue(shaped)
        // The middle of a bright band (rows 148 to 151), well outside Round.
        let spot = CGPoint(x: 0.1, y: 0.5)
        let painted = try await session.paintLensBlur(.focus, points: [spot], size: size, feather: 0, flow: 100)
        XCTAssertTrue(painted)
        try await engine.setEdits(session.renderArguments, of: photo)
        let document = try XCTUnwrap(session.document)

        for (n, width) in widths.enumerated() {
            let blurred = try await cropOff(engine, photo, width: width, id: UInt64(20 + n))
            let before = sharp[n]
            XCTAssertEqual([blurred.width, blurred.height], [before.width, before.height])
            let picture = CGSize(width: blurred.width, height: blurred.height)
            let frame = try XCTUnwrap(HealFrame(document: document, picture: picture, in: CGRect(origin: .zero, size: picture)))
            let centre = frame.screen(fromSpot: spot)
            let ring = frame.radius(of: size)
            let (cx, cy) = (Int(centre.x), Int(centre.y))
            func changed(_ x: Int) -> Double { abs(grey(blurred, x, cy) - grey(before, x, cy)) }
            let outside = changed(max(cx - Int(ring) - 4, 0))
            XCTAssertGreaterThan(outside, 30, "beside the dab the picture is blurred (width \(blurred.width))")
            var (left, right) = (cx, cx)
            while left > 0, changed(left - 1) < outside / 2 { left -= 1 }
            while right < blurred.width - 1, changed(right + 1) < outside / 2 { right += 1 }
            let kept = Double(right - left + 1) / 2
            print("LB-SIZE crop \(crop ?? "none") width \(blurred.width): ring \(ring), sharp radius \(kept), blur beside it \(outside)")
            XCTAssertEqual(Double(ring), kept, accuracy: 1.0, "width \(blurred.width), crop \(crop ?? "none")")
        }
        await engine.closePhoto(photo)
    }

    /// The photo is 400 px wide: 200, 400 and 1600 are 50%, 100% and 400%.
    func testTheRingIsTheSharpRadiusAtEveryZoom() async throws {
        try await checkRing(crop: nil, widths: [200, 400, 1600], size: 0.04)
    }

    /// The brush paints over the crop-off picture: a crop and straighten in the edit change neither the picture's frame nor
    /// the radius.
    func testTheRingIsTheSharpRadiusOnACroppedStraightenedPhoto() async throws {
        try await checkRing(crop: #"{"rect":[0.05,0.1,0.95,0.9],"angle":5}"#, widths: [200, 800], size: 0.03)
    }
}
