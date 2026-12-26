//
//  FitBoxTests.swift
//  LightTableTests
//
//  Q1b: the loupe's fit picture is made for the view's exact pixels on the screen it is on, drawn
//  1:1, made again when the screen's scale changes, and the closed panel's decode is sized to the screen, never past
//  the file or 5120. Files only under this run's own folder (LightTestRunRoot).
//

import AppKit
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

final class FitBoxTests: XCTestCase {
    /// The engine's fit: the photo scaled to fit the box (never up), whole pixels.
    private func engineFit(_ photo: CGSize, _ box: FitRenderSize.Box) -> CGSize {
        let k = min(CGFloat(box.width) / photo.width, CGFloat(box.height) / photo.height)
        return CGSize(width: (photo.width * k).rounded(), height: (photo.height * k).rounded())
    }

    private let landscape = CGSize(width: 5760, height: 3840)
    private let portrait = CGSize(width: 4160, height: 6240)
    /// The picture area with the panel closed and open, on the laptop (1512 x 982 pt) and on the BenQ at "looks like
    /// 2560 x 1440" (both scale 2), and on a 1x screen.
    private let views: [(String, CGSize, CGFloat)] = [
        ("laptop, panel closed", CGSize(width: 1352, height: 801.5), 2),
        ("laptop, panel open", CGSize(width: 1012.5, height: 801.5), 2),
        ("BenQ, panel closed", CGSize(width: 2400, height: 1259), 2),
        ("BenQ, panel open", CGSize(width: 2060, height: 1259), 2),
        ("1x screen", CGSize(width: 1700.5, height: 950), 1),
    ]

    func testTheBoxIsTheViewsOwnPixels() {
        XCTAssertEqual(FitRenderSize.box(view: CGSize(width: 1352, height: 801.5), scale: 2), .init(width: 2704, height: 1603))
        XCTAssertEqual(FitRenderSize.box(view: CGSize(width: 2060, height: 1259), scale: 2), .init(width: 4120, height: 2518))
        XCTAssertEqual(FitRenderSize.box(view: CGSize(width: 1700.5, height: 950), scale: 1), .init(width: 1700, height: 950))
        XCTAssertEqual(FitRenderSize.box(view: CGSize(width: 600, height: 1100), scale: 2), .init(width: 1200, height: 2200), "a tall view")
        XCTAssertEqual(FitRenderSize.box(view: CGSize(width: 300, height: 200), scale: 2), .init(width: 600, height: 400), "no floor: a small view renders small")
    }

    func testPastTheCapTheBoxShrinksAsAWhole() {
        XCTAssertEqual(FitRenderSize.box(view: CGSize(width: 3000, height: 1500), scale: 2), .init(width: 5120, height: 2560))
        XCTAssertEqual(FitRenderSize.box(view: CGSize(width: 1500, height: 3008), scale: 2).longEdge, 5120)
    }

    func testBadInputGivesTheOldSquare() {
        XCTAssertEqual(FitRenderSize.box(view: .zero, scale: 2), .init(square: 2048))
        XCTAssertEqual(FitRenderSize.box(view: CGSize(width: CGFloat.nan, height: 900), scale: 2), .init(square: 2048))
        XCTAssertEqual(FitRenderSize.box(view: CGSize(width: 1400, height: 900), scale: 0), .init(width: 1400, height: 900), "no scale counts as 1")
        XCTAssertEqual(FitRenderSize.box(view: CGSize(width: 1400, height: 900), scale: .nan), .init(width: 1400, height: 900))
    }

    /// Every view on both screens, panel open and closed, landscape and portrait: the engine's picture for the box is
    /// drawn at exactly its own pixels, on the pixel grid, inside the view.
    func testTheRenderForTheBoxIsDrawnOneToOne() throws {
        for (name, view, scale) in views {
            for photo in [landscape, portrait] {
                let pixels = engineFit(photo, FitRenderSize.box(view: view, scale: scale))
                let rect = try XCTUnwrap(FitRenderSize.nativeRect(pixels: pixels, view: view, scale: scale), "\(name) \(photo)")
                XCTAssertEqual(rect.width * scale, pixels.width, name)
                XCTAssertEqual(rect.height * scale, pixels.height, name)
                XCTAssertEqual((rect.minX * scale).rounded(), rect.minX * scale, "\(name): on the pixel grid")
                XCTAssertEqual((rect.minY * scale).rounded(), rect.minY * scale, "\(name): on the pixel grid")
                XCTAssertGreaterThanOrEqual(rect.minX, 0, name)
                XCTAssertGreaterThanOrEqual(rect.minY, 0, name)
                XCTAssertLessThanOrEqual(rect.maxX, view.width + 0.5, name)
                XCTAssertLessThanOrEqual(rect.maxY, view.height + 0.5, name)
                // it fills the view at fit: touching both sides on its limiting axis, within a pixel
                XCTAssertLessThanOrEqual(min(view.width - rect.width, view.height - rect.height) * scale, 1, name)
            }
        }
    }

    func testAPictureNotMadeForTheViewIsScaledAsBefore() {
        let view = CGSize(width: 1352, height: 801.5)
        XCTAssertNil(FitRenderSize.nativeRect(pixels: CGSize(width: 2048, height: 1365), view: view, scale: 2), "the old square render")
        XCTAssertNil(FitRenderSize.nativeRect(pixels: CGSize(width: 720, height: 480), view: view, scale: 2), "a tile standing in")
        XCTAssertNil(FitRenderSize.nativeRect(pixels: CGSize(width: 3000, height: 2000), view: view, scale: 2), "a larger decode")
        XCTAssertNil(FitRenderSize.nativeRect(pixels: CGSize(width: 2404, height: 1603), view: view, scale: 1), "made for the other scale")
        XCTAssertNil(FitRenderSize.nativeRect(pixels: .zero, view: view, scale: 2))
        XCTAssertNil(FitRenderSize.nativeRect(pixels: CGSize(width: 2404, height: 1603), view: .zero, scale: 2))
    }

