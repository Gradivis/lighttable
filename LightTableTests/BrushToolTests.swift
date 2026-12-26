//
//  BrushToolTests.swift
//  LightTableTests
//
//  Neural brush, slice 2a: the spot healing brush's model. A painted stroke is captured as normalised points (thinned,
//  capped, a press without movement a dab), the engine is chosen per stroke (Classic or Neural, the last used one is the
//  next default), and a Classic stroke is one brushed spot in the brush's mode, with a source (HEAL-UX-j).
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class BrushToolTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    /// The made-up photo is 400 x 300, so the long edge is its width.
    private let picture = CGSize(width: 400, height: 300)

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableBrushTool/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Made-up pictures and helpers

    /// 400 x 300: a gentle gradient with a dark blob of radius 6 at the photo's centre.
    private func blemish() throws -> URL {
        let (width, height) = (400, 300)
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                pixels[y * width + x] = hypot(Double(x - 200), Double(y - 150)) <= 6 ? 30 : UInt8(110 + 40 * Double(x) / 399)
            }
        }
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let url = folder.appending(path: "blemish.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func session() async throws -> EditSession {
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let opened = try await EditSession.open(try blemish(), catalogue: catalogue, environment: environment) { true }
        return try XCTUnwrap(opened)
    }

    /// XCTAssert's autoclosures can't await, so an answer is awaited first and handed over as a plain value.
    private func yes(_ value: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(value, message, file: file, line: line)
    }

    private func expect(_ result: BrushStrokeResult, _ want: BrushStrokeResult, _ message: String = "",
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(result, want, message, file: file, line: line)
    }

    /// A stroke across the photo in pixels, captured as the overlay would (one point per pixel moved).
    private func painted(from start: CGPoint, to end: CGPoint, size: Double = 0.04) -> BrushStrokeCapture {
        var capture = BrushStrokeCapture(size: size, picture: picture)
        let steps = Int(max(abs(end.x - start.x), abs(end.y - start.y)))
        for n in 0...steps {
            let t = steps == 0 ? 0 : CGFloat(n) / CGFloat(steps)
            capture.add(CGPoint(x: (start.x + (end.x - start.x) * t) / picture.width, y: (start.y + (end.y - start.y) * t) / picture.height))
        }
        return capture
    }

    /// The distance between two normalised points in long edges.
    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        let long = max(picture.width, picture.height)
        return hypot(Double((b.x - a.x) * picture.width / long), Double((b.y - a.y) * picture.height / long))
    }

    // MARK: Capture

    func testAPressWithoutMovementIsASinglePointDab() {
        var capture = BrushStrokeCapture(size: 0.04, picture: picture)
        XCTAssertTrue(capture.points.isEmpty)
        let at = CGPoint(x: 0.5, y: 0.5)
        capture.add(at)
        capture.add(at)
        capture.add(at)
        XCTAssertEqual(capture.points, [at])
        XCTAssertTrue(capture.isDab)
    }

    func testADragIsThinnedToTheSpacingAndKeepsItsFirstAndLastPoints() {
        let capture = painted(from: CGPoint(x: 100, y: 150), to: CGPoint(x: 141, y: 150))
        let spacing = 0.04 * BrushStrokeCapture.spacingFraction
        XCTAssertEqual(spacing, capture.minimumSpacing, accuracy: 1e-12)
        let points = capture.points
        XCTAssertFalse(capture.isDab)
        XCTAssertEqual(points.first, CGPoint(x: 100.0 / 400, y: 0.5))
        XCTAssertEqual(points.last, CGPoint(x: 141.0 / 400, y: 0.5))
        // 41 px at 4 px spacing: the first, ten more, and the last (1 px past the tenth).
        XCTAssertEqual(points.count, 12)
        for n in 1..<(points.count - 1) {
            XCTAssertGreaterThanOrEqual(distance(points[n - 1], points[n]), spacing - 1e-12, "point \(n)")
        }
    }

    func testADragShorterThanTheSpacingStillHasTwoPoints() {
        let capture = painted(from: CGPoint(x: 100, y: 150), to: CGPoint(x: 101, y: 150))
        XCTAssertEqual(capture.points, [CGPoint(x: 100.0 / 400, y: 0.5), CGPoint(x: 101.0 / 400, y: 0.5)])
        XCTAssertFalse(capture.isDab)
    }

    func testALongStrokeIsCappedEvenlyWithItsEndsKept() {
        var capture = BrushStrokeCapture(size: HealToolModel.sizeRange.lowerBound, picture: picture)
        let input = (0..<2000).map { CGPoint(x: 0.05 + 0.9 * Double($0) / 1999, y: 0.3 + 0.0001 * Double($0 % 7)) }
        for point in input { capture.add(point) }
        let points = capture.points
        XCTAssertEqual(points.count, BrushStrokeCapture.maxPoints)
        XCTAssertEqual(points.first, input.first)
        XCTAssertEqual(points.last, input.last)
        // Dropped evenly from what was kept, in order: never a point that was not painted.
        for n in 1..<points.count { XCTAssertGreaterThan(points[n].x, points[n - 1].x) }
        XCTAssertTrue(points.allSatisfy { input.contains($0) })
    }

    func testTheSameStrokeAlwaysGivesTheSamePoints() {
        let a = painted(from: CGPoint(x: 30, y: 40), to: CGPoint(x: 260, y: 210))
        let b = painted(from: CGPoint(x: 30, y: 40), to: CGPoint(x: 260, y: 210))
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.points, b.points)
    }

    func testTheBoundsHoldThePathGrownByTheBrushOnEachAxis() {
        var capture = BrushStrokeCapture(size: 0.04, picture: picture)
        capture.add(CGPoint(x: 0.25, y: 0.5))
        capture.add(CGPoint(x: 0.5, y: 0.6))
        let bounds = capture.bounds
        // The radius is 16 px: 0.04 of the width, 16/300 of the height.
        XCTAssertEqual(bounds.minX, 0.21, accuracy: 1e-12)
        XCTAssertEqual(bounds.maxX, 0.54, accuracy: 1e-12)
        XCTAssertEqual(bounds.minY, 0.5 - 16.0 / 300, accuracy: 1e-12)
        XCTAssertEqual(bounds.maxY, 0.6 + 16.0 / 300, accuracy: 1e-12)
        XCTAssertEqual(BrushStrokeCapture(size: 0.04, picture: picture).bounds, .null)
    }

    func testTheBrushRingIsTheSizeOnTheDrawnLongEdge() throws {
        let document = #"{"orientation":"Normal","crop":{"flip_h":false,"flip_v":false,"geometry":{"angle":0,"rect":{"x0":0,"y0":0,"x1":1,"y1":1}}}}"#
        // The 400 x 300 photo drawn at 800 x 600: a 0.04 brush is 32 points.
        let frame = try XCTUnwrap(HealFrame(document: document, picture: picture, in: CGRect(x: 10, y: 20, width: 800, height: 600)))
        XCTAssertEqual(frame.radius(of: 0.04), 32, accuracy: 1e-9)
    }

    // MARK: Engine choice

    func testTheEngineIsNeuralUntilAStrokeUsesClassicThenTheLastUsedWins() async throws {
        let store = PreferencesStore(folder: nil)
        XCTAssertEqual(BrushEngine.lastUsed(in: store), .neural)
        store.set("sparkly", forKey: BrushEngine.preferencesKey)
        XCTAssertEqual(BrushEngine.lastUsed(in: store), .neural, "an unknown value is the default")
        let session = try await session()
        let model = HealToolModel.before(preferences: store)
        model.neuralEnabled = { false }
        XCTAssertEqual(model.brushEngine, .neural)
        let stroke = painted(from: CGPoint(x: 60, y: 60), to: CGPoint(x: 90, y: 70)).points
        expect(await model.addStroke(points: stroke, engine: .classic, in: session), .added(0))
        XCTAssertEqual(model.brushEngine, .classic)
        XCTAssertEqual(store.string(BrushEngine.preferencesKey), "classic")
        XCTAssertEqual(HealToolModel.before(preferences: store).brushEngine, .classic, "the next tool starts with the last used")
        expect(await model.addStroke(points: stroke, engine: .neural, in: session), .refused(.neuralOff))
        XCTAssertEqual(model.brushEngine, .neural)
        XCTAssertEqual(store.string(BrushEngine.preferencesKey), "neural")
    }

    func testTheLastUsedEngineIsKeptInPreferencesJSON() {
        let first = PreferencesStore(folder: folder)
        BrushEngine.classic.remember(in: first)
        XCTAssertEqual(BrushEngine.lastUsed(in: PreferencesStore(folder: folder)), .classic)
    }

    func testANeuralStrokeWhileTheNeuralBrushIsOffChangesNoSpots() async throws {
        let session = try await session()
        let model = HealToolModel.before(preferences: PreferencesStore(folder: nil))
        model.neuralEnabled = { false }
        yes(await model.add(at: CGPoint(x: 0.25, y: 0.25), in: session))
        let before = session.document
        let stroke = painted(from: CGPoint(x: 150, y: 140), to: CGPoint(x: 250, y: 160)).points
        expect(await model.addStroke(points: stroke, engine: .neural, in: session), .refused(.neuralOff))
        XCTAssertEqual(session.document, before)
        XCTAssertEqual(session.spots.count, 1)
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertEqual(model.notice, EditWords.brushNeuralOff)
        XCTAssertEqual(model.selected, 0, "the selection is left as it was")
    }

    // MARK: Classic

    /// HEAL-UX-j (the decision, Q2): a Classic stroke is a brushed spot in the brush's mode with a source, not Fill.
    func testAClassicStrokeAddsOneBrushedHealSpotWithASourceAsOneUndoStep() async throws {
        let session = try await session()
        let model = HealToolModel.before(preferences: PreferencesStore(folder: nil))
        model.open()
        model.setSize(0.03, in: session)
        model.setFeather(20, in: session)
        model.setOpacity(70, in: session)
        let opened = session.document
        let stroke = painted(from: CGPoint(x: 180, y: 140), to: CGPoint(x: 230, y: 165), size: 0.03).points
        XCTAssertGreaterThan(stroke.count, 2)
        expect(await model.addStroke(points: stroke, engine: .classic, in: session), .added(0))
        XCTAssertEqual(session.spots.count, 1)
        let spot = try XCTUnwrap(session.spots[0])
        XCTAssertEqual(spot.mode, .heal, "the brush's own mode")
        // LightCraft 0.22 (#2359) thins a brushed spot to one point per quarter size, keeping its first and last: the
        // stored points are some of the stroke's, in order, from its start to its end.
        XCTAssertGreaterThan(spot.points.count, 1)
        XCTAssertLessThan(spot.points.count, stroke.count)
        func same(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9 }
        XCTAssertTrue(same(try XCTUnwrap(spot.points.first), try XCTUnwrap(stroke.first)), "the stroke's start is kept")
        XCTAssertTrue(same(try XCTUnwrap(spot.points.last), try XCTUnwrap(stroke.last)), "the stroke's end is kept")
        var rest = stroke[...]
        for point in spot.points {
            guard let at = rest.firstIndex(where: { same($0, point) }) else { return XCTFail("\(point) is not on the stroke, in order") }
            rest = rest[(at + 1)...]
        }
        XCTAssertEqual(spot.size, 0.03, accuracy: 1e-12)
        XCTAssertEqual(spot.feather, 20, accuracy: 1e-12)
        XCTAssertEqual(spot.opacity, 70, accuracy: 1e-12)
        let offset = try XCTUnwrap(spot.sourceOffset, "a brushed heal has a source")
        XCTAssertFalse(HealToolModel.sourceOverlaps(points: spot.points, offset: offset, size: spot.size, picture: picture),
                       "the source clears the stroke")
        XCTAssertEqual(model.selected, 0, "the selection follows the stroke")
        XCTAssertEqual(model.shownMode, .heal)
        XCTAssertEqual(model.mode, .heal, "the circle brush keeps its own mode")
        XCTAssertNil(model.message(for: session))
        // One step each way.
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, opened)
        XCTAssertFalse(session.undo())
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.spots.map { $0?.mode }, [.heal])
        XCTAssertEqual(session.spots[0]?.points, spot.points)
    }

    func testADabIsAOnePointSpotInTheBrushsMode() async throws {
        let session = try await session()
        let model = HealToolModel.before(preferences: PreferencesStore(folder: nil))
        var dab = BrushStrokeCapture(size: model.size, picture: picture)
        dab.add(CGPoint(x: 0.5, y: 0.5))
        expect(await model.addStroke(points: dab.points, engine: .classic, in: session), .added(0))
        XCTAssertEqual(session.spots[0]?.points.count, 1)
        XCTAssertEqual(session.spots[0]?.mode, .heal)
        XCTAssertNotNil(session.spots[0]?.sourceOffset)
    }

    /// A stroke painted in Remove or Clone is that mode, and a long stroke's source is moved on until it clears it.
    func testAStrokeTakesTheBrushsModeAndALongStrokesSourceClearsIt() async throws {
        for mode in [HealMode.remove, .clone] {
            let session = try await session()
            let model = HealToolModel(preferences: PreferencesStore(folder: nil))
            model.setMode(mode, in: session)
            model.setSize(0.02, in: session)
            let stroke = painted(from: CGPoint(x: 60, y: 150), to: CGPoint(x: 340, y: 160), size: 0.02).points
            expect(await model.addStroke(points: stroke, engine: .classic, picture: picture, in: session), .added(0))
            let spot = try XCTUnwrap(session.spots[0])
            XCTAssertEqual(spot.mode.rawValue, mode.rawValue)
            if let offset = spot.sourceOffset {
                XCTAssertFalse(HealToolModel.sourceOverlaps(points: spot.points, offset: offset, size: spot.size, picture: picture), "\(mode)")
            }
            XCTAssertTrue(session.undo(), "one undo step, source moves included")
            XCTAssertTrue(session.spots.isEmpty)
        }
    }

    func testASourceOverlapsItsStrokeOnlyWhenADabReadsAnotherWithinTwoRadii() {
        let line = [CGPoint(x: 0.2, y: 0.5), CGPoint(x: 0.3, y: 0.5), CGPoint(x: 0.4, y: 0.5)]
        XCTAssertTrue(HealToolModel.sourceOverlaps(points: line, offset: CGPoint(x: 0.05, y: 0), size: 0.02, picture: CGSize(width: 400, height: 300)),
                      "along the stroke: it reads itself")
        XCTAssertFalse(HealToolModel.sourceOverlaps(points: line, offset: CGPoint(x: 0, y: 0.2), size: 0.02, picture: CGSize(width: 400, height: 300)),
                       "60 px below, the dabs are 16 px wide: clear")
        XCTAssertTrue(HealToolModel.sourceOverlaps(points: line, offset: CGPoint(x: 0, y: 0.05), size: 0.02, picture: CGSize(width: 400, height: 300)),
                      "15 px below is under two radii (16 px)")
    }

    func testAClassicStrokeLeavesTheOtherSpotsAloneAndCirclesStillWork() async throws {
        let session = try await session()
        let model = HealToolModel.before(preferences: PreferencesStore(folder: nil))
        yes(await model.add(at: CGPoint(x: 0.2, y: 0.2), in: session))
        model.select(nil, in: session)
        model.setMode(.clone, in: session)
        yes(await model.add(at: CGPoint(x: 0.8, y: 0.8), in: session))
        let before = session.spots
        let stroke = painted(from: CGPoint(x: 150, y: 140), to: CGPoint(x: 250, y: 160)).points
        expect(await model.addStroke(points: stroke, engine: .classic, in: session), .added(2))
        XCTAssertEqual(Array(session.spots.prefix(2)), before)
        XCTAssertEqual(model.selected, 2)
        // The undo takes only the stroke.
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.spots, before)
        // A click after a stroke is still a one-point spot in the brush's mode.
        model.select(nil, in: session)
        yes(await model.add(at: CGPoint(x: 0.5, y: 0.2), in: session))
        XCTAssertEqual(session.spots.last??.mode, .clone)
        XCTAssertEqual(session.spots.last??.points.count, 1)
    }

    func testAtTheCapAStrokeIsRefusedAndNothingChanges() async throws {
        let session = try await session()
        let model = HealToolModel.before(preferences: PreferencesStore(folder: nil))
        for n in 0..<HealToolModel.maxSpots {
            let (x, y) = (0.05 + 0.1 * Double(n % 9), 0.1 + 0.1 * Double(n / 9))
            yes(try await session.perform("spot.add", params: #"{"points":[[\#(x),\#(y)]],"size":0.01,"source":[0.02,0]}"#))
        }
        let full = session.document
        let stroke = painted(from: CGPoint(x: 150, y: 290), to: CGPoint(x: 250, y: 292)).points
        expect(await model.addStroke(points: stroke, engine: .classic, in: session), .refused(.cap))
        XCTAssertEqual(session.document, full)
        XCTAssertEqual(model.message(for: session), EditWords.healCap)
        XCTAssertEqual(model.brushEngine, .classic, "the choice is kept even when the stroke is refused")
    }

    func testAStrokeWithNoPointsIsRefused() async throws {
        let session = try await session()
        let model = HealToolModel.before(preferences: PreferencesStore(folder: nil))
        let opened = session.document
        expect(await model.addStroke(points: [], engine: .classic, in: session), .refused(.noPoints))
        XCTAssertEqual(session.document, opened)
    }
}
