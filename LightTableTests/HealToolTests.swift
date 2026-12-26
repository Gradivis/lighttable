//
//  HealToolTests.swift
//  LightTableTests
//
//  Heal tool slice, headless: the pointer maths, hit-testing, and the tool model driving
//  EditSession on the linked-in engine. Pictures are made-up grey PNGs in this run's own temporary folder; nothing is
//  deleted, nothing of his is read, and no screen is driven.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class HealToolTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableHealTool/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Made-up pictures and helpers

    private func makePNG(_ name: String, width: Int, height: Int, value: (Int, Int) -> UInt8) throws -> URL {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = value(x, y) } }
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let url = folder.appending(path: name)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    /// 400 x 300: a gentle gradient with a dark blob of radius 6 at the photo's centre.
    private func blemish() throws -> URL {
        try makePNG("blemish.png", width: 400, height: 300) { x, y in
            hypot(Double(x - 200), Double(y - 150)) <= 6 ? 30 : UInt8(110 + 40 * Double(x) / 399)
        }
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

    /// The picture is drawn at its own size, one screen point per pixel, so a pixel is a point.
    private func healFrame(_ session: EditSession, width: CGFloat = 400, height: CGFloat = 300) throws -> HealFrame {
        try XCTUnwrap(HealFrame(document: try XCTUnwrap(session.document), picture: CGSize(width: width, height: height),
                                in: CGRect(x: 0, y: 0, width: width, height: height)))
    }

    private func click(_ model: HealToolModel, _ at: CGPoint, _ frame: HealFrame, _ session: EditSession) async {
        model.pointerDown(at: at, frame: frame, in: session)
        await model.pointerUp(frame: frame, in: session)?.value
        await model.settled()
    }

    private func drag(_ model: HealToolModel, from: CGPoint, through: [CGPoint], _ frame: HealFrame, _ session: EditSession) async {
        model.pointerDown(at: from, frame: frame, in: session)
        for point in through { model.pointerMoved(to: point, frame: frame, in: session) }
        model.pointerUp(frame: frame, in: session)
        await model.settled()
    }

    private func assertNear(_ a: CGPoint?, _ b: CGPoint, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        guard let a else { return XCTFail("no point. \(message)", file: file, line: line) }
        XCTAssertEqual(a.x, b.x, accuracy: 1e-9, message, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: 1e-9, message, file: file, line: line)
    }

    private func settings(orientation: String = "Normal", flipH: Bool = false, flipV: Bool = false, angle: Double = 0,
                          rect: [Double] = [0, 0, 1, 1]) -> String {
        """
        {"orientation":"\(orientation)","crop":{"flip_h":\(flipH),"flip_v":\(flipV),\
        "geometry":{"angle":\(angle),"rect":{"x0":\(rect[0]),"y0":\(rect[1]),"x1":\(rect[2]),"y1":\(rect[3])}}}}
        """
    }

    /// XCTAssert's autoclosures can't await, so an answer is awaited first and handed over as a plain value.
    private func yes(_ value: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(value, message, file: file, line: line)
    }

    private func no(_ value: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(value, message, file: file, line: line)
    }

    /// A spot as the settings document holds it (HealSpot only reads documents).
    private func spot(_ x: Double, _ y: Double, size: Double = 0.05, source: CGPoint? = CGPoint(x: 0.1, y: 0)) -> HealSpot {
        let offset = source.map { #","source_offset":{"x":\#($0.x),"y":\#($0.y)}"# } ?? ""
        let document = #"{"spots":[{"mode":"heal","points":[{"x":\#(x),"y":\#(y)}],"size":\#(size),"feather":50,"opacity":100\#(offset)}]}"#
        return HealSpot.spots(inSettings: document)[0]!
    }

    // MARK: Pointer mapping

    func testAPointerRoundTripsThroughEveryFrameTheDocumentCanHold() throws {
        let picture = CGSize(width: 600, height: 400)
        let image = CGRect(x: 30, y: 20, width: 300, height: 200)
        let documents = [settings(),
                         settings(flipH: true), settings(flipV: true), settings(flipH: true, flipV: true),
                         settings(orientation: "Rotate90", flipH: true, angle: 7.5, rect: [0.1, 0.2, 0.8, 0.9]),
                         settings(orientation: "Transverse", flipV: true, angle: -12, rect: [0.25, 0.25, 0.6, 0.7])]
        for document in documents {
            let frame = try XCTUnwrap(HealFrame(document: document, picture: picture, in: image), document)
            for point in [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0.25, y: 0.8), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.9, y: 0.1)] {
                assertNear(frame.spot(fromScreen: frame.screen(fromSpot: point)), point, document)
            }
            let screen = CGPoint(x: 140, y: 90)
            let there = frame.screen(fromSpot: frame.spot(fromScreen: screen))
            XCTAssertEqual(there.x, screen.x, accuracy: 1e-9, document)
            XCTAssertEqual(there.y, screen.y, accuracy: 1e-9, document)
        }
    }

    func testOnlyTheFlipsMoveASpotOnTheCropOffPicture() throws {
        let picture = CGSize(width: 600, height: 400)
        let image = CGRect(x: 30, y: 20, width: 300, height: 200)
        let spot = CGPoint(x: 0.25, y: 0.8)
        func screen(_ document: String) throws -> CGPoint { try XCTUnwrap(HealFrame(document: document, picture: picture, in: image)).screen(fromSpot: spot) }
        let plain = try screen(settings())
        XCTAssertEqual(plain.x, 30 + 0.25 * 300, accuracy: 1e-9)
        XCTAssertEqual(plain.y, 20 + 0.8 * 200, accuracy: 1e-9)
        // The crop, the straighten and the turn are not in the spots' frame: the same screen point.
        let framed = try screen(settings(orientation: "Rotate90", angle: 9, rect: [0.2, 0.2, 0.7, 0.9]))
        XCTAssertEqual(framed.x, plain.x, accuracy: 1e-9)
        XCTAssertEqual(framed.y, plain.y, accuracy: 1e-9)
        // The picture is drawn flipped, so the spot is mirrored with it (u when flip_h, v when flip_v).
        let flippedH = try screen(settings(flipH: true))
        XCTAssertEqual(flippedH.x, 30 + 0.75 * 300, accuracy: 1e-9)
        XCTAssertEqual(flippedH.y, plain.y, accuracy: 1e-9)
        let flippedV = try screen(settings(flipV: true))
        XCTAssertEqual(flippedV.x, plain.x, accuracy: 1e-9)
        XCTAssertEqual(flippedV.y, 20 + 0.2 * 200, accuracy: 1e-9)
    }

    func testARadiusIsAFractionOfTheLongEdge() throws {
        let frame = try XCTUnwrap(HealFrame(document: settings(), picture: CGSize(width: 600, height: 400), in: CGRect(x: 0, y: 0, width: 300, height: 200)))
        XCTAssertEqual(frame.radius(of: 0.1), 30, accuracy: 1e-9)
        let tall = try XCTUnwrap(HealFrame(document: settings(), picture: CGSize(width: 400, height: 600), in: CGRect(x: 0, y: 0, width: 200, height: 300)))
        XCTAssertEqual(tall.radius(of: 0.1), 30, accuracy: 1e-9)
        XCTAssertNil(HealFrame(document: "not json", picture: CGSize(width: 10, height: 10), in: CGRect(x: 0, y: 0, width: 10, height: 10)))
        XCTAssertNil(HealFrame(document: settings(), picture: .zero, in: CGRect(x: 0, y: 0, width: 10, height: 10)))
    }

    /// Q5: the heal tool draws on the cropped, straightened loupe picture.
    func testOnTheCroppedPictureASpotSitsWhereTheCropPutsItAndRoundTrips() throws {
        let image = CGRect(x: 30, y: 20, width: 150, height: 100)
        // The oriented photo is 600 x 400; the crop takes x 0.1...0.6, y 0.2...0.7: a 300 x 200 picture.
        let cropped = CGSize(width: 300, height: 200)
        let plain = try XCTUnwrap(HealFrame(framing: EditGeometry(settings: settings(rect: [0.1, 0.2, 0.6, 0.7]), source: cropped),
                                            cropped: cropped, in: image))
        assertNear(plain.screen(fromSpot: CGPoint(x: 0.35, y: 0.45)), CGPoint(x: 105, y: 70))
        XCTAssertEqual(plain.picture.width, 600, accuracy: 1e-9)
        XCTAssertEqual(plain.picture.height, 400, accuracy: 1e-9)
        XCTAssertEqual(plain.radius(of: 0.1), 30, accuracy: 1e-9, "a tenth of the 600 px long edge, drawn at half size")
        let documents = [settings(rect: [0.1, 0.2, 0.6, 0.7]), settings(flipH: true, angle: 6, rect: [0.2, 0.2, 0.7, 0.7]),
                         settings(orientation: "Rotate90", flipV: true, angle: -9, rect: [0.25, 0.1, 0.75, 0.6])]
        for document in documents {
            let frame = try XCTUnwrap(HealFrame(framing: EditGeometry(settings: document, source: cropped), cropped: cropped, in: image), document)
            for point in [CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.42, y: 0.61)] {
                assertNear(frame.spot(fromScreen: frame.screen(fromSpot: point)), point, document)
            }
        }
        // The straighten turns the spots with the picture: a spot off the centre moves on screen when the angle changes.
        let level = try XCTUnwrap(HealFrame(framing: EditGeometry(settings: settings(rect: [0.2, 0.2, 0.8, 0.8]), source: cropped),
                                            cropped: cropped, in: image)).screen(fromSpot: CGPoint(x: 0.3, y: 0.3))
        let turned = try XCTUnwrap(HealFrame(framing: EditGeometry(settings: settings(angle: 10, rect: [0.2, 0.2, 0.8, 0.8]), source: cropped),
                                             cropped: cropped, in: image)).screen(fromSpot: CGPoint(x: 0.3, y: 0.3))
        XCTAssertGreaterThan(hypot(level.x - turned.x, level.y - turned.y), 1)
    }

    /// HEAL-UX-a: the pointer's ring is the next spot's edge and the engine's inner feather radius, never under 3 points.
    func testThePointerRingIsTheSpotsEdgeAndItsFeathersInnerEdge() throws {
        let frame = try XCTUnwrap(HealFrame(document: settings(), picture: CGSize(width: 600, height: 400), in: CGRect(x: 0, y: 0, width: 300, height: 200)))
        let ring = frame.ring(size: 0.1, feather: 50)
        XCTAssertEqual(ring.outer, 30, accuracy: 1e-9)
        XCTAssertEqual(ring.inner, 30 * 0.6, accuracy: 1e-9)
        XCTAssertEqual(frame.ring(size: 0.1, feather: 0).inner, 30, accuracy: 1e-9, "no feather: one edge")
        XCTAssertEqual(frame.ring(size: 0.1, feather: 100).inner, 6, accuracy: 1e-9)
        XCTAssertEqual(frame.ring(size: 0.0001, feather: 0).outer, 3, "a tiny brush still shows")
    }

    // MARK: Hit-testing

    func testAMouseDownTakesTheSelectedSpotThenItsSourceThenTheNearestOther() throws {
        let frame = try XCTUnwrap(HealFrame(document: settings(), picture: CGSize(width: 400, height: 300), in: CGRect(x: 0, y: 0, width: 400, height: 300)))
        // Radius 0.05 of 400 is 20 pt. Centres at (80, 90), (120, 90) (overlapping) and (300, 200); sources 40 pt right.
        let spots: [HealSpot?] = [spot(0.2, 0.3, source: CGPoint(x: 0.1, y: 0)), spot(0.3, 0.3), spot(0.75, 2.0 / 3), nil]
        XCTAssertEqual(frame.hit(spots: spots, selected: nil, at: CGPoint(x: 82, y: 92)), .target(0))
        XCTAssertEqual(frame.hit(spots: spots, selected: nil, at: CGPoint(x: 118, y: 90)), .target(1), "nearest of two overlapping")
        XCTAssertEqual(frame.hit(spots: spots, selected: 0, at: CGPoint(x: 100, y: 90)), .target(0), "the selected spot wins an overlap")
        XCTAssertEqual(frame.hit(spots: spots, selected: nil, at: CGPoint(x: 100, y: 90)), .target(1), "later wins a tie")
        XCTAssertNil(frame.hit(spots: spots, selected: nil, at: CGPoint(x: 200, y: 250)))
        XCTAssertNil(frame.hit(spots: spots, selected: nil, at: CGPoint(x: 300, y: 235)), "a pointer past the radius misses")
        // A source circle is only for the selected spot: spot 2's source is at (340, 200).
        XCTAssertNil(frame.hit(spots: spots, selected: nil, at: CGPoint(x: 340, y: 200)))
        XCTAssertEqual(frame.hit(spots: spots, selected: 2, at: CGPoint(x: 340, y: 200)), .source(2))
        XCTAssertNil(frame.hit(spots: spots, selected: 0, at: CGPoint(x: 340, y: 200)))
        // A tiny spot is still grabbed from a few points away.
        let tiny: [HealSpot?] = [spot(0.5, 0.5, size: 0.001)]
        XCTAssertEqual(frame.hit(spots: tiny, selected: nil, at: CGPoint(x: 205, y: 150)), .target(0))
        XCTAssertNil(frame.hit(spots: tiny, selected: nil, at: CGPoint(x: 220, y: 150)))
        // A selection that no longer exists is ignored.
        XCTAssertEqual(frame.hit(spots: spots, selected: 9, at: CGPoint(x: 82, y: 92)), .target(0))
    }

    func testHitTestingFollowsTheFlips() throws {
        let frame = try XCTUnwrap(HealFrame(document: settings(flipH: true), picture: CGSize(width: 400, height: 300), in: CGRect(x: 0, y: 0, width: 400, height: 300)))
        let spots: [HealSpot?] = [spot(0.2, 0.5)]
        XCTAssertEqual(frame.hit(spots: spots, selected: nil, at: CGPoint(x: 320, y: 150)), .target(0), "drawn mirrored")
        XCTAssertNil(frame.hit(spots: spots, selected: nil, at: CGPoint(x: 80, y: 150)))
    }

    // MARK: The modes

    func testFillIsNeverOffered() async throws {
        XCTAssertEqual(HealMode.allCases.map(\.rawValue), ["heal", "clone", "remove"])
        XCTAssertNil(HealMode(.fill))
        XCTAssertEqual(HealMode.allCases.compactMap { HealSpot.Mode(rawValue: $0.rawValue) }, [.heal, .clone, .remove])
        // Every spot the tool adds is one of them, whichever the brush.
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        for (n, mode) in HealMode.allCases.enumerated() {
            model.select(nil, in: session)
            model.setMode(mode, in: session)
            yes(await model.add(at: CGPoint(x: 0.2 + 0.2 * Double(n), y: 0.3), in: session))
        }
        XCTAssertEqual(session.spots.map { $0?.mode }, [.heal, .clone, .remove])
    }

    func testTheWordsAreFixedPlainAndFreeOfEmDashes() {
        for line in EditWords.healAll {
            XCTAssertFalse(line.isEmpty)
            XCTAssertFalse(line.contains("\u{2014}"), line)
        }
    }

    // MARK: Adding, selecting, moving

    func testAClickOnEmptyPictureAddsASpotWithTheBrushAndSelectsIt() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        model.open()
        model.setSize(0.04, in: session)
        model.setFeather(30, in: session)
        model.setOpacity(80, in: session)
        model.setMode(.clone, in: session)
        let opened = session.document
        await click(model, CGPoint(x: 100, y: 60), frame, session)
        let added = try XCTUnwrap(session.spots.first ?? nil)
        XCTAssertEqual(session.spots.count, 1)
        assertNear(added.centre, CGPoint(x: 0.25, y: 0.2))
        XCTAssertEqual(added.mode, .clone)
        XCTAssertEqual(added.size, 0.04, accuracy: 1e-12)
        XCTAssertEqual(added.feather, 30, accuracy: 1e-12)
        XCTAssertEqual(added.opacity, 80, accuracy: 1e-12)
        XCTAssertNotNil(added.sourceOffset, "the engine picked a source")
        XCTAssertEqual(model.selected, 0)
        // One step: undo is the photo as opened.
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, opened)
        XCTAssertFalse(session.undo())
        // A press outside the picture does nothing.
        await click(model, CGPoint(x: 500, y: 60), frame, session)
        XCTAssertEqual(session.document, opened)
    }

    /// Q3: a drag over empty picture paints a brushed spot (one undo step); a click places one.
    func testADragOverNothingPaintsABrushedSpotAsOneStep() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel(preferences: PreferencesStore(folder: nil))
        model.setBrushEngine(.classic)
        let opened = session.document
        model.pointerDown(at: CGPoint(x: 100, y: 60), frame: frame, in: session)
        model.pointerMoved(to: CGPoint(x: 120, y: 70), frame: frame, in: session)
        XCTAssertNotNil(model.stroke, "the press became a stroke once it moved")
        model.pointerMoved(to: CGPoint(x: 140, y: 80), frame: frame, in: session)
        await model.pointerUp(frame: frame, in: session)?.value
        await model.settled()
        XCTAssertNil(model.stroke)
        XCTAssertEqual(session.spots.count, 1)
        let painted = try XCTUnwrap(session.spots[0])
        XCTAssertGreaterThan(painted.points.count, 1, "a brushed spot, not a circle")
        assertNear(painted.points.first, CGPoint(x: 0.25, y: 0.2))
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, opened)
    }

    func testEscapeMidPaintDropsTheStrokeAndTheRestOfThePressPaintsNothing() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel(preferences: PreferencesStore(folder: nil))
        let opened = session.document
        model.pointerDown(at: CGPoint(x: 100, y: 60), frame: frame, in: session)
        model.pointerMoved(to: CGPoint(x: 140, y: 80), frame: frame, in: session)
        XCTAssertTrue(model.escape())
        model.pointerMoved(to: CGPoint(x: 160, y: 90), frame: frame, in: session)
        XCTAssertNil(model.stroke)
        await model.pointerUp(frame: frame, in: session)?.value
        await model.settled()
        XCTAssertEqual(session.document, opened)
    }

    func testClickingASpotSelectsItAndTakesTheBrushFromIt() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"clone","points":[[0.25,0.2]],"size":0.05,"feather":10,"opacity":60,"source":[0.2,0]}"#))
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.75,0.7]],"size":0.03,"source":[0.1,0]}"#))
        let before = session.document
        await click(model, CGPoint(x: 100, y: 60), frame, session)
        XCTAssertEqual(model.selected, 0)
        XCTAssertEqual(model.mode, .clone)
        XCTAssertEqual(model.size, 0.05, accuracy: 1e-12)
        XCTAssertEqual(model.feather, 10, accuracy: 1e-12)
        XCTAssertEqual(model.opacity, 60, accuracy: 1e-12)
        await click(model, CGPoint(x: 300, y: 210), frame, session)
        XCTAssertEqual(model.selected, 1)
        XCTAssertEqual(model.mode, .heal)
        XCTAssertEqual(session.document, before, "selecting changes nothing and leaves no undo step")
        XCTAssertEqual(session.spots.count, 2)
    }

    func testDraggingASpotMovesItWithItsSourceAsOneUndoStep() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.2]],"size":0.05,"source":[0.1,0]}"#))
        let added = session.document
        let first = try XCTUnwrap(session.spots[0])
        // Grabbed 5 pt off-centre: the spot keeps that offset from the pointer, so it does not jump.
        await drag(model, from: CGPoint(x: 105, y: 60),
                   through: [CGPoint(x: 120, y: 80), CGPoint(x: 160, y: 100), CGPoint(x: 205, y: 150)], frame, session)
        let moved = try XCTUnwrap(session.spots[0])
        assertNear(moved.centre, CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(moved.sourceOffset, first.sourceOffset, "the source goes with the spot")
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, added, "the whole drag was one step")
        XCTAssertTrue(session.redo())
        assertNear(try XCTUnwrap(session.spots[0]).centre, CGPoint(x: 0.5, y: 0.5))
    }

    /// B6: a slow drag (2 pt steps, the overlay reconciling after each change as its onChange does) stays held to the end,
    /// and `isDragging` (which holds the loupe's picture still, so the overlay is never torn down mid-drag) stays on.
    func testASlowDragStaysHeldAndFollowsThePointer() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.2]],"size":0.05,"source":[0.1,0]}"#))
        let added = session.document
        model.pointerDown(at: CGPoint(x: 100, y: 60), frame: frame, in: session)
        XCTAssertTrue(model.isDragging)
        for step in 1...20 {
            model.pointerMoved(to: CGPoint(x: 100 + CGFloat(step) * 2, y: 60), frame: frame, in: session)
            if step % 3 == 0 { await model.settled() }
            model.reconcile(in: session)
            XCTAssertTrue(model.isDragging, "still held at step \(step)")
        }
        model.pointerUp(frame: frame, in: session)
        XCTAssertFalse(model.isDragging)
        await model.settled()
        assertNear(try XCTUnwrap(session.spots[0]).centre, CGPoint(x: 140.0 / 400, y: 0.2))
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, added, "the whole drag was one step")
    }

    func testADragIsKeptOnThePictureAtItsEdges() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"points":[[0.25,0.2]],"size":0.05,"source":[0.1,0]}"#))
        await drag(model, from: CGPoint(x: 100, y: 60), through: [CGPoint(x: 900, y: -200)], frame, session)
        assertNear(try XCTUnwrap(session.spots[0]).centre, CGPoint(x: 1, y: 0))
    }

    func testDraggingTheSourceCircleSetsAManualSourceAsOneUndoStep() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.5]],"size":0.05,"source":[0.2,0]}"#))
        await click(model, CGPoint(x: 100, y: 150), frame, session)
        XCTAssertEqual(model.selected, 0)
        let before = session.document
        let source = try XCTUnwrap(session.spots[0]?.source)
        let from = frame.screen(fromSpot: source)
        XCTAssertEqual(from.x, 180, accuracy: 1e-9)
        await drag(model, from: from, through: [CGPoint(x: 220, y: 170), CGPoint(x: 260, y: 200)], frame, session)
        let after = try XCTUnwrap(session.spots[0])
        assertNear(after.centre, CGPoint(x: 0.25, y: 0.5))
        assertNear(after.source, CGPoint(x: 260.0 / 400, y: 200.0 / 300))
        assertNear(after.sourceOffset, CGPoint(x: 260.0 / 400 - 0.25, y: 200.0 / 300 - 0.5))
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before)
    }

    func testTheSourceCircleOfAnUnselectedSpotIsNotGrabbable() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"points":[[0.25,0.5]],"size":0.05,"source":[0.2,0]}"#))
        let before = session.document
        // Nothing selected: a press on the source adds a spot there instead of moving the source.
        await click(model, CGPoint(x: 180, y: 150), frame, session)
        XCTAssertEqual(session.spots.count, 2)
        XCTAssertEqual(session.spots[0]?.sourceOffset, CGPoint(x: 0.2, y: 0))
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before)
    }

    // MARK: Brush changes on a selected spot

    func testModeSizeFeatherAndOpacityEachChangeTheSelectedSpotAsOneUndoStep() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.5]],"size":0.03,"source":[0.2,0]}"#))
        model.select(0, in: session)
        var steps = [session.document]
        for change in [{ model.setMode(.clone, in: session) }, { model.setSize(0.06, in: session) },
                       { model.setFeather(20, in: session) }, { model.setOpacity(70, in: session) }] {
            change()
            await model.settled()
            // A one-off change is sent as its own `perform`; wait for it to land.
            for _ in 0..<200 where session.document == steps.last { try await Task.sleep(for: .milliseconds(25)) }
            steps.append(session.document)
        }
        let spot = try XCTUnwrap(session.spots[0])
        XCTAssertEqual(spot.mode, .clone)
        XCTAssertEqual(spot.size, 0.06, accuracy: 1e-12)
        XCTAssertEqual(spot.feather, 20, accuracy: 1e-12)
        XCTAssertEqual(spot.opacity, 70, accuracy: 1e-12)
        XCTAssertEqual(Set(steps.map { $0 ?? "" }).count, 5, "four changes, four different documents")
        for step in steps.dropLast().reversed() {
            XCTAssertTrue(session.undo())
            XCTAssertEqual(session.document, step)
        }
        yes(session.undo(), "the add itself")
        no(session.undo(), "and no extra step in between")
    }

    func testASliderDraggedAcrossManyValuesIsOneUndoStep() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"points":[[0.25,0.5]],"size":0.03,"source":[0.2,0]}"#))
        model.select(0, in: session)
        let before = session.document
        model.beginAdjust(in: session)
        for value in [0.04, 0.05, 0.07, 0.09] { model.setSize(value, in: session) }
        model.endAdjust()
        await model.settled()
        XCTAssertEqual(try XCTUnwrap(session.spots[0]).size, 0.09, accuracy: 1e-12)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before)
    }

    func testTheBrushWithNothingSelectedOnlyChangesTheNextSpot() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        let opened = session.document
        model.setSize(0.1, in: session)
        model.setMode(.remove, in: session)
        XCTAssertEqual(session.document, opened)
        yes(await model.add(at: CGPoint(x: 0.4, y: 0.4), in: session))
        XCTAssertEqual(session.spots[0]?.mode, .remove)
        XCTAssertEqual(try XCTUnwrap(session.spots[0]).size, 0.1, accuracy: 1e-12)
    }

    // MARK: Delete, next source, remove all

    func testDeleteTakesTheSelectedSpotOffAsOneStepAndLaterSpotsShiftDown() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        no(await model.deleteSelected(in: session), "nothing selected")
        for x in [0.2, 0.5, 0.8] {
            yes(try await session.perform("spot.add", params: #"{"points":[[\#(x),0.5]],"size":0.03,"source":[0.05,0]}"#))
        }
        let three = session.document
        model.select(1, in: session)
        yes(await model.deleteSelected(in: session))
        let left = session.spots.compactMap { $0?.centre?.x }
        XCTAssertEqual(left.count, 2)
        XCTAssertEqual(left[0], 0.2, accuracy: 1e-9)
        XCTAssertEqual(left[1], 0.8, accuracy: 1e-9)
        XCTAssertNil(model.selected)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, three)
    }

    func testNextSourceMovesTheSourceOfTheSelectedSpotAsOneStep() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        no(await model.nextSource(in: session), "nothing selected")
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.5]],"size":0.03}"#))
        model.select(0, in: session)
        let before = session.document
        let first = try XCTUnwrap(session.spots[0]?.sourceOffset)
        yes(await model.nextSource(in: session))
        XCTAssertNotEqual(try XCTUnwrap(session.spots[0]?.sourceOffset), first)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before)
    }

    func testRemoveAllIsOneUndoStepAndUndoBringsEverySpotBack() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        no(await model.removeAll(in: session), "nothing to remove")
        for x in [0.2, 0.4, 0.6, 0.8] {
            yes(try await session.perform("spot.add", params: #"{"points":[[\#(x),0.5]],"size":0.03,"source":[0.05,0]}"#))
        }
        let spots = session.spots
        let four = session.document
        model.select(2, in: session)
        yes(await model.removeAll(in: session))
        XCTAssertEqual(session.spots.count, 0)
        XCTAssertNil(model.selected)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.spots, spots, "one undo brings all four back")
        XCTAssertEqual(session.document, four)
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.spots.count, 0)
    }

    func testFiles3fRemoveAllTakesTheNeuralStrokesInTheSameUndoStep() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        for x in [0.3, 0.7] {
            yes(try await session.perform("spot.add", params: #"{"points":[[\#(x),0.5]],"size":0.03,"source":[0.05,0]}"#))
        }
        let stroke = NeuralStroke(id: UUID().uuidString.lowercased(), points: [[0.1, 0.2], [0.3, 0.4]], size: 40, feather: 0.5,
                                  model: .init(id: "lama", version: "1", adapter: "coreml"), basis: .init(w: 400, h: 300),
                                  rect: [10, 20, 100, 80], settingsHash: "abc", created: "2026-11-29T10:00:00Z")
        yes(session.addNeuralStroke(stroke))
        let spots = session.spots
        yes(await model.removeAll(in: session))
        XCTAssertEqual(session.spots.count, 0)
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.spots, spots, "one undo brings the spots back")
        XCTAssertEqual(session.neuralStrokes, [stroke], "and the stroke, in the same step")
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertEqual(session.spots.count, 0)
    }

    // MARK: The cap

    func testAtSixtyFourSpotsAddingIsRefusedWithAPlainMessageAndNothingChanges() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        for n in 0..<HealToolModel.maxSpots {
            let (x, y) = (0.05 + 0.1 * Double(n % 9), 0.1 + 0.1 * Double(n / 9))
            yes(try await session.perform("spot.add", params: #"{"points":[[\#(x),\#(y)]],"size":0.01,"source":[0.02,0]}"#))
        }
        XCTAssertEqual(session.spots.count, 64)
        XCTAssertTrue(model.capReached(session))
        XCTAssertEqual(model.message(for: session), EditWords.healCap, "the control shows why")
        let full = session.document
        no(await model.add(at: CGPoint(x: 0.5, y: 0.97), in: session))
        await click(model, CGPoint(x: 200, y: 292), frame, session)
        XCTAssertEqual(session.document, full)
        XCTAssertEqual(session.spots.count, 64)
        XCTAssertEqual(model.message(for: session), EditWords.healCap)
        // Deleting one makes room, and the message goes with it.
        model.select(5, in: session)
        yes(await model.deleteSelected(in: session))
        XCTAssertNil(model.message(for: session))
        yes(await model.add(at: CGPoint(x: 0.5, y: 0.97), in: session))
        XCTAssertEqual(session.spots.count, 64)
    }

    // MARK: Esc, close, undo

    func testEscapeMidDragPutsEverythingBackAndLeavesNoUndoStep() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        model.open()
        yes(try await session.perform("spot.add", params: #"{"points":[[0.25,0.2]],"size":0.05,"source":[0.1,0]}"#))
        let added = session.document
        model.pointerDown(at: CGPoint(x: 100, y: 60), frame: frame, in: session)
        model.pointerMoved(to: CGPoint(x: 300, y: 200), frame: frame, in: session)
        await model.settled()
        XCTAssertNotEqual(session.document, added, "the drag had moved it")
        XCTAssertTrue(session.commandGestureIsOpen)
        XCTAssertTrue(model.escape())
        XCTAssertEqual(session.document, added)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertTrue(model.wanted, "the first Esc only cancelled the drag")
        model.pointerUp(frame: frame, in: session)
        await model.settled()
        XCTAssertEqual(session.document, added)
        // No leftover step: one undo goes straight to the photo as opened.
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.undo())
        XCTAssertEqual(session.spots.count, 0)
        // Esc with nothing going closes the tool; Esc again has nothing to do.
        XCTAssertTrue(model.escape())
        XCTAssertFalse(model.wanted)
        XCTAssertFalse(model.escape())
    }

    func testClosingTheToolOrLosingFocusEndsADragWhereItIsAsOneStep() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        model.open()
        yes(try await session.perform("spot.add", params: #"{"points":[[0.25,0.2]],"size":0.05,"source":[0.1,0]}"#))
        let added = session.document
        for end in [{ model.focusLost() }, { model.close() }] {
            let at = frame.screen(fromSpot: try XCTUnwrap(session.spots[0]?.centre))
            model.pointerDown(at: at, frame: frame, in: session)
            model.pointerMoved(to: CGPoint(x: at.x + 40, y: at.y + 20), frame: frame, in: session)
            await model.settled()
            end()
            await model.settled()
            XCTAssertFalse(session.commandGestureIsOpen)
            XCTAssertFalse(model.isDragging)
            XCTAssertNotEqual(session.document, added)
            yes(session.undo())
            XCTAssertEqual(session.document, added, "the drag was one step")
            model.open()
        }
    }

    func testASelectionThatUndoTookAwayIsNotUsed() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        yes(await model.add(at: CGPoint(x: 0.4, y: 0.4), in: session))
        XCTAssertEqual(model.selection(in: session), 0)
        XCTAssertTrue(session.undo())
        XCTAssertNil(model.selection(in: session))
        no(await model.deleteSelected(in: session))
        no(await model.nextSource(in: session))
    }

    // MARK: Review fixes

    private struct Boom: Error {}

    private func addFour(_ session: EditSession) async throws {
        for x in [0.2, 0.4, 0.6, 0.8] {
            yes(try await session.perform("spot.add", params: #"{"points":[[\#(x),0.5]],"size":0.03,"source":[0.05,0]}"#))
        }
    }

    func testARemoveAllThatFailsPartwayLeavesEverySpotWithOneMessage() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        try await addFour(session)
        let (spots, four) = (session.spots, session.document)
        model.beforeEachRemoval = { index in if index == 1 { throw Boom() } }
        no(await model.removeAll(in: session))
        XCTAssertEqual(session.spots, spots, "all or nothing")
        XCTAssertEqual(session.document, four)
        XCTAssertEqual(model.message(for: session), EditWords.healRemoveAllFailed)
        XCTAssertFalse(session.commandGestureIsOpen)
        yes(session.undo())
        XCTAssertEqual(session.spots.count, 3, "no step was left by the failed attempt")
    }

    func testARemoveAllInterruptedByAnotherChangeSaysHowManyWereRemoved() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        try await addFour(session)
        var interrupter: EditSession.CommandGesture?
        // Something else starts a gesture while the deletes are on their way: ours is closed, the next delete is refused.
        model.beforeEachRemoval = { index in if index == 1 { interrupter = session.beginCommandGesture() } }
        yes(await model.removeAll(in: session))
        if let interrupter { session.endCommandGesture(interrupter) }
        XCTAssertEqual(session.spots.count, 2, "the two deletes before it stay, as their own step")
        XCTAssertEqual(model.message(for: session), EditWords.healRemoveAllInterrupted(2, of: 4))
        XCTAssertFalse(session.commandGestureIsOpen)
    }

    func testAnUndoThatMovesTheIndicesDropsTheSelectionButADevelopEditDoesNot() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        try await addFour(session)
        model.select(0, in: session)
        yes(await model.deleteSelected(in: session))
        model.select(1, in: session)
        XCTAssertEqual(model.selection(in: session), 1)
        // A slider edit leaves the spots as they were: the selection stays.
        let exposure = try XCTUnwrap(session.catalogue["light.exposure"])
        session.edit { $0.set(exposure, to: 0.2) }
        XCTAssertEqual(model.selection(in: session), 1)
        // Undo the exposure, then the delete: index 1 is now another spot.
        yes(session.undo())
        yes(session.undo())
        XCTAssertEqual(session.spots.count, 4)
        XCTAssertNil(model.selection(in: session), "the highlight would sit on a different spot")
        model.reconcile(in: session)
        XCTAssertNil(model.selected)
        XCTAssertEqual(model.shownMode, model.mode)
    }

    /// Consecutive changes to the same field(s), queued before any is sent, merge into one. In the real UI how many steps a
    /// held arrow key makes depends on how fast the engine answers: a change already sent is its own step.
    func testConsecutiveBrushChangesToTheSameFieldMergeAndTheLastOneWins() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.5]],"size":0.03,"source":[0.2,0]}"#))
        model.select(0, in: session)
        model.setMode(.clone, in: session)
        model.setMode(.remove, in: session)
        for value in [0.04, 0.05, 0.06] { model.setSize(value, in: session) }
        await model.settled()
        let spot = try XCTUnwrap(session.spots[0])
        XCTAssertEqual(spot.mode, .remove)
        XCTAssertEqual(spot.size, 0.06, accuracy: 1e-12)
        // Consecutive waiting changes to the same field merge: the sizes are one step, the modes one.
        yes(session.undo())
        XCTAssertEqual(try XCTUnwrap(session.spots[0]).size, 0.03, accuracy: 1e-12)
        XCTAssertEqual(session.spots[0]?.mode, .remove)
        yes(session.undo())
        XCTAssertEqual(session.spots[0]?.mode, .heal)
    }

    func testABrushChangeMadeWhileADragIsFinishingLandsOnTheFinishedSpot() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"points":[[0.25,0.2]],"size":0.05,"source":[0.1,0]}"#))
        let added = session.document
        model.pointerDown(at: CGPoint(x: 100, y: 60), frame: frame, in: session)
        model.pointerMoved(to: CGPoint(x: 200, y: 150), frame: frame, in: session)
        model.pointerUp(frame: frame, in: session)
        model.setSize(0.07, in: session)
        await model.settled()
        let spot = try XCTUnwrap(session.spots[0])
        assertNear(spot.centre, CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(spot.size, 0.07, accuracy: 1e-12)
        yes(session.undo())
        XCTAssertEqual(try XCTUnwrap(session.spots[0]).size, 0.05, accuracy: 1e-12)
        assertNear(session.spots[0]?.centre, CGPoint(x: 0.5, y: 0.5))
        yes(session.undo())
        XCTAssertEqual(session.document, added)
    }

    func testEscapeRightAfterAFreshClickDoesNotRevertThePreviousDrag() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        model.open()
        yes(try await session.perform("spot.add", params: #"{"points":[[0.25,0.2]],"size":0.05,"source":[0.1,0]}"#))
        model.pointerDown(at: CGPoint(x: 100, y: 60), frame: frame, in: session)
        model.pointerMoved(to: CGPoint(x: 200, y: 150), frame: frame, in: session)
        model.pointerUp(frame: frame, in: session)
        // The drag's last answer is still on its way when the next press lands on nothing and Esc comes.
        model.pointerDown(at: CGPoint(x: 350, y: 280), frame: frame, in: session)
        yes(model.escape())
        await model.settled()
        assertNear(session.spots[0]?.centre, CGPoint(x: 0.5, y: 0.5), "the finished drag stays")
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertTrue(model.wanted)
    }

    // MARK: Review fixes, round 2

    func testTheFailureLineSurvivesTheOverlaysReconcileBetweenDeletesAndTheSelectionStays() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        try await addFour(session)
        model.select(2, in: session)
        // The overlay's onChange(of: spots) reconciles after each delete lands; the line must still be there afterwards.
        model.beforeEachRemoval = { index in
            model.reconcile(in: session)
            if index == 1 { throw Boom() }
        }
        no(await model.removeAll(in: session))
        model.reconcile(in: session)
        XCTAssertEqual(model.message(for: session), EditWords.healRemoveAllFailed)
        XCTAssertEqual(model.selection(in: session), 2, "back to the spots, and the spot that was selected")
        XCTAssertEqual(session.spots.count, 4)
    }

    /// Four spots; `act` runs before the delete of `index`; returns what Remove all answered.
    private func removeAllWith(interrupterBefore index: Int, selecting: Int? = nil, _ act: @escaping (EditSession, HealToolModel) async -> Void)
        async throws -> (session: EditSession, model: HealToolModel, answer: Bool) {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        try await addFour(session)
        if let selecting { model.select(selecting, in: session) }
        model.beforeEachRemoval = { next in if next == index { await act(session, model) } }
        let answer = await model.removeAll(in: session)
        return (session, model, answer)
    }

    func testAnUndoBeforeTheFirstDeleteIsNotCountedAsRemoveAllsWork() async throws {
        let run = try await removeAllWith(interrupterBefore: 3) { session, _ in session.undo() }
        XCTAssertEqual(run.session.spots.count, 3, "the user's own undo took the last add")
        XCTAssertEqual(run.model.message(for: run.session), EditWords.healRemoveAllInterrupted(0, of: 4))
        XCTAssertFalse(run.session.commandGestureIsOpen)
        XCTAssertFalse(run.answer, "it removed nothing")
    }

    func testAClickAddAndARepeatedRemoveAllWhileItRunsAreRefusedAndItFinishes() async throws {
        var refused: [Bool] = []
        let run = try await removeAllWith(interrupterBefore: 2) { session, model in
            refused.append(await model.add(at: CGPoint(x: 0.5, y: 0.9), in: session))
            refused.append(await model.removeAll(in: session))
            refused.append(model.removingAll)
        }
        XCTAssertEqual(refused, [false, false, true])
        XCTAssertEqual(run.session.spots.count, 0, "nothing was added behind its back")
        XCTAssertTrue(run.answer)
        XCTAssertFalse(run.model.removingAll)
        XCTAssertNil(run.model.message(for: run.session))
    }

    func testTheDeleteKeyWhileRemoveAllRunsDoesNothingOfItsOwn() async throws {
        var deleted: Bool?
        let run = try await removeAllWith(interrupterBefore: 3, selecting: 3) { session, model in
            deleted = await model.deleteSelected(in: session)
        }
        XCTAssertEqual(deleted, false)
        XCTAssertEqual(run.session.spots.count, 0)
        XCTAssertNil(run.model.message(for: run.session))
        // One step took all four: a single undo brings them back.
        yes(run.session.undo())
        XCTAssertEqual(run.session.spots.count, 4)
    }

    func testRemoveAllDoesNotStartWhileAnotherCommandGestureIsOpen() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        try await addFour(session)
        let open = session.beginCommandGesture()
        no(await model.removeAll(in: session))
        XCTAssertEqual(model.message(for: session), EditWords.healCouldNot, "the user confirmed: a line says it did not run")
        session.endCommandGesture(open)
        XCTAssertEqual(session.spots.count, 4)
        yes(await model.removeAll(in: session))
    }

    func testBrushChangesQueuedBeforeANewDragWaitForItAndDoNotFreezeIt() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.2]],"size":0.03,"source":[0.1,0]}"#))
        model.select(0, in: session)
        let added = session.document
        model.setSize(0.04, in: session)
        model.setMode(.clone, in: session)
        // The drag starts and is held open between moves while the queue would like to run.
        model.pointerDown(at: CGPoint(x: 100, y: 60), frame: frame, in: session)
        model.pointerMoved(to: CGPoint(x: 140, y: 80), frame: frame, in: session)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(session.commandGestureIsOpen, "the drag's gesture was not closed by a queued change")
        model.pointerMoved(to: CGPoint(x: 200, y: 150), frame: frame, in: session)
        model.pointerUp(frame: frame, in: session)
        await model.settled()
        let spot = try XCTUnwrap(session.spots[0])
        assertNear(spot.centre, CGPoint(x: 0.5, y: 0.5), "the drag was not frozen")
        XCTAssertEqual(spot.size, 0.04, accuracy: 1e-12)
        XCTAssertEqual(spot.mode, .clone)
        yes(session.undo())
        yes(session.undo())
        yes(session.undo())
        XCTAssertEqual(session.document, added, "the drag and the two changes were three steps")
    }

    func testAQueuedChangeForASelectionThatIsGoneIsSkipped() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        try await addFour(session)
        model.select(0, in: session)
        let before = session.document
        model.setSize(0.07, in: session)
        model.select(1, in: session)
        await model.settled()
        XCTAssertEqual(session.document, before, "the old change did not land on the newly selected spot")
    }

    // MARK: Review fixes, round 3

    /// Returns once a queued brush change has been sent; fails fast rather than hanging to the time limit.
    private func sending(_ model: HealToolModel, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<10_000 {
            if model.updateInFlight { return }
            await Task.yield()
        }
        XCTFail("the brush change was never sent", file: file, line: line)
    }

    func testAQueuedChangeIsSkippedWhenTheSameIndexIsNowAnotherSpot() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        try await addFour(session)
        yes(try await session.perform("spot.delete", params: #"{"index":0}"#))
        model.select(0, in: session)
        model.setSize(0.07, in: session)
        // Nothing has been sent yet: the undo puts the first spot back at index 0, and that one is selected.
        yes(session.undo())
        let four = session.document
        model.select(0, in: session)
        await model.settled()
        XCTAssertEqual(session.document, four, "the change made for the old spot 0 did not land on the new one")
    }

    func testADragStartedWhileABrushChangeIsOnItsWayKeepsThatChange() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.2]],"size":0.03,"source":[0.1,0]}"#))
        model.select(0, in: session)
        let added = session.document
        model.setSize(0.05, in: session)
        await sending(model)
        model.pointerDown(at: CGPoint(x: 100, y: 60), frame: frame, in: session)
        XCTAssertEqual(model.size, 0.05, accuracy: 1e-12, "pressing the spot did not put its old size back in the brush")
        model.pointerMoved(to: CGPoint(x: 200, y: 150), frame: frame, in: session)
        model.pointerUp(frame: frame, in: session)
        await model.settled()
        let spot = try XCTUnwrap(session.spots[0])
        assertNear(spot.centre, CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(spot.size, 0.05, accuracy: 1e-12, "the drag did not overwrite the size change")
        XCTAssertFalse(session.commandGestureIsOpen)
        yes(session.undo())
        XCTAssertEqual(try XCTUnwrap(session.spots[0]).size, 0.05, accuracy: 1e-12)
        assertNear(session.spots[0]?.centre, CGPoint(x: 0.25, y: 0.2))
        yes(session.undo())
        XCTAssertEqual(session.document, added, "the size and the drag were two steps")
    }

    // MARK: Review fixes, round 4

    func testADragStartedWhileABrushChangeIsOnItsWayKeepsThatChangeWhenTheDriverAlreadyExists() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.2]],"size":0.03,"source":[0.1,0]}"#))
        // A first drag makes the driver; the hold must reach the one that is already there.
        await drag(model, from: CGPoint(x: 100, y: 60), through: [CGPoint(x: 120, y: 80)], frame, session)
        let moved = CGPoint(x: 0.3, y: 80.0 / 300)
        assertNear(session.spots[0]?.centre, moved)
        model.setSize(0.05, in: session)
        await sending(model)
        model.pointerDown(at: CGPoint(x: 120, y: 80), frame: frame, in: session)
        model.pointerMoved(to: CGPoint(x: 200, y: 150), frame: frame, in: session)
        model.pointerUp(frame: frame, in: session)
        await model.settled()
        let spot = try XCTUnwrap(session.spots[0])
        assertNear(spot.centre, CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(spot.size, 0.05, accuracy: 1e-12, "the second drag did not overwrite the size change")
        yes(session.undo())
        XCTAssertEqual(try XCTUnwrap(session.spots[0]).size, 0.05, accuracy: 1e-12)
        assertNear(session.spots[0]?.centre, moved)
        yes(session.undo())
        XCTAssertEqual(try XCTUnwrap(session.spots[0]).size, 0.03, accuracy: 1e-12)
    }

    func testPressingTheSelectedSpotWhileItsChangeIsQueuedKeepsTheBrush() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.2]],"size":0.03,"source":[0.1,0]}"#))
        model.select(0, in: session)
        model.setSize(0.05, in: session)
        // Not sent yet: the press comes first.
        model.pointerDown(at: CGPoint(x: 100, y: 60), frame: frame, in: session)
        XCTAssertEqual(model.size, 0.05, accuracy: 1e-12, "the controls still show the new size")
        model.pointerUp(frame: frame, in: session)
        await model.settled()
        XCTAssertEqual(try XCTUnwrap(session.spots[0]).size, 0.05, accuracy: 1e-12)
        yes(await model.add(at: CGPoint(x: 0.75, y: 0.75), in: session))
        XCTAssertEqual(try XCTUnwrap(session.spots[1]).size, 0.05, accuracy: 1e-12, "the next spot uses the brush shown")
    }

    func testEscapeOnADragWaitingBehindABrushChangeDropsItAndTheReleaseDoesNothing() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.2]],"size":0.03,"source":[0.1,0]}"#))
        model.select(0, in: session)
        let added = session.document
        model.setSize(0.05, in: session)
        await sending(model)
        model.pointerDown(at: CGPoint(x: 100, y: 60), frame: frame, in: session)
        model.pointerMoved(to: CGPoint(x: 200, y: 150), frame: frame, in: session)
        yes(model.escape())
        await model.settled()
        let spot = try XCTUnwrap(session.spots[0])
        assertNear(spot.centre, CGPoint(x: 0.25, y: 0.2), "the cancelled drag never started")
        XCTAssertEqual(spot.size, 0.05, accuracy: 1e-12)
        XCTAssertFalse(session.commandGestureIsOpen)
        yes(session.undo())
        XCTAssertEqual(session.document, added, "only the size change was a step")
    }

    func testADragWaitingBehindABrushChangeIsDroppedWhenAnUndoChangesTheSpots() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        try await addFour(session)
        yes(try await session.perform("spot.delete", params: #"{"index":0}"#))
        model.select(0, in: session)
        model.setSize(0.07, in: session)
        await sending(model)
        model.pointerDown(at: CGPoint(x: 160, y: 150), frame: frame, in: session)
        model.pointerMoved(to: CGPoint(x: 300, y: 60), frame: frame, in: session)
        // The undo lands before the change's answer: the first spot is back at index 0.
        yes(session.undo())
        let four = session.document
        model.pointerMoved(to: CGPoint(x: 320, y: 70), frame: frame, in: session)
        model.pointerUp(frame: frame, in: session)
        await model.settled()
        XCTAssertEqual(session.document, four, "the late drag did not move the spot now at index 0")
        XCTAssertFalse(session.commandGestureIsOpen)
    }

    func testAFailedRemoveAllStartedWhileABrushChangeIsOnItsWayKeepsThatChange() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        try await addFour(session)
        model.select(0, in: session)
        let four = session.document
        model.setSize(0.07, in: session)
        await sending(model)
        model.beforeEachRemoval = { index in if index == 1 { throw Boom() } }
        no(await model.removeAll(in: session))
        XCTAssertEqual(session.spots.count, 4)
        XCTAssertEqual(try XCTUnwrap(session.spots[0]).size, 0.07, accuracy: 1e-12, "the cancel did not wipe the size step")
        XCTAssertEqual(model.message(for: session), EditWords.healRemoveAllFailed)
        yes(session.undo())
        XCTAssertEqual(session.document, four, "the size change was its own step")
    }

    func testABrushChangeQueuedWhenRemoveAllStartsDoesNotCloseItsGesture() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        try await addFour(session)
        model.select(0, in: session)
        let four = session.document
        // Queued, not yet sent: Remove all starts before the queue gets its turn.
        model.setSize(0.07, in: session)
        yes(await model.removeAll(in: session))
        await model.settled()
        XCTAssertEqual(session.spots.count, 0)
        XCTAssertNil(model.message(for: session))
        XCTAssertFalse(session.commandGestureIsOpen)
        yes(session.undo())
        XCTAssertEqual(session.document, four, "one step took all four, and the change for a removed spot was dropped")
    }

    func testEscapeOnASpotDragKeepsTheSpotSelected() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"points":[[0.25,0.2]],"size":0.05,"source":[0.1,0]}"#))
        let added = session.document
        model.pointerDown(at: CGPoint(x: 100, y: 60), frame: frame, in: session)
        model.pointerMoved(to: CGPoint(x: 300, y: 200), frame: frame, in: session)
        await model.settled()
        yes(model.escape())
        XCTAssertEqual(session.document, added)
        XCTAssertEqual(model.selection(in: session), 0)
        model.reconcile(in: session)
        XCTAssertEqual(model.selected, 0, "Esc on a drag does not drop the selection")
    }

    func testTheCapLineGoesWithAnUndoBackToSixtyThree() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        for n in 0..<HealToolModel.maxSpots {
            let (x, y) = (0.05 + 0.1 * Double(n % 9), 0.1 + 0.1 * Double(n / 9))
            yes(try await session.perform("spot.add", params: #"{"points":[[\#(x),\#(y)]],"size":0.01,"source":[0.02,0]}"#))
        }
        no(await model.add(at: CGPoint(x: 0.5, y: 0.97), in: session))
        XCTAssertEqual(model.message(for: session), EditWords.healCap)
        yes(session.undo())
        XCTAssertEqual(session.spots.count, 63)
        XCTAssertNil(model.message(for: session), "undo clears the line")
        model.reconcile(in: session)
        XCTAssertNil(model.notice)
    }

    func testADragThatFailsEndsAndSaysSo() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let driver = HealGestureDriver(session: session)
        var failed = false
        driver.onFailure = { failed = true }
        driver.begin()
        driver.push { _ in throw Boom() }
        driver.end()
        await driver.settled()
        XCTAssertTrue(failed)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertFalse(driver.isActive)
    }

    func testAFillSpotShowsNoModeAndPickingOneTurnsItIntoThatMode() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"fill","points":[[0.25,0.5]],"size":0.03}"#))
        model.select(0, in: session)
        XCTAssertNil(model.shownMode, "Fill is not offered, so no segment is lit")
        model.setMode(.clone, in: session)
        await model.settled()
        XCTAssertEqual(model.shownMode, .clone)
        XCTAssertEqual(session.spots[0]?.mode, .clone)
    }

    func testTheControlsShowTheSpotsTrueSizeEvenOutsideTheOldSliderRange() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"points":[[0.25,0.5]],"size":0.002,"source":[0.05,0]}"#))
        yes(try await session.perform("spot.add", params: #"{"points":[[0.75,0.5]],"size":0.2,"source":[0.05,0]}"#))
        model.select(0, in: session)
        XCTAssertEqual(model.size, 0.002, accuracy: 1e-12)
        model.select(1, in: session)
        XCTAssertEqual(model.size, 0.2, accuracy: 1e-12)
        XCTAssertTrue(HealToolModel.sizeRange.contains(0.002) && HealToolModel.sizeRange.contains(0.2))
    }

    // MARK: Save and reopen, and the render

    func testSpotsAddedWithTheToolAreSavedAndShownAgainOnReopen() async throws {
        let url = try blemish()
        let session = try await session(url, engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        model.setMode(.clone, in: session)
        await click(model, CGPoint(x: 100, y: 60), frame, session)
        model.select(nil, in: session)
        model.setMode(.heal, in: session)
        await click(model, CGPoint(x: 300, y: 220), frame, session)
        model.select(0, in: session)
        model.setSize(0.08, in: session)
        await model.settled()
        for _ in 0..<200 where session.spots[0]?.size != 0.08 { try await Task.sleep(for: .milliseconds(25)) }
        let spots = session.spots
        XCTAssertEqual(spots.count, 2)
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        let written = try XCTUnwrap(SidecarReader.read(folder.appending(path: "blemish.xmp"))?.lcSettings)
        XCTAssertEqual(HealSpot.spots(inSettings: written), spots)
        let again = try await self.session(url, engine: try engine())
        XCTAssertEqual(again.spots, spots, "reopening shows them")
        XCTAssertEqual(again.spots.map { $0?.mode }, [.clone, .heal])
    }

    private func grey(_ image: RenderedImage, _ x: Int, _ y: Int) -> Double { Double(image.rgba[y * image.stride + x * 4]) }

    private func mean(_ image: RenderedImage, around centre: (Int, Int), from inner: Double, to outer: Double) -> Double {
        var (sum, count) = (0.0, 0.0)
        for y in 0..<image.height { for x in 0..<image.width {
            let d = hypot(Double(x - centre.0), Double(y - centre.1))
            if d >= inner, d <= outer { sum += grey(image, x, y); count += 1 }
        } }
        return sum / max(count, 1)
    }

    func testAHealSpotAddedByAClickOnTheBlemishPullsItToItsSurroundings() async throws {
        let url = try blemish()
        let engine = try engine()
        let session = try await session(url, engine: engine)
        let photo = try await engine.open(url)
        let frame = try healFrame(session)
        func render(_ request: UInt64) async throws -> RenderedImage {
            try await engine.setEdits(session.renderArguments, of: photo)
            return try await engine.render(RenderRequest(photo: photo, width: 400, height: 300, requestID: request), priority: .editor)
        }
        let before = try await render(1)
        let model = HealToolModel.before()
        model.setSize(0.03, in: session)
        // The click is on the blob, at the picture's centre: pixel (200, 150).
        await click(model, CGPoint(x: 200, y: 150), frame, session)
        XCTAssertEqual(session.spots.count, 1)
        XCTAssertEqual(session.spots[0]?.mode, .heal)
        let after = try await render(2)

        let centre = (200, 150)
        let ring = mean(before, around: centre, from: 16, to: 22)
        let blobBefore = mean(before, around: centre, from: 0, to: 4)
        let blobAfter = mean(after, around: centre, from: 0, to: 4)
        XCTAssertGreaterThan(ring - blobBefore, 40)
        XCTAssertLessThan(abs(blobAfter - ring), 0.3 * (ring - blobBefore), "healed: \(blobBefore) became \(blobAfter), the surroundings are \(ring)")
        // The undo takes the picture back.
        XCTAssertTrue(session.undo())
        let undone = try await render(3)
        XCTAssertEqual(mean(undone, around: centre, from: 0, to: 4), blobBefore, accuracy: 0.5)
    }

    // MARK: HEAL-UX-d, the decision: the brush is for the next spot only

    func testRulingANewSpotIsNotLeftSelectedAndTheBrushNeverEditsAPlacedSpot() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel()
        XCTAssertFalse(model.brushEditsSelection, "the ruling is the default")
        model.open()
        model.setSize(0.04, in: session)
        await click(model, CGPoint(x: 100, y: 60), frame, session)
        XCTAssertEqual(session.spots.count, 1)
        XCTAssertNil(model.selected, "a new spot is not left selected")
        let placed = session.document
        model.setSize(0.1, in: session)
        model.setFeather(5, in: session)
        model.setOpacity(40, in: session)
        model.setMode(.clone, in: session)
        await model.settled()
        XCTAssertEqual(session.document, placed, "the brush changes the next spot only")
        await click(model, CGPoint(x: 300, y: 210), frame, session)
        let next = try XCTUnwrap(session.spots[1])
        XCTAssertEqual(next.size, 0.1, accuracy: 1e-12)
        XCTAssertEqual(next.mode, .clone)
        XCTAssertEqual(try XCTUnwrap(session.spots[0]).size, 0.04, accuracy: 1e-12)
    }

    func testRulingSelectingASpotKeepsTheBrushAndASliderDragLeavesItAlone() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel()
        yes(try await session.perform("spot.add", params: #"{"mode":"clone","points":[[0.25,0.2]],"size":0.05,"feather":10,"opacity":60,"source":[0.2,0]}"#))
        model.setSize(0.02, in: session)
        await click(model, CGPoint(x: 100, y: 60), frame, session)
        XCTAssertEqual(model.selected, 0, "a click on a spot still selects it (Delete, Next source, a drag)")
        XCTAssertEqual(model.size, 0.02, accuracy: 1e-12, "the brush is not taken from the spot")
        XCTAssertEqual(model.mode, .heal)
        let before = session.document
        model.beginAdjust(in: session)
        model.setSize(0.08, in: session)
        model.endAdjust()
        await model.settled()
        XCTAssertEqual(session.document, before)
        XCTAssertEqual(model.selected, 0)
    }

    func testRulingEscapeLetsGoOfTheSelectionFirstThenClosesTheTool() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel()
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.2]],"size":0.05,"source":[0.1,0]}"#))
        model.open()
        await click(model, CGPoint(x: 100, y: 60), frame, session)
        XCTAssertEqual(model.selected, 0)
        XCTAssertTrue(model.escape())
        XCTAssertNil(model.selected)
        XCTAssertTrue(model.wanted, "the first Esc only lets go")
        XCTAssertTrue(model.escape())
        XCTAssertFalse(model.wanted, "the second Esc closes the tool")
        XCTAssertFalse(model.escape())
    }

    func testBeforeTheRulingEscapeWithASelectionClosesTheTool() async throws {
        let session = try await session(try blemish(), engine: try engine())
        let frame = try healFrame(session)
        let model = HealToolModel.before()
        yes(try await session.perform("spot.add", params: #"{"mode":"heal","points":[[0.25,0.2]],"size":0.05,"source":[0.1,0]}"#))
        model.open()
        await click(model, CGPoint(x: 100, y: 60), frame, session)
        XCTAssertEqual(model.selected, 0)
        XCTAssertTrue(model.escape())
        XCTAssertFalse(model.wanted)
    }
}