    /// Moving the window to a screen of another scale asks for a new picture (the render job and the decode are keyed by
    /// the box); to another screen of the same scale (the laptop and the BenQ, both 2x) it asks for none.
    func testAScreenOfAnotherScaleAsksForANewPicture() {
        let view = CGSize(width: 1352, height: 801.5)
        let retina = FitRenderSize.box(view: view, scale: 2)
        let oneX = FitRenderSize.box(view: view, scale: 1)
        XCTAssertNotEqual(retina, oneX)
        XCTAssertNotEqual(EditRenderQueue.Job(arguments: [], fitBox: retina), EditRenderQueue.Job(arguments: [], fitBox: oneX))
        XCTAssertEqual(FitRenderSize.box(view: view, scale: 2), retina, "same scale, same box: no render")
        XCTAssertEqual(EditRenderQueue.Job(arguments: [], fitBox: retina), EditRenderQueue.Job(arguments: [], fitBox: retina))
        // the picture made for the old screen is not drawn 1:1 on the new one (it is scaled until the new one lands)
        let old = engineFit(landscape, retina)
        XCTAssertNil(FitRenderSize.nativeRect(pixels: old, view: view, scale: 1))
        XCTAssertNotNil(FitRenderSize.nativeRect(pixels: engineFit(landscape, oneX), view: view, scale: 1))
        XCTAssertGreaterThan(FitRenderSize.settle, .zero, "a drag settles before a new picture is asked for")
    }

    func testTheSquareEdgeStillWorks() {
        var job = EditRenderQueue.Job(arguments: [], fitEdge: 2560)
        XCTAssertEqual(job.fitBox, .init(square: 2560))
        job.fitEdge = 256
        XCTAssertEqual(job.fitBox, .init(square: 256))
        XCTAssertEqual(EditRenderQueue.Job(arguments: []).fitBox, .init(square: FitRenderSize.floor))
    }

    // MARK: The closed panel's decode

    func testTheDecodeEdgeFillsTheBoxNeverPastTheFileOrTheCap() {
        let box = FitRenderSize.Box(width: 2704, height: 1603)
        XCTAssertEqual(FitRenderSize.fittedEdge(pixels: landscape, box: box), 2404, "the height limits a 3:2 in this view")
        XCTAssertEqual(FitRenderSize.fittedEdge(pixels: portrait, box: box), 1603)
        XCTAssertEqual(FitRenderSize.fittedEdge(pixels: CGSize(width: 1200, height: 800), box: box), 1200, "never past the file")
        XCTAssertEqual(FitRenderSize.fittedEdge(pixels: CGSize(width: 9000, height: 6000), box: .init(width: 9000, height: 6000)), 5120)
        XCTAssertEqual(FitRenderSize.fittedEdge(pixels: .zero, box: box), 2704, "unknown size: the box's long edge")
        XCTAssertEqual(FitRenderSize.fittedEdge(pixels: landscape, box: Thumbnails.loupeBox), 3000, "no view: the old 3000")
    }

    private func jpeg(_ name: String, _ size: CGSize, orientation: Int = 1) throws -> URL {
        let root = URL(fileURLWithPath: LightTestRunRoot.path).appending(path: "lt-q1b-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appending(path: name)
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func longEdge(_ image: NSImage?) throws -> Int {
        let size = Thumbnails.pixels(of: try XCTUnwrap(image))
        return Int(max(size.width, size.height))
    }

    func testTheLoupeDecodeIsTheScreensSize() async throws {
        let url = try jpeg("big.jpg", CGSize(width: 6000, height: 4000))
        let laptop = FitRenderSize.Box(width: 2704, height: 1603)
        let decoded = await Thumbnails.large(for: url, box: laptop)
        XCTAssertEqual(try longEdge(decoded), FitRenderSize.fittedEdge(pixels: CGSize(width: 6000, height: 4000), box: laptop))
        XCTAssertNotNil(FitRenderSize.nativeRect(pixels: Thumbnails.pixels(of: try XCTUnwrap(decoded)),
                                                 view: CGSize(width: 1352, height: 801.5), scale: 2), "drawn 1:1")
        let benq = await Thumbnails.large(for: url, box: .init(width: 4800, height: 2518))
        XCTAssertEqual(try longEdge(benq), 3777, "a bigger screen decodes bigger, never the file's 6000")
        let wider = await Thumbnails.large(for: url, box: .init(width: 5000, height: 2518))
        XCTAssertTrue(wider === benq, "a box needing the same edge reuses the kept decode")
        let capped = await Thumbnails.large(for: url, box: .init(width: 9000, height: 9000))
        XCTAssertEqual(try longEdge(capped), 5120)
    }

    func testASmallOrTurnedFileIsNeverScaledUp() async throws {
        let small = try jpeg("small.jpg", CGSize(width: 900, height: 600))
        let decoded = await Thumbnails.large(for: small, box: .init(width: 2704, height: 1603))
        XCTAssertEqual(try longEdge(decoded), 900)
        let turned = try jpeg("turned.jpg", CGSize(width: 3000, height: 2000), orientation: 6)
        XCTAssertEqual(Thumbnails.loupeEdge(turned, box: .init(width: 2704, height: 1603)), 1603, "shown as a portrait")
    }
}
