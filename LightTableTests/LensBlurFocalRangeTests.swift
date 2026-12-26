//
//  LensBlurFocalRangeTests.swift
//  LightTableTests
//
//  LB4: Lens Blur's focal range. The pure part (the map read back, a click and a box through crop and orientation, the
//  slider's writes, the subject's depths) on maps drawn in code; then, headless on the linked-in engine, the PUBLIC pixls
//  sample `5G4A9394.CR2` copied into this run's own temporary folder: Depth on, a click near then far, each one undo
//  step, and the render follows. Nothing of his is read, nothing is downloaded, no screen is driven.
//

import CoreGraphics
import Foundation
import LightTableKit
import PhotoSense
import XCTest

@MainActor
final class LensBlurFocalRangeTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private static let sample = URL(fileURLWithPath: TestSamples.folder + "/0-lrtest/pixls/5G4A9394.CR2")
    private static let size = (width: 960, height: 640)

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableLB4/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// 512 x 341 (the sample's aspect): the top half near (255), the bottom half far (0).
    private static let halves: DepthMap = {
        let (w, h) = (512, 341)
        return DepthMap(width: w, height: h, bytes: (0 ..< w * h).map { $0 / w < h / 2 ? 255 : 0 })
    }()

    private static func json(_ object: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    /// A settings document holding `map` as the engine stores it, plus `extra` top-level keys and `lensBlur` fields.
    private static func document(_ map: DepthMap = halves, extra: [String: Any] = [:], lensBlur: [String: Any] = [:]) -> String {
        let params = try! JSONSerialization.jsonObject(with: Data(LensBlurDepth.setDepthParams(map)!.utf8)) as! [String: Any]
        var blur = lensBlur
        blur["depth_map"] = params["map"]
        var settings = extra
        settings["lens_blur"] = blur
        return json(settings)
    }

    private func merged(_ params: String?) throws -> [String: Any] {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(params).utf8)) as? [String: Any])
        return try XCTUnwrap(object["settings"] as? [String: Any])
    }

    private func lensBlur(_ params: String?) throws -> [String: Any] { try XCTUnwrap(try merged(params)["lens_blur"] as? [String: Any]) }

    // MARK: The map

    func testTheStoredMapReadsBackAndSamplesAsTheEngine() throws {
        let grid = try XCTUnwrap(LensBlurDepthGrid(document: Self.document()))
        XCTAssertEqual(grid.width, 512)
        XCTAssertEqual(grid.height, 341)
        XCTAssertEqual(grid.bytes, Self.halves.bytes)
        XCTAssertEqual(grid.value(at: CGPoint(x: 0.5, y: 0.1)), 1, accuracy: 1e-9)
        XCTAssertEqual(grid.value(at: CGPoint(x: 0.5, y: 0.9)), 0, accuracy: 1e-9)
        XCTAssertEqual(grid.value(at: CGPoint(x: -3, y: 9)), 0, accuracy: 1e-9, "outside: the nearest edge")
        XCTAssertNil(LensBlurDepthGrid(document: #"{"lens_blur":{}}"#))
        XCTAssertNil(LensBlurDepthGrid(document: #"{"lens_blur":{"depth_map":{"width":4,"height":4,"data":"AAAA"}}}"#), "damaged")
    }

    // MARK: Through crop and orientation

    /// Rotate90 (oriented 200 x 100 from a 100 x 200 source), cropped to the right half, drawn at 10,20 100 x 100.
    func testAClickMapsThroughCropAndOrientation() throws {
        let rotated = Self.json(["orientation": "Rotate90", "crop": ["geometry": ["rect": ["x0": 0.5, "y0": 0, "x1": 1, "y1": 1]]]])
        let frame = try XCTUnwrap(LensBlurDepthFrame(document: rotated, oriented: CGSize(width: 200, height: 100),
                                                     in: CGRect(x: 10, y: 20, width: 100, height: 100)))
        XCTAssertEqual(frame.geometry.oriented, CGSize(width: 200, height: 100), "the map's size is the oriented one")
        let point = frame.screen(fromMask: CGPoint(x: 0.6, y: 0.25))
        XCTAssertEqual(point.x, 30, accuracy: 1e-9)
        XCTAssertEqual(point.y, 45, accuracy: 1e-9)
        let back = frame.mask(fromScreen: CGPoint(x: 30, y: 45))
        XCTAssertEqual(back.x, 0.6, accuracy: 1e-9)
        XCTAssertEqual(back.y, 0.25, accuracy: 1e-9)

        let flipped = Self.json(["orientation": "Rotate90", "crop": ["flip_h": true, "geometry": ["rect": ["x0": 0.5, "y0": 0, "x1": 1, "y1": 1]]]])
        let mirror = try XCTUnwrap(LensBlurDepthFrame(document: flipped, oriented: CGSize(width: 200, height: 100),
                                                      in: CGRect(x: 10, y: 20, width: 100, height: 100)))
        XCTAssertEqual(mirror.screen(fromMask: CGPoint(x: 0.6, y: 0.25)).x, 90, accuracy: 1e-9, "the crop's flip mirrors it")

        let turned = Self.json(["orientation": "Transverse", "crop": ["geometry": ["angle": 7.5, "rect": ["x0": 0.1, "y0": 0.2, "x1": 0.8, "y1": 0.9]]]])
        let straightened = try XCTUnwrap(LensBlurDepthFrame(document: turned, oriented: CGSize(width: 341, height: 512),
                                                            in: CGRect(x: -40, y: 5, width: 300, height: 450)))
        for mask in [CGPoint(x: 0.3, y: 0.4), CGPoint(x: 0.75, y: 0.66)] {
            let round = straightened.mask(fromScreen: straightened.screen(fromMask: mask))
            XCTAssertEqual(round.x, mask.x, accuracy: 1e-9)
            XCTAssertEqual(round.y, mask.y, accuracy: 1e-9)
            let affine = mask.applying(straightened.maskToScreen), direct = straightened.screen(fromMask: mask)
            XCTAssertEqual(affine.x, direct.x, accuracy: 1e-6, "the overlay's affine draw agrees with the point mapping")
            XCTAssertEqual(affine.y, direct.y, accuracy: 1e-6)
        }
    }

    func testAClickFocusesAtTheDepthThereKeepingTheRange() throws {
        let grid = try XCTUnwrap(LensBlurDepthGrid(document: Self.document()))
        let fresh = try lensBlur(LensBlurFocalRange.clickParams(at: CGPoint(x: 0.5, y: 0.1), grid: grid, document: Self.document()))
        XCTAssertEqual(fresh["focal_distance"] as? Double, 100)
        XCTAssertEqual(fresh["focal_range"] as? Double, LensBlurFocalRange.defaultRange, "no range yet: the engine's default")
        XCTAssertEqual(fresh["depth"] as? Bool, true)
        XCTAssertEqual(fresh["enabled"] as? Bool, true)
        XCTAssertEqual(fresh["amount"] as? Double, LensBlurFocalRange.switchOnAmount, "switched on with an Amount")
        let set = Self.document(lensBlur: ["amount": 30, "focal_range": 24])
        let kept = try lensBlur(LensBlurFocalRange.clickParams(at: CGPoint(x: 0.5, y: 0.9), grid: grid, document: set))
        XCTAssertEqual(kept["focal_distance"] as? Double, 0)
        XCTAssertEqual(kept["focal_range"] as? Double, 24)
        XCTAssertNil(kept["amount"], "an Amount already set stays")
        XCTAssertNil(kept["depth_map"], "the map is never sent back")
    }

    /// A box is taken on screen: through a crop to the top half, a box over the whole picture holds only near depths.
    func testABoxSpansTheDepthsInsideItThroughTheCrop() throws {
        let grid = try XCTUnwrap(LensBlurDepthGrid(document: Self.document()))
        let whole = try XCTUnwrap(LensBlurDepthFrame(document: "{}", oriented: CGSize(width: 512, height: 341), in: CGRect(x: 0, y: 0, width: 512, height: 341)))
        XCTAssertEqual(LensBlurFocalRange.boxSpan(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 500, y: 100), frame: whole, grid: grid), 100...100)
        XCTAssertEqual(LensBlurFocalRange.boxSpan(from: CGPoint(x: 500, y: 330), to: CGPoint(x: 10, y: 250), frame: whole, grid: grid), 0...0,
                       "dragged either way")
        XCTAssertEqual(LensBlurFocalRange.boxSpan(from: CGPoint(x: 10, y: 100), to: CGPoint(x: 500, y: 250), frame: whole, grid: grid), 0...100)
        let topHalf = Self.json(["crop": ["geometry": ["rect": ["x0": 0, "y0": 0, "x1": 1, "y1": 0.45]]]])
        let cropped = try XCTUnwrap(LensBlurDepthFrame(document: topHalf, oriented: CGSize(width: 512, height: 341), in: CGRect(x: 0, y: 0, width: 400, height: 120)))
        XCTAssertEqual(LensBlurFocalRange.boxSpan(from: .zero, to: CGPoint(x: 400, y: 120), frame: cropped, grid: grid), 100...100)
        XCTAssertNil(LensBlurFocalRange.boxSpan(from: CGPoint(x: 900, y: 900), to: CGPoint(x: 950, y: 950), frame: cropped, grid: grid), "off the picture")
    }

    func testTheSliderWritesItsEndsAsDistanceAndRange() throws {
        let off = Self.document(extra: ["disabled_sections": ["lensBlur", "detail"]], lensBlur: ["amount": 40])
        let settings = try merged(LensBlurFocalRange.rangeParams(20...60, document: off))
        let blur = try XCTUnwrap(settings["lens_blur"] as? [String: Any])
        XCTAssertEqual(blur["focal_distance"] as? Double, 40)
        XCTAssertEqual(blur["focal_range"] as? Double, 40)
        XCTAssertEqual(blur["depth"] as? Bool, true)
        XCTAssertEqual(settings["disabled_sections"] as? [String], ["detail"], "the section's eye opens, nothing else changes")
        XCTAssertEqual(LensBlurFocalRange.span(Self.document(lensBlur: ["focal_distance": 40, "focal_range": 40])), 20...60)
        XCTAssertEqual(LensBlurFocalRange.span(Self.document(lensBlur: ["focal_distance": 95, "focal_range": 30])), 80...100, "shown within 0...100")
        XCTAssertEqual(try lensBlur(LensBlurFocalRange.rangeParams(-10...130, document: off))["focal_range"] as? Double, 100)
    }

    // MARK: The subject's depth

    /// A matte white over the top third: its `SegMask`, as LB1 stores it.
    private static func topThirdSeg() -> [String: Any] {
        let (w, h) = (300, 200)
        let bytes = (0 ..< w * h).map { $0 / w < h / 3 ? UInt8(255) : 0 }
        let matte = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return LensBlurSubject.segMask(matte)!
    }

    func testTheSubjectButtonSpansTheSubjectsDepths() throws {
        let grid = try XCTUnwrap(LensBlurDepthGrid(document: Self.document()))
        let seg = Self.topThirdSeg()
        XCTAssertEqual(LensBlurFocalRange.subjectSpan(seg, grid: grid), 100...100, "the subject is in the near half")
        let withSubject = try XCTUnwrap(LensBlurSubject.mergeParams(document: Self.document(), seg: seg))
        let settingsWithSubject = try merged(withSubject)
        XCTAssertNotNil(LensBlurFocalRange.storedSubject(Self.json(settingsWithSubject)), "read back from LB1's mask")
        let first = try lensBlur(LensBlurFocalRange.depthOnParams(document: Self.document(), grid: grid, subject: seg))
        XCTAssertEqual(first["focal_distance"] as? Double, 100, "Depth the first time: the subject's depths")
        XCTAssertEqual(first["focal_range"] as? Double, 0)
        let again = try lensBlur(LensBlurFocalRange.depthOnParams(document: Self.document(lensBlur: ["focal_distance": 30, "focal_range": 20]),
                                                                  grid: grid, subject: seg))
        XCTAssertEqual(again["focal_distance"] as? Double, 30, "Depth again: the range set before")
        XCTAssertEqual(again["focal_range"] as? Double, 20)
        let joined = try lensBlur(LensBlurSubject.mergeParams(document: Self.document(), seg: seg, lensBlur: ["depth": true]))
        XCTAssertEqual(joined["depth"] as? Bool, true, "found with Vision: mask and range in one merge")
        XCTAssertNotNil(joined["focus_mask"])
    }

    func testVisualizeDepthRampsBlueFarToOrangeNear() throws {
        let far = LensBlurFocalRange.colour(0), near = LensBlurFocalRange.colour(1)
        XCTAssertGreaterThan(far.b, far.r)
        XCTAssertGreaterThan(near.r, near.b)
        let picture = try XCTUnwrap(LensBlurFocalRange.picture(try XCTUnwrap(LensBlurDepthGrid(document: Self.document()))))
        XCTAssertEqual(picture.width, 512)
        XCTAssertEqual(picture.height, 341)
        XCTAssertEqual(LensBlurFocalRange.subjectParams(document: nil), #"{"label":"Lens Blur Focus","settings":{"lens_blur":{"depth":false}}}"#,
                       "Subject: only depth off, nothing view-only is ever written")
    }

    func testTheWordsAreFixedPlainAndFreeOfEmDashes() {
        for words in LensBlurFocalRangeWords.all { XCTAssertFalse(words.contains("\u{2014}"), words) }
    }

    // MARK: Through the C ABI

    private func photo() throws -> URL {
        try XCTSkipUnless(fm.fileExists(atPath: Self.sample.path), "the public pixls sample is not on this Mac")
        let copy = folder.appending(path: "5G4A9394.CR2")
        if !fm.fileExists(atPath: copy.path) { try fm.copyItem(at: Self.sample, to: copy) }
        return copy
    }

    private func render(_ session: EditSession, engine: EmbeddedRenderEngine, photo: PhotoID, request: UInt64) async throws -> RenderedImage {
        try await engine.setEdits(session.renderArguments, of: photo)
        return try await engine.render(RenderRequest(photo: photo, width: Self.size.width, height: Self.size.height, requestID: request),
                                       priority: .editor)
    }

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

    private func value(_ document: String?, _ path: String) throws -> Any? {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(document).utf8)) as? NSDictionary)
        return object.value(forKeyPath: path)
    }

    /// Depth on, then a click on the near half, then on the far half: each one undo step, and the render keeps the
    /// clicked half sharp while the other blurs.
    func testAClickNearThenFarFocusesTheRenderAndEachIsOneUndoStep() async throws {
        let url = try photo()
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(url, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        let stored = try await session.storeLensBlur(matte: nil, depth: Self.halves)
        XCTAssertTrue(stored)
        let photo = try await engine.open(url)
        let sharp = try await render(session, engine: engine, photo: photo, request: 1)

        let withMap = session.document
        let on = try await session.useLensBlurDepth(true)
        XCTAssertTrue(on)
        XCTAssertTrue(LensBlurFocalRange.usesDepth(session.document))
        let amount = try await session.perform("develop.merge", params: #"{"settings":{"lens_blur":{"amount":100}}}"#)
        XCTAssertTrue(amount)
        let afterOn = session.document

        let near = try await session.focusLensBlurDepth(at: CGPoint(x: 0.5, y: 0.2))
        XCTAssertTrue(near)
        XCTAssertEqual(try value(session.document, "lens_blur.focal_distance") as? Double, 100)
        let focusedNear = try await render(session, engine: engine, photo: photo, request: 2)
        let afterNear = session.document
        let far = try await session.focusLensBlurDepth(at: CGPoint(x: 0.5, y: 0.8))
        XCTAssertTrue(far)
        XCTAssertEqual(try value(session.document, "lens_blur.focal_distance") as? Double, 0)
        let focusedFar = try await render(session, engine: engine, photo: photo, request: 3)

        let top = CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.3), bottom = CGRect(x: 0.05, y: 0.65, width: 0.9, height: 0.3)
        let nearTop = Self.difference(sharp, focusedNear, in: top), nearBottom = Self.difference(sharp, focusedNear, in: bottom)
        let farTop = Self.difference(sharp, focusedFar, in: top), farBottom = Self.difference(sharp, focusedFar, in: bottom)
        print(String(format: "LB4 PIXELS click near: top %.2f bottom %.2f; click far: top %.2f bottom %.2f", nearTop, nearBottom, farTop, farBottom))
        XCTAssertGreaterThan(nearBottom, 3 * nearTop, "clicked near, the far half blurs")
        XCTAssertGreaterThan(farTop, 3 * farBottom, "clicked far, the near half blurs")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, afterNear, "one step back: the near click")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, afterOn, "one more: before the clicks")
        XCTAssertTrue(session.undo())
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, withMap, "Depth on was one step too")

        let back = try await session.useLensBlurDepth(true)
        XCTAssertTrue(back)
        let subject = try await session.useLensBlurDepth(false)
        XCTAssertTrue(subject)
        XCTAssertFalse(LensBlurFocalRange.usesDepth(session.document))
        XCTAssertTrue(LensBlurDepth.hasMap(session.document), "Subject keeps the map")
        await engine.closePhoto(photo)
    }
}
