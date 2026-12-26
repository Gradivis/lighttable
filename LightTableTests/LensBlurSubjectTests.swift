//
//  LensBlurSubjectTests.swift
//  LightTableTests
//
//  LB1, headless on the linked-in engine: Lens Blur's subject from its caller's side. The photo is the PUBLIC pixls
//  sample `5G4A9394.CR2` (a hair dryer on a bathroom wall), copied into this run's own temporary folder; mattes are
//  drawn in code. Nothing is deleted, nothing of his is read, and no screen is driven.
//

import CoreGraphics
import Foundation
import LightTableKit
import XCTest

@MainActor
final class LensBlurSubjectTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private static let sample = URL(fileURLWithPath: TestSamples.folder + "/0-lrtest/pixls/5G4A9394.CR2")
    private static let size = (width: 960, height: 640)

    override func setUpWithError() throws {
        try XCTSkipUnless(fm.fileExists(atPath: Self.sample.path), "the public pixls sample is not on this Mac")
        folder = fm.testTemporaryDirectory.appending(path: "LightTableLB1/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Helpers

    private func photo() throws -> URL {
        let copy = folder.appending(path: "5G4A9394.CR2")
        if !fm.fileExists(atPath: copy.path) { try fm.copyItem(at: Self.sample, to: copy) }
        return copy
    }

    private func engine() throws -> EmbeddedRenderEngine {
        try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
    }

    private func session(_ original: URL, engine: EmbeddedRenderEngine) async throws -> EditSession {
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(original, catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    private func setAmount(_ value: Double, _ session: EditSession) throws {
        let control = try XCTUnwrap(session.catalogue[LensBlurSubject.amountID])
        session.edit { $0.set(control, to: value) }
    }

    /// A grey matte, white inside `rect` (normalized, from the top left), black elsewhere.
    private static func matte(_ rect: CGRect, width: Int = 1200, height: Int = 800) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 1, alpha: 1)
        let (w, h) = (Double(width), Double(height))
        context.fill(CGRect(x: rect.minX * w, y: (1 - rect.maxY) * h, width: rect.width * w, height: rect.height * h))
        return context.makeImage()!
    }

    private func settings(_ text: String?) throws -> NSDictionary {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text).utf8)) as? NSDictionary)
    }

    private func masks(_ text: String?) throws -> [NSDictionary] { try settings(text)["masks"] as? [NSDictionary] ?? [] }

    private func focus(_ text: String?) throws -> Int? { (try settings(text).value(forKeyPath: "lens_blur.focus_mask") as? NSNumber)?.intValue }

    private func render(_ session: EditSession, engine: EmbeddedRenderEngine, photo: PhotoID, request: UInt64) async throws -> RenderedImage {
        try await engine.setEdits(session.renderArguments, of: photo)
        let image = try await engine.render(RenderRequest(photo: photo, width: Self.size.width, height: Self.size.height, requestID: request),
                                            priority: .editor)
        XCTAssertEqual([image.width, image.height], [Self.size.width, Self.size.height])
        return image
    }

    /// Mean absolute difference (0...255) between two renders over `rect` (normalized, from the top left).
    private static func difference(_ a: RenderedImage, _ b: RenderedImage, in rect: CGRect) -> Double {
        let x0 = Int(rect.minX * Double(a.width)), x1 = Int(rect.maxX * Double(a.width))
        let y0 = Int(rect.minY * Double(a.height)), y1 = Int(rect.maxY * Double(a.height))
        var sum = 0.0
        for y in y0..<y1 { for x in x0..<x1 {
            let i = y * a.stride + x * 4
            for c in 0..<3 { sum += abs(Double(a.rgba[i + c]) - Double(b.rgba[i + c])) }
        } }
        return sum / Double(3 * (x1 - x0) * (y1 - y0))
    }

    // MARK: The engine reads the matte

    /// The dryer (upper middle) is in the matte; the coiled cord below it, the dispenser to its left and the mirror to its
    /// right are not. In focus: the dryer stays as it was. Out of focus: the rest blurs. Regions sit well inside or outside
    /// the matte, past Transition's ramp, and above and below it as well as beside it, so a flipped axis fails.
    func testTheEngineKeepsTheMatteInFocusAndBlursTheRest() async throws {
        let engine = try engine()
        let url = try photo()
        let session = try await session(url, engine: engine)
        let photo = try await engine.open(url)
        let sharp = try await render(session, engine: engine, photo: photo, request: 1)

        try setAmount(100, session)
        let amountOnly = try await render(session, engine: engine, photo: photo, request: 2)
        let focused = try await session.focusLensBlur(on: Self.matte(CGRect(x: 0.42, y: 0.04, width: 0.22, height: 0.52)))
        XCTAssertTrue(focused)
        XCTAssertTrue(LensBlurSubject.hasFocus(session.document))
        let blurred = try await render(session, engine: engine, photo: photo, request: 3)

        let inside = Self.difference(sharp, blurred, in: CGRect(x: 0.46, y: 0.1, width: 0.14, height: 0.4))
        let below = Self.difference(sharp, blurred, in: CGRect(x: 0.44, y: 0.74, width: 0.18, height: 0.2))
        let left = Self.difference(sharp, blurred, in: CGRect(x: 0.04, y: 0.1, width: 0.24, height: 0.4))
        let right = Self.difference(sharp, blurred, in: CGRect(x: 0.8, y: 0.1, width: 0.16, height: 0.4))
        let amountAlone = Self.difference(sharp, amountOnly, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        print(String(format: "LB1 PIXELS inside %.2f below %.2f left %.2f right %.2f; Amount alone, no focus mask: %.2f",
                     inside, below, left, right, amountAlone))
        XCTAssertLessThan(inside, 1.5, "the subject stays sharp")
        for (name, out) in [("below", below), ("left", left), ("right", right)] {
            XCTAssertGreaterThan(out, 1.5, "\(name) of the subject blurs")
            XCTAssertGreaterThan(out, 3 * inside, "\(name) blurs far more than the subject")
        }
        await engine.closePhoto(photo)
    }

    // MARK: Masks, re-runs and undo

    func testExistingMasksAreKeptIdsStayUniqueARerunReplacesOnlyItsOwnAndEachIsOneUndoStep() async throws {
        let session = try await session(try photo(), engine: try engine())
        let mine = #"{"settings":{"masks":[{"id":5,"name":"Mine","components":[{"shape":{"kind":"radial","center":{"x":0.3,"y":0.3},"rx":0.1,"ry":0.1,"angle":0,"feather":50,"invert":false}}],"adjust":{"exposure":0.5}}]}}"#
        let added = try await session.perform("develop.merge", params: mine)
        XCTAssertTrue(added)
        try setAmount(60, session)
        XCTAssertFalse(LensBlurSubject.hasFocus(session.document), "nothing in focus yet")
        let before = session.document
        let theirs = try XCTUnwrap(try masks(before).first)

        let first = try await session.focusLensBlur(on: Self.matte(CGRect(x: 0.4, y: 0.1, width: 0.2, height: 0.5)))
        XCTAssertTrue(first)
        let once = session.document
        var list = try masks(once)
        XCTAssertEqual(list.compactMap { ($0["id"] as? NSNumber)?.intValue }, [5, 6], "added after the rest, id = highest + 1")
        XCTAssertEqual(list[0], theirs, "the other mask is untouched")
        XCTAssertEqual(list[1]["name"] as? String, LensBlurSubject.maskName)
        XCTAssertEqual(try focus(once), 6)
        XCTAssertEqual(try settings(once).value(forKeyPath: "lens_blur.enabled") as? Bool, true)
        XCTAssertEqual(list[1].value(forKeyPath: "adjust.exposure") as? Double ?? 0, 0, "no adjustments of its own")
        let firstSeg = list[1].value(forKeyPath: "components.shape.seg.data") as? [String]

        let second = try await session.focusLensBlur(on: Self.matte(CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.3)))
        XCTAssertTrue(second)
        let twice = session.document
        list = try masks(twice)
        XCTAssertEqual(list.compactMap { ($0["id"] as? NSNumber)?.intValue }, [5, 6], "replaced in place, not added")
        XCTAssertEqual(list[0], theirs)
        XCTAssertNotEqual(list[1].value(forKeyPath: "components.shape.seg.data") as? [String], firstSeg, "the new selection")
        XCTAssertEqual(try focus(twice), 6)

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, once, "one step back: the first subject")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before, "one more: no subject mask at all")
    }

    func testTheSubjectButtonFindsTheDryerWithVision() async throws {
        let session = try await session(try photo(), engine: try engine())
        try setAmount(50, session)
        let found = try await session.findLensBlurSubject()
        XCTAssertTrue(found, "Vision finds a subject in the sample")
        XCTAssertFalse(session.lensBlurSubjectMissing)
        let list = try masks(session.document)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?["name"] as? String, LensBlurSubject.maskName)
        XCTAssertEqual(try focus(session.document), (list.first?["id"] as? NSNumber)?.intValue)
    }

    // MARK: Encoding

    func testTheStoredGridIsTheMatteAsLogitsRowsTopFirst() throws {
        let seg = try XCTUnwrap(LensBlurSubject.segMask(Self.matte(CGRect(x: 0, y: 0, width: 1, height: 0.5), width: 2000, height: 1000)))
        let side = try XCTUnwrap(seg["side"] as? Int)
        XCTAssertEqual(side, 1024, "the long edge, at most 1024")
        let deflated = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(seg["data"] as? String)))
        let grid = [UInt8](try (deflated as NSData).decompressed(using: .zlib) as Data).map { Int8(bitPattern: $0) }
        XCTAssertEqual(grid.count, side * side)
        XCTAssertEqual(grid[side * 10 + side / 2], 127, "the top half is in")
        XCTAssertEqual(grid[side * (side - 10) + side / 2], -127, "the bottom half is out")
        XCTAssertEqual(LensBlurSubject.segMask(Self.matte(.zero, width: 100, height: 80))?["side"] as? Int, 512, "at least 512")
        XCTAssertEqual(LensBlurSubject.quantized(128), 0, "half covered is a logit near 0")
    }

    func testTheWordsAreFixedPlainAndFreeOfEmDashes() {
        for words in LensBlurSubjectWords.all { XCTAssertFalse(words.contains("\u{2014}"), words) }
    }
}
