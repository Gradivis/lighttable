//
//  LensBlurBrushTests.swift
//  LightTableTests
//
//  LB2, headless on the linked-in engine: Lens Blur's refine brushes and focus shapes from the caller's side. The photo
//  is the PUBLIC pixls sample `5G4A9394.CR2` (a hair dryer on a bathroom wall), copied into this run's own temporary
//  folder. Nothing is deleted, nothing of his is read, and no screen is driven.
//

import AppKit
import CoreGraphics
import Foundation
import LightTableKit
import XCTest

@MainActor
final class LensBlurBrushTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private static let sample = URL(fileURLWithPath: TestSamples.folder + "/0-lrtest/pixls/5G4A9394.CR2")
    private static let size = (width: 960, height: 640)

    override func setUpWithError() throws {
        try XCTSkipUnless(fm.fileExists(atPath: Self.sample.path), "the public pixls sample is not on this Mac")
        folder = fm.testTemporaryDirectory.appending(path: "LightTableLB2/\(UUID().uuidString)", directoryHint: .isDirectory)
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

    private func set(_ id: String, _ value: Double, _ session: EditSession) throws {
        let control = try XCTUnwrap(session.catalogue[id])
        session.edit { $0.set(control, to: value) }
    }

    /// Amount 100 and a sharp cut at the focus's edge (Transition 0), so regions are either in focus or blurred.
    private func strongBlur(_ session: EditSession) throws {
        try set(LensBlurSubject.amountID, 100, session)
        try set("lensBlur.transition", 0, session)
    }

    private func settings(_ text: String?) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text).utf8)) as? [String: Any])
    }

    private func lensBlur(_ text: String?) throws -> [String: Any] { try settings(text)["lens_blur"] as? [String: Any] ?? [:] }

    private func strokes(_ text: String?, _ key: String) throws -> Int { (try lensBlur(text)[key] as? [Any])?.count ?? 0 }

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

    private static func line(x: Double, from y0: Double, to y1: Double) -> [CGPoint] {
        stride(from: y0, through: y1, by: 0.05).map { CGPoint(x: x, y: $0) }
    }

    // MARK: The brushes on the picture

    /// Round keeps the middle in focus and blurs the left edge. A Focus stroke down the left edge makes it sharp again; a
    /// Blur stroke through the middle blurs it inside the focus area. The painted regions are measured well inside the
    /// strokes, and the region beside each stroke keeps what it had.
    func testAFocusStrokeKeepsItsRegionSharpAndABlurStrokeBlursInsideTheFocus() async throws {
        let engine = try engine()
        let url = try photo()
        let session = try await session(url, engine: engine)
        let photo = try await engine.open(url)
        let sharp = try await render(session, engine: engine, photo: photo, request: 1)

        try strongBlur(session)
        let shaped = try await session.setLensBlurShape(.round)
        XCTAssertTrue(shaped)
        let left = CGRect(x: 0.07, y: 0.3, width: 0.08, height: 0.4)
        let middle = CGRect(x: 0.46, y: 0.4, width: 0.08, height: 0.2)

        let focused = try await session.paintLensBlur(.focus, points: Self.line(x: 0.11, from: 0.15, to: 0.85), size: 0.1, feather: 0, flow: 100)
        XCTAssertTrue(focused)
        XCTAssertEqual(try lensBlur(session.document)["enabled"] as? Bool, true, "painting switched Lens Blur on")
        let afterFocus = try await render(session, engine: engine, photo: photo, request: 2)
        XCTAssertTrue(session.undo())
        // Switched on without the stroke, to see the left edge blurred by the shape alone.
        let on = try await session.perform("develop.merge", params: #"{"settings":{"lens_blur":{"enabled":true}}}"#)
        XCTAssertTrue(on)
        let shapeAlone = try await render(session, engine: engine, photo: photo, request: 3)
        let painted = try await session.paintLensBlur(.focus, points: Self.line(x: 0.11, from: 0.15, to: 0.85), size: 0.1, feather: 0, flow: 100)
        XCTAssertTrue(painted)
        let blurredMiddle = try await session.paintLensBlur(.blur, points: Self.line(x: 0.5, from: 0.35, to: 0.65), size: 0.08, feather: 0, flow: 100)
        XCTAssertTrue(blurredMiddle)
        let afterBlur = try await render(session, engine: engine, photo: photo, request: 4)

        let leftBlurred = Self.difference(sharp, shapeAlone, in: left)
        let leftFocused = Self.difference(sharp, afterFocus, in: left)
        let middleSharp = Self.difference(sharp, shapeAlone, in: middle)
        let middleBlurred = Self.difference(sharp, afterBlur, in: middle)
        let leftAfterBlur = Self.difference(sharp, afterBlur, in: left)
        print(String(format: "LB2 PIXELS left: shape %.2f focus stroke %.2f after blur stroke %.2f; middle: shape %.2f blur stroke %.2f",
                     leftBlurred, leftFocused, leftAfterBlur, middleSharp, middleBlurred))
        XCTAssertGreaterThan(leftBlurred, 1.5, "outside Round the left edge blurs")
        XCTAssertLessThan(leftFocused, 1.5, "the Focus stroke keeps it sharp")
        XCTAssertGreaterThan(leftBlurred, 3 * leftFocused)
        XCTAssertLessThan(leftAfterBlur, 1.5, "a Blur stroke elsewhere leaves it sharp")
        XCTAssertLessThan(middleSharp, 1.5, "inside Round the middle is sharp")
        XCTAssertGreaterThan(middleBlurred, 1.5, "the Blur stroke blurs it")
        XCTAssertGreaterThan(middleBlurred, 3 * middleSharp)
        await engine.closePhoto(photo)
    }

    // MARK: Undo and reset

    func testEachStrokeIsOneUndoStepAndSwitchingOnIsInIt() async throws {
        let session = try await session(try photo(), engine: try engine())
        try set(LensBlurSubject.amountID, 0, session)
        let before = session.document
        XCTAssertNotEqual(try lensBlur(before)["enabled"] as? Bool, true, "Lens Blur starts off")

        let first = try await session.paintLensBlur(.focus, points: [CGPoint(x: 0.2, y: 0.3), CGPoint(x: 0.3, y: 0.3)], size: 0.05, feather: 50, flow: 100)
        XCTAssertTrue(first)
        let once = session.document
        let blur = try lensBlur(once)
        XCTAssertEqual(blur["enabled"] as? Bool, true)
        XCTAssertEqual((blur["amount"] as? NSNumber)?.doubleValue, LensBlurBrush.switchOnAmount, "an Amount to see it by")
        XCTAssertEqual(try strokes(once, "focus_strokes"), 1)

        let second = try await session.paintLensBlur(.blur, points: [CGPoint(x: 0.6, y: 0.6)], size: 0.05, feather: 50, flow: 100)
        XCTAssertTrue(second)
        XCTAssertEqual(try strokes(session.document, "blur_strokes"), 1)
        XCTAssertEqual(try strokes(session.document, "focus_strokes"), 1)

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, once, "one step back: only the Blur stroke goes")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before, "one more: the Focus stroke and the switch-on go together")
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.document, once)
    }

    func testResetBrushesClearsTheStrokesOnlyAsOneStep() async throws {
        let session = try await session(try photo(), engine: try engine())
        try strongBlur(session)
        _ = try await session.setLensBlurShape(.tall)
        _ = try await session.paintLensBlur(.focus, points: [CGPoint(x: 0.2, y: 0.3)], size: 0.05, feather: 50, flow: 100)
        _ = try await session.paintLensBlur(.blur, points: [CGPoint(x: 0.5, y: 0.5)], size: 0.05, feather: 50, flow: 100)
        let painted = session.document
        XCTAssertEqual(LensBlurBrush.strokeCount(painted), 2)

        let reset = try await session.resetLensBlurBrushes()
        XCTAssertTrue(reset)
        XCTAssertEqual(LensBlurBrush.strokeCount(session.document), 0)
        var was = try settings(painted), now = try settings(session.document)
        var wasBlur = try lensBlur(painted)
        wasBlur["focus_strokes"] = nil
        wasBlur["blur_strokes"] = nil
        was["lens_blur"] = wasBlur
        now["lens_blur"] = try lensBlur(session.document)
        XCTAssertEqual(NSDictionary(dictionary: now), NSDictionary(dictionary: was), "everything else stays: shape, Amount, switch, masks")
        let again = try await session.resetLensBlurBrushes()
        XCTAssertFalse(again, "nothing to reset")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, painted, "one step back: both brushes return")
    }

    // MARK: Shape

    /// Horizontal (0.32 x 0.17) against Vertical (0.17 x 0.32): beside the middle Horizontal keeps focus and Vertical
    /// blurs; above it the other way round. Round is read back as Round.
    func testTheShapeChangesWhatIsInFocus() async throws {
        let engine = try engine()
        let url = try photo()
        let session = try await session(url, engine: engine)
        let photo = try await engine.open(url)
        let sharp = try await render(session, engine: engine, photo: photo, request: 1)
        try strongBlur(session)
        _ = try await session.perform("develop.merge", params: #"{"settings":{"lens_blur":{"enabled":true}}}"#)

        let round = try await session.setLensBlurShape(.round)
        XCTAssertTrue(round)
        XCTAssertEqual(LensBlurBrush.shape(session.document), .round)
        XCTAssertTrue(LensBlurSubject.hasFocus(session.document), "a fixed shape is in focus: Amount never looks for the subject")
        let wide = try await session.setLensBlurShape(.wide)
        XCTAssertTrue(wide)
        let widePicture = try await render(session, engine: engine, photo: photo, request: 2)
        let tall = try await session.setLensBlurShape(.tall)
        XCTAssertTrue(tall)
        let tallPicture = try await render(session, engine: engine, photo: photo, request: 3)

        // Each region sits inside one shape's feathered edge and past the other shape.
        let beside = CGRect(x: 0.26, y: 0.46, width: 0.04, height: 0.08)
        let above = CGRect(x: 0.46, y: 0.26, width: 0.08, height: 0.04)
        let (wideBeside, tallBeside) = (Self.difference(sharp, widePicture, in: beside), Self.difference(sharp, tallPicture, in: beside))
        let (wideAbove, tallAbove) = (Self.difference(sharp, widePicture, in: above), Self.difference(sharp, tallPicture, in: above))
        print(String(format: "LB2 SHAPE beside: horizontal %.2f vertical %.2f; above: horizontal %.2f vertical %.2f",
                     wideBeside, tallBeside, wideAbove, tallAbove))
        XCTAssertGreaterThan(tallBeside, 1.5 * wideBeside, "beside the middle Horizontal is sharper")
        XCTAssertGreaterThan(wideAbove, 1.5 * tallAbove, "above the middle Vertical is sharper")
        await engine.closePhoto(photo)
    }

    /// A fixed shape stands in only without a focus mask: picking one clears it, and Auto puts LB1's subject back.
    func testAFixedShapeSetsTheSubjectAsideAndAutoBringsItBack() async throws {
        let session = try await session(try photo(), engine: try engine())
        let matte = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        matte.setFillColor(gray: 1, alpha: 1)
        matte.fill(CGRect(x: 16, y: 16, width: 32, height: 32))
        let focused = try await session.focusLensBlur(on: matte.makeImage()!)
        XCTAssertTrue(focused)
        let subject = try XCTUnwrap(try lensBlur(session.document)["focus_mask"] as? NSNumber)
        XCTAssertEqual(LensBlurBrush.shape(session.document), .auto, "the subject mask is Auto")

        let vertical = try await session.setLensBlurShape(.tall)
        XCTAssertTrue(vertical)
        XCTAssertNil(try lensBlur(session.document)["focus_mask"], "no focus mask while a shape is in focus")
        XCTAssertEqual(LensBlurBrush.shape(session.document), .tall)
        XCTAssertEqual((try settings(session.document)["masks"] as? [Any])?.count, 1, "the subject mask is kept")

        let auto = try await session.setLensBlurShape(.auto)
        XCTAssertTrue(auto)
        XCTAssertEqual(try lensBlur(session.document)["focus_mask"] as? NSNumber, subject)
        XCTAssertNil(try lensBlur(session.document)["shape"], "Auto is the engine's default, left out")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(LensBlurBrush.shape(session.document), .tall, "each pick is one undo step")
    }

    // MARK: The tool

    func testTheToolChoosesOneBrushAtATimeAndEscPutsItDown() {
        let tool = LensBlurBrushTool()
        XCTAssertFalse(tool.isPainting)
        tool.choose(.focus)
        XCTAssertEqual(tool.mode, .focus)
        tool.choose(.blur)
        XCTAssertEqual(tool.mode, .blur)
        tool.begin(at: CGPoint(x: 0.5, y: 0.5), picture: CGSize(width: 3, height: 2))
        XCTAssertNotNil(tool.stroke)
        XCTAssertTrue(tool.escape(), "Esc drops the stroke first")
        XCTAssertNil(tool.stroke)
        XCTAssertEqual(tool.mode, .blur)
        XCTAssertTrue(tool.escape(), "then puts the brush down")
        XCTAssertFalse(tool.isPainting)
        XCTAssertFalse(tool.escape())
        tool.choose(.focus)
        tool.choose(.focus)
        XCTAssertNil(tool.mode, "the chosen brush's button puts it down")
    }

    func testTheWordsAreFixedPlainAndFreeOfEmDashes() {
        for words in LensBlurBrushWords.all { XCTAssertFalse(words.contains("\u{2014}"), words) }
    }

    // MARK: Bokeh (LB5)

    func testEveryBokehIconIsASystemSymbol() {
        XCTAssertEqual(LensBlurBokeh.allCases.map(\.words), ["Circle", "Bubble", "5-Blade", "Ring", "Cat Eye"], "Lightroom's names and order")
        for shape in LensBlurBokeh.allCases { XCTAssertNotNil(NSImage(systemSymbolName: shape.symbol, accessibilityDescription: nil), shape.symbol) }
    }

    /// Each pick is one `develop.merge` and one undo step, every shape reads back as itself, picking the shape already
    /// there does nothing, and Circle is left out of the document.
    func testTheBokehPickerWritesEachShapeAsOneUndoStep() async throws {
        let session = try await session(try photo(), engine: try engine())
        XCTAssertEqual(LensBlurBrush.bokeh(session.document), .circle)
        XCTAssertNil(try lensBlur(session.document)["bokeh"], "an untouched photo has no bokeh in its document")
        let unchanged = try await session.setLensBlurBokeh(.circle)
        XCTAssertFalse(unchanged)

        for shape in LensBlurBokeh.allCases.dropFirst() {
            let picked = try await session.setLensBlurBokeh(shape)
            XCTAssertTrue(picked, shape.words)
            XCTAssertEqual(LensBlurBrush.bokeh(session.document), shape)
            XCTAssertEqual(try lensBlur(session.document)["bokeh"] as? String, shape.rawValue)
            let again = try await session.setLensBlurBokeh(shape)
            XCTAssertFalse(again, "the same shape again is no step")
        }
        XCTAssertTrue(session.undo())
        XCTAssertEqual(LensBlurBrush.bokeh(session.document), .ring, "one undo step back")
        XCTAssertTrue(session.redo())
        XCTAssertEqual(LensBlurBrush.bokeh(session.document), .catEye)
        let circle = try await session.setLensBlurBokeh(.circle)
        XCTAssertTrue(circle)
        XCTAssertNil(try lensBlur(session.document)["bokeh"], "Circle is the engine's default, left out")
    }

    /// Circle round trip through the sidecar: Bubble is saved, and back at Circle the sidecar holds no bokeh and the
    /// photo's Lens Blur reads as it did before.
    func testCircleLeavesTheSidecarWithoutBokeh() async throws {
        let url = try photo()
        let engine = try engine()
        let session = try await session(url, engine: engine)
        let on = try await session.perform("develop.merge", params: #"{"settings":{"lens_blur":{"enabled":true,"amount":40}}}"#)
        XCTAssertTrue(on)
        let flushedBefore = await session.flush()
        XCTAssertTrue(flushedBefore)
        let before = try lensBlur(session.document)
        let sidecar = try XCTUnwrap(try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first { $0.pathExtension.lowercased() == "xmp" })
        XCTAssertFalse(try String(contentsOf: sidecar, encoding: .utf8).contains("bokeh"))

        _ = try await session.setLensBlurBokeh(.bubble)
        let flushedBubble = await session.flush()
        XCTAssertTrue(flushedBubble)
        XCTAssertTrue(try String(contentsOf: sidecar, encoding: .utf8).contains("bokeh"), "Bubble is saved")

        _ = try await session.setLensBlurBokeh(.circle)
        let flushedCircle = await session.flush()
        XCTAssertTrue(flushedCircle)
        XCTAssertFalse(try String(contentsOf: sidecar, encoding: .utf8).contains("bokeh"), "back at Circle the sidecar has no bokeh")
        let reopened = try await self.session(url, engine: engine)
        XCTAssertEqual(try lensBlur(reopened.document) as NSDictionary, before as NSDictionary, "Lens Blur reads as it did")
    }

    /// Through the C ABI: with Round in focus, a shaped bokeh changes the blurred background against Circle while the
    /// focus area in the middle stays as it was.
    func testABokehShapeChangesTheBackgroundButNotTheFocus() async throws {
        let engine = try engine()
        let url = try photo()
        let session = try await session(url, engine: engine)
        let photo = try await engine.open(url)
        try strongBlur(session)
        _ = try await session.perform("develop.merge", params: #"{"settings":{"lens_blur":{"enabled":true,"boost":100}}}"#)
        _ = try await session.setLensBlurShape(.round)
        let circle = try await render(session, engine: engine, photo: photo, request: 1)

        let focus = CGRect(x: 0.46, y: 0.46, width: 0.08, height: 0.08)
        let background = CGRect(x: 0.02, y: 0.05, width: 0.2, height: 0.9)
        for (i, shape) in [LensBlurBokeh.blades5, .ring, .catEye].enumerated() {
            let picked = try await session.setLensBlurBokeh(shape)
            XCTAssertTrue(picked)
            let shaped = try await render(session, engine: engine, photo: photo, request: UInt64(2 + i))
            let (inFocus, behind) = (Self.difference(circle, shaped, in: focus), Self.difference(circle, shaped, in: background))
            print(String(format: "LB5 BOKEH %@: focus %.3f background %.3f", shape.words, inFocus, behind))
            XCTAssertGreaterThan(behind, 0.3, "\(shape.words) changes the blurred background")
            XCTAssertLessThan(inFocus, 0.05, "\(shape.words) leaves the focus area as it was")
        }
        await engine.closePhoto(photo)
    }
}
