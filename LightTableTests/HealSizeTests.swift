//
//  HealSizeTests.swift
//  LightTableTests
//
//  HEAL-SIZE: the heal Size slider's mapping, the number shown beside it, and that the ring
//  drawn for a size is the radius the engine heals at every zoom and on a cropped, straightened photo. The pictures are
//  made-up grey PNGs in this run's own temporary folder; nothing of his is read and nothing is deleted.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class HealSizeTests: XCTestCase {
    private let range = HealToolModel.sizeRange
    private let scale = HealToolModel.sizeScale
    /// The Size slider's track in points: 96 wide less THUMB1's 19-point inset on each side.
    private let track = 96.0 - 2 * 19

    // MARK: The mapping

    func testTheSizeSliderIsLogarithmicAndMonotonic() {
        XCTAssertEqual(scale, .logarithmic)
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

    func testOnePointOfTrackIsAFineStepAtTheSmallEnd() {
        let point = 1 / track
        for size in [0.001, 0.002, 0.005, 0.01] {
            let p = scale.position(of: size, min: range.lowerBound, max: range.upperBound)
            let next = scale.value(at: p + point, min: range.lowerBound, max: range.upperBound)
            XCTAssertLessThan(next / size, 1.11, "a point of track at \(size) is under an 11% step")
            XCTAssertLessThan(next - size, 0.0011, "and well under the old linear step at \(size)")
        }
        let linear = SliderScale.linear.value(at: point, min: range.lowerBound, max: range.upperBound) - range.lowerBound
        XCTAssertGreaterThan(linear, 0.004, "the old mapping: one point was over 0.4% of the long edge, 26 px of a 6000 px photo")
        let middle = scale.position(of: 0.02, min: range.lowerBound, max: range.upperBound)
        XCTAssertGreaterThan(middle, 0.45, "the default size sits near the middle of the track")
        XCTAssertLessThan(middle, 0.6)
    }

    /// Stored sizes keep their value: only where the thumb sits changed, and a size outside the slider's range (from a
    /// sidecar) puts the thumb at the end without the slider writing anything.
    func testStoredSizesRoundTripThroughTheSlider() {
        for size in [0.001, 0.0137, 0.02, 0.0625, 0.25] {
            let p = scale.position(of: size, min: range.lowerBound, max: range.upperBound)
            XCTAssertEqual(scale.value(at: p, min: range.lowerBound, max: range.upperBound), size, accuracy: size * 1e-9)
        }
        XCTAssertEqual(scale.position(of: 0.5, min: range.lowerBound, max: range.upperBound), 1)
        XCTAssertEqual(scale.position(of: 0.0001, min: range.lowerBound, max: range.upperBound), 0)
    }

    func testTheSizeIsShownAsAPercentageOfTheLongEdge() {
        XCTAssertEqual(HealToolModel.sizeText(0.001), "0.10%")
        XCTAssertEqual(HealToolModel.sizeText(0.0047), "0.47%")
        XCTAssertEqual(HealToolModel.sizeText(0.02), "2.0%")
        XCTAssertEqual(HealToolModel.sizeText(0.25), "25%")
    }

    // MARK: The ring against the engine

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableHealSize/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// 400 x 300: dark on the left half, bright on the right.
    private func halves() throws -> URL {
        let (width, height) = (400, 300)
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = x < 200 ? 60 : 200 } }
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let url = folder.appending(path: "halves.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func grey(_ image: RenderedImage, _ x: Int, _ y: Int) -> Double { Double(image.rgba[y * image.stride + x * 4]) }

    /// The bright run along row `y` that holds `x`: the cloned disc's width there, in pixels.
    private func brightRun(_ image: RenderedImage, x: Int, y: Int, threshold: Double) -> Double {
        guard grey(image, x, y) > threshold else { return 0 }
        var (left, right) = (x, x)
        while left > 0, grey(image, left - 1, y) > threshold { left -= 1 }
        while right < image.width - 1, grey(image, right + 1, y) > threshold { right += 1 }
        return Double(right - left + 1)
    }

    /// Renders a clone spot (feather 0, its source on the bright half) and checks that the ring HealFrame draws for its
    /// size, on the picture drawn at `width` pixels (one point a pixel), is the radius the engine cloned.
    private func checkRing(crop: String?, widths: [Int], size: Double) async throws {
        let url = try halves()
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
        let spot = CGPoint(x: 0.25, y: 0.5)
        let params = #"{"mode":"clone","points":[[\#(spot.x),\#(spot.y)]],"size":\#(size),"feather":0,"opacity":100,"source":[0.5,0]}"#
        let added = try await session.perform("spot.add", params: params)
        XCTAssertTrue(added)
        try await engine.setEdits(session.renderArguments, of: photo)

        for (n, width) in widths.enumerated() {
            // The whole picture at this width first (for its height), then the window about the spot as the zoomed loupe asks.
            let whole = try await engine.render(RenderRequest(photo: photo, width: width, height: width, requestID: UInt64(10 + 2 * n), region: nil),
                                                priority: .editor)
            let picture = CGSize(width: whole.width, height: whole.height)
            let frame = try XCTUnwrap(HealFrame(framing: session.framing(source: picture), cropped: picture, in: CGRect(origin: .zero, size: picture)))
            let centre = frame.screen(fromSpot: spot)
            let ring = frame.radius(of: size)
            let half = Int(ring.rounded(.up)) + 8
            let window = PixelRect(x: max(Int(centre.x) - half, 0), y: max(Int(centre.y) - half, 0), width: 2 * half, height: 2 * half)
            let tile = try await engine.render(RenderRequest(photo: photo, width: whole.width, height: whole.height, requestID: UInt64(11 + 2 * n),
                                                             region: window), priority: .editor)
            let (cx, cy) = (Int(centre.x.rounded()) - window.x, Int(centre.y.rounded()) - window.y)
            let threshold = (grey(tile, 0, cy) + grey(whole, whole.width - 2, whole.height / 2)) / 2
            let cloned = brightRun(tile, x: cx, y: cy, threshold: threshold) / 2
            print("HEAL-SIZE crop \(crop ?? "none") width \(whole.width): ring \(ring), cloned radius \(cloned)")
            XCTAssertEqual(Double(ring), cloned, accuracy: 1.0, "width \(whole.width), crop \(crop ?? "none")")
        }
    }

    /// The photo is 400 px wide: 100, 400 and 1600 are 25%, 100% and 400%.
    func testTheRingIsTheClonedRadiusAtEveryZoom() async throws {
        try await checkRing(crop: nil, widths: [100, 400, 1600], size: 0.05)
    }

    func testTheRingIsTheClonedRadiusOnACroppedStraightenedPhoto() async throws {
        try await checkRing(crop: #"{"rect":[0.05,0.1,0.95,0.9],"angle":5}"#, widths: [180, 720, 1440], size: 0.04)
    }
}
