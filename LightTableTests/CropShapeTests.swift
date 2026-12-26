//
//  CropShapeTests.swift
//  LightTableTests
//
//  Crop slice (b): the aspect menu and lock, rotate-aspect, the straighten line-drag (one perform on release, Esc as one
//  undo step, the same refusal gate as every crop command), and that Reset is untouched by all of it. A fake engine
//  (FakeCropEngine, CropResetTests.swift); every file is in this run's own temporary folder.
//

import LightTableKit
import XCTest

@MainActor
final class CropShapeTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableCropShapeTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func open(_ engine: FakeCropEngine) async throws -> EditSession {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: raw.deletingPathExtension().appendingPathExtension("xmp"))
        let opened = try await EditSession.open(raw, catalogue: ControlCatalogue([]), environment: engine.environment) { true }
        return try XCTUnwrap(opened)
    }

    private func lock(_ session: EditSession) -> [Int]? {
        CropFrame.shapeLock(of: session.document).map { [$0.w, $0.h] }
    }

    private func angle(_ session: EditSession) -> Double? {
        let object = session.document.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
        return (((object?["crop"] as? [String: Any])?["geometry"] as? [String: Any])?["angle"] as? NSNumber)?.doubleValue
    }

    // MARK: Aspect menu, lock, rotate

    func testTheMenuOffersTheTenChoicesInOrder() {
        XCTAssertEqual(CropShape.allCases.map(\.param),
                       ["original", "free", "1x1", "4x5", "5x7", "2x3", "4x3", "16x9", "16x10", "current"])
    }

    func testEachPickIsOneCropAspectPerformAndOneUndoStep() async throws {
        for shape in CropShape.allCases {
            let engine = FakeCropEngine()
            let session = try await open(engine)
            let before = try XCTUnwrap(session.document)
            let changed = try await session.pickShape(shape)
            XCTAssertEqual(engine.commands, ["crop.aspect"], shape.param)
            XCTAssertEqual(engine.params, [#"{"aspect":"\#(shape.param)"}"#])
            if let (w, h) = shape.ratio {
                XCTAssertEqual(lock(session), [w * 100, h * 100], "the engine stores a named ratio times 100")
                XCTAssertTrue(changed)
                XCTAssertTrue(shape.isShown(for: CropFrame.shapeLock(of: session.document)), "the menu ticks it")
            }
            if shape == .free { XCTAssertNil(lock(session)) }
            XCTAssertTrue(session.undo() == changed, shape.param)
            XCTAssertEqual(session.document, before, "one undo puts the document back: \(shape.param)")
            XCTAssertFalse(session.canUndo, "one step: \(shape.param)")
        }
    }

    func testTheMenuTicksWhatTheDocumentHolds() {
        XCTAssertTrue(CropShape.free.isShown(for: nil))
        XCTAssertFalse(CropShape.fourFive.isShown(for: nil))
        XCTAssertTrue(CropShape.fourFive.isShown(for: (4, 5)), "as given")
        XCTAssertTrue(CropShape.fourFive.isShown(for: (5, 4)), "turned")
        XCTAssertFalse(CropShape.fourFive.isShown(for: (3, 2)))
        XCTAssertFalse(CropShape.free.isShown(for: (4, 5)))
        XCTAssertFalse(CropShape.original.isShown(for: (3, 2)), "an action, not a state")
        XCTAssertTrue(CropShape.fourFive.isShown(for: (400, 500)), "the engine's scale")
        XCTAssertTrue(CropShape.sixteenTen.isShown(for: (800, 500)), "16x10 is 8:5, whatever the scale")
        XCTAssertFalse(CropShape.fourFive.isShown(for: (600_000, 400_000)))
        XCTAssertEqual(CropShape.readout(for: (400, 500)), "4:5")
        XCTAssertEqual(CropShape.readout(for: (4, 5)), "4:5")
        XCTAssertEqual(CropShape.readout(for: (500, 400)), "5:4", "as stored: the engine's order follows the crop")
        XCTAssertEqual(CropShape.readout(for: (600_000, 400_000)), "3:2", "a pixel size times 100 that reduces small")
        XCTAssertEqual(CropShape.readout(for: (612_300, 400_000)), "1.53", "large reduced numbers read as a decimal")
        XCTAssertEqual(CropShape.readout(for: nil), EditWords.cropShapeFree)
        XCTAssertNil(CropFrame.shapeLock(of: nil))
        XCTAssertNil(CropFrame.shapeLock(of: #"{"crop":{"aspect":null}}"#))
        XCTAssertNil(CropFrame.shapeLock(of: #"{"crop":{"aspect":[0,5]}}"#))
        XCTAssertEqual(CropFrame.shapeLock(of: #"{"crop":{"aspect":[16,9]}}"#)?.h, 9)
    }

    func testTheLockSwitchIsOnePerformFromTheDocumentAndUndoes() async throws {
        let engine = FakeCropEngine()
        let session = try await open(engine)
        XCTAssertEqual(lock(session), [4, 5], "locked as opened")
        try await session.toggleShapeLock()
        XCTAssertEqual(engine.params, [#"{"aspect":"toggle"}"#])
        XCTAssertNil(lock(session), "free")
        try await session.toggleShapeLock()
        XCTAssertNotNil(lock(session))
        XCTAssertTrue(session.undo())
        XCTAssertNil(lock(session), "the lock is part of the undo state")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(lock(session), [4, 5])
        XCTAssertFalse(session.canUndo)
    }

    func testRotateAspectSwapsTheLockAsOneStep() async throws {
        let engine = FakeCropEngine()
        let session = try await open(engine)
        try await session.rotateShape()
        XCTAssertEqual(engine.commands, ["crop.rotateAspect"])
        XCTAssertEqual(lock(session), [5, 4])
        XCTAssertTrue(session.undo())
        XCTAssertEqual(lock(session), [4, 5])
        XCTAssertFalse(session.canUndo)
    }

    func testTheSwapKeyAndTheSwapButtonAreTheSameOneStepEvenWithAFreeLock() async throws {
        XCTAssertEqual(CropToolModel.swapKey, "x")
        let engine = FakeCropEngine()
        let session = try await open(engine)
        try await session.pickShape(.free)
        XCTAssertNil(lock(session))
        let freed = try XCTUnwrap(session.document)
        CropToolModel.swapShape(session)
        for _ in 0..<200 where engine.commands.last != "crop.rotateAspect" { try await Task.sleep(for: .milliseconds(5)) }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(engine.commands, ["crop.aspect", "crop.rotateAspect"], "sent with no lock too")
        XCTAssertNotEqual(session.document, freed, "the engine refits the free rect")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, freed, "one step")
        XCTAssertTrue(session.undo(), "the pick is its own step")
        XCTAssertFalse(session.canUndo)
    }

    func testTheShapeCommandsAreRefusedLikeEveryCropCommand() async throws {
        let engine = FakeCropEngine()
        engine.refusal = "refused for the test"
        let session = try await open(engine)
        let before = session.document
        let runs: [() async throws -> Bool] = [{ try await session.pickShape(.fourThree) }, { try await session.toggleShapeLock() }, { try await session.rotateShape() }]
        for run in runs {
            do {
                _ = try await run()
                XCTFail("must be refused")
            } catch let refused as EditSession.CropRefused {
                XCTAssertEqual(refused.reason, "refused for the test")
            }
        }
        XCTAssertEqual(engine.commands, [], "the engine was never called")
        XCTAssertEqual(session.document, before)
        XCTAssertFalse(session.canUndo)
    }

    // MARK: Reset is as it was

    func testResetAfterAnAspectPickIsOneMoreStepAndTheSamePair() async throws {
        for shape in [CropShape.fourThree, .free, .current] {
            let engine = FakeCropEngine()
            let session = try await open(engine)
            try await session.pickShape(shape)
            let picked = try XCTUnwrap(session.document)
            let changed = try await session.resetCrop()
            XCTAssertTrue(changed)
            XCTAssertEqual(engine.commands.last, "crop.reset", "Reset clears the flips too")
            XCTAssertEqual(engine.params.last, "{}", "byte for byte")
            XCTAssertNil(lock(session))
            XCTAssertTrue(session.undo())
            XCTAssertEqual(session.document, picked, "Reset was exactly ONE step after the pick: \(shape.param)")
            XCTAssertTrue(session.canUndo, "the pick is still its own step")
            XCTAssertTrue(session.undo())
            XCTAssertFalse(session.canUndo)
        }
    }

    // MARK: The line maths

    private let picture = CGSize(width: 1000, height: 500)

    private func frame(angle: Double = 0) throws -> CropFrame {
        let document = #"{"orientation":"Normal","crop":{"geometry":{"rect":{"x0":0,"y0":0,"x1":1,"y1":1},"angle":\#(angle)},"flip_h":false,"flip_v":false}}"#
        return try XCTUnwrap(CropFrame(document: document, picture: picture, in: CGRect(origin: .zero, size: picture)))
    }

    /// The line drawn on the unturned picture (screen = oriented pixels here), through the frame's own pointer maths.
    private func level(_ frame: CropFrame, _ p: CGPoint, _ q: CGPoint) throws -> Double {
        try XCTUnwrap(frame.levelAngle(from: frame.straightened(fromScreen: p), to: frame.straightened(fromScreen: q)))
    }

    func testTheAngleItAsksForLevelsTheLineThroughTheEnginesOwnMaths() throws {
        let lines: [(CGPoint, CGPoint)] = [
            (CGPoint(x: 100, y: 250), CGPoint(x: 900, y: 300)),
            (CGPoint(x: 900, y: 300), CGPoint(x: 100, y: 250)),
            (CGPoint(x: 100, y: 300), CGPoint(x: 900, y: 240)),
        ]
        for start in [0.0, 5.0, -12.5] {
            let current = try frame(angle: start)
            for (p, q) in lines {
                let asked = try level(current, p, q)
                let turned = EditGeometry(source: picture, angle: asked)
                let (a, b) = (turned.straightened(fromOriented: p), turned.straightened(fromOriented: q))
                XCTAssertEqual(a.y, b.y, accuracy: 0.2, "level at \(asked) from \(start)")
            }
        }
        XCTAssertEqual(try level(try frame(), CGPoint(x: 100, y: 250), CGPoint(x: 900, y: 300)), -3.58, accuracy: 0.011, "clockwise positive: a line sloping down to the right is turned anticlockwise")
    }

    func testANearVerticalLineIsMadeUpright() throws {
        let (p, q) = (CGPoint(x: 400, y: 50), CGPoint(x: 430, y: 450))
        let asked = try level(try frame(), p, q)
        let turned = EditGeometry(source: picture, angle: asked)
        XCTAssertEqual(turned.straightened(fromOriented: p).x, turned.straightened(fromOriented: q).x, accuracy: 0.2)
        XCTAssertLessThanOrEqual(abs(asked), 45)
    }

    func testALineWithNoLengthAsksForNothing() throws {
        let current = try frame()
        XCTAssertNil(current.levelAngle(from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.5, y: 0.5)))
    }

    // MARK: The line-drag

    private func drawn(_ session: EditSession, _ driver: LevelLineDriver, _ current: CropFrame) -> (CGPoint, CGPoint) {
        let (p, q) = (CGPoint(x: 100, y: 250), CGPoint(x: 900, y: 300))
        driver.begin()
        for step in 1...8 {
            let t = Double(step) / 8
            driver.update(from: p, to: CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t))
        }
        return (current.straightened(fromScreen: p), current.straightened(fromScreen: q))
    }

    func testACommittedLineIsExactlyOneStraightenPerformAndOneUndoStep() async throws {
        let engine = FakeCropEngine()
        let session = try await open(engine)
        let before = try XCTUnwrap(session.document)
        let driver = LevelLineDriver(session: session)
        let current = try frame()
        let (a, b) = drawn(session, driver, current)
        XCTAssertEqual(engine.commands, [], "nothing is sent while the line is drawn")
        XCTAssertTrue(driver.isDragging)
        XCTAssertNotNil(driver.line)
        let changed = await driver.end(from: a, to: b, in: current)
        XCTAssertTrue(changed)
        XCTAssertEqual(engine.commands, ["crop.straighten"], "one perform on release")
        XCTAssertEqual(try XCTUnwrap(angle(session)), try level(current, CGPoint(x: 100, y: 250), CGPoint(x: 900, y: 300)), accuracy: 1e-9)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertFalse(driver.isDragging)
        XCTAssertNil(driver.line)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before, "exactly one step")
        XCTAssertFalse(session.canUndo)
    }

    func testACancelledLineLeavesNoUndoStepAndCallsNoEngine() async throws {
        let engine = FakeCropEngine()
        let session = try await open(engine)
        let before = session.document
        let driver = LevelLineDriver(session: session)
        _ = drawn(session, driver, try frame())
        XCTAssertTrue(session.commandGestureIsOpen)
        driver.cancel()
        XCTAssertEqual(engine.commands, [], "no engine call")
        XCTAssertEqual(session.document, before)
        XCTAssertFalse(session.canUndo, "no undo step")
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertFalse(driver.isDragging)
        XCTAssertNil(driver.line)
    }

    func testEscThroughTheToolCancelsALineFirst() async throws {
        let engine = FakeCropEngine()
        let session = try await open(engine)
        let model = CropToolModel()
        model.open()
        model.levelMode = true
        let driver = model.levelDriver(for: session)
        _ = drawn(session, driver, try frame())
        XCTAssertTrue(model.escape(), "the line is cancelled")
        XCTAssertTrue(model.wanted, "the tool stays")
        XCTAssertFalse(session.canUndo)
        XCTAssertEqual(engine.commands, [])
        XCTAssertTrue(model.escape(), "then the tool closes")
        XCTAssertFalse(model.wanted)
        XCTAssertFalse(model.levelMode, "and level mode ends with it")
    }

    func testEscWhileTheReleasesPerformIsStillOnItsWayPutsTheStateBack() async throws {
        let engine = FakeCropEngine()
        engine.delay = .milliseconds(300)
        let session = try await open(engine)
        let before = session.document
        let driver = LevelLineDriver(session: session)
        let current = try frame()
        let (a, b) = drawn(session, driver, current)
        let release = Task { await driver.end(from: a, to: b, in: current) }
        for _ in 0..<200 where engine.commands.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(engine.commands, ["crop.straighten"], "the perform is on its way")
        driver.cancel()
        let changed = await release.value
        XCTAssertFalse(changed, "its answer counts for nothing")
        XCTAssertEqual(session.document, before)
        XCTAssertFalse(session.canUndo, "no step")
        XCTAssertFalse(session.commandGestureIsOpen)
    }

    func testAClickOrATinyLineChangesNothing() async throws {
        let engine = FakeCropEngine()
        let session = try await open(engine)
        let driver = LevelLineDriver(session: session)
        let current = try frame()
        driver.begin()
        let a = current.straightened(fromScreen: CGPoint(x: 500, y: 250))
        let tiny = current.straightened(fromScreen: CGPoint(x: 505, y: 251))
        let changed = await driver.end(from: a, to: tiny, in: current)
        XCTAssertFalse(changed)
        XCTAssertEqual(engine.commands, [])
        XCTAssertFalse(session.canUndo)
        XCTAssertFalse(session.commandGestureIsOpen)
    }

    // MARK: SR1, the straighten ruler

    func testTheRulerTurnsThePhotoAsItIsDraggedAndIsOneUndoStepInTheRealSession() async throws {
        let engine = FakeCropEngine()
        let session = try await open(engine)
        let before = try XCTUnwrap(session.document)
        let driver = LevelLineDriver(session: session)
        let start = try frame()
        let (p, q) = (CGPoint(x: 100, y: 250), CGPoint(x: 900, y: 300))
        driver.begin(live: true)
        for step in 1...8 {
            let t = Double(step) / 8
            driver.update(from: p, to: CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t), in: start)
            for _ in 0..<200 where engine.commands.count < 1 { try await Task.sleep(for: .milliseconds(5)) }
        }
        XCTAssertTrue(engine.commands.contains("crop.straighten"), "the angle is sent while the ruler is dragged")
        XCTAssertTrue(session.commandGestureIsOpen)
        let changed = await driver.end(from: start.straightened(fromScreen: p), to: start.straightened(fromScreen: q), in: start)
        XCTAssertTrue(changed)
        XCTAssertEqual(try XCTUnwrap(angle(session)), try level(start, p, q), accuracy: 1e-9, "it ends where Level would")
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before, "the whole drag was exactly one step")
        XCTAssertFalse(session.canUndo)
    }

    func testEscOnTheRulerPutsBackTheStateBeforeTheDrag() async throws {
        let engine = FakeCropEngine()
        let session = try await open(engine)
        let before = session.document
        let model = CropToolModel()
        model.open()
        model.rulerMode = true
        let driver = model.levelDriver(for: session)
        let start = try frame()
        driver.begin(live: true)
        driver.update(from: CGPoint(x: 100, y: 250), to: CGPoint(x: 900, y: 300), in: start)
        for _ in 0..<200 where session.document == before { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotEqual(session.document, before, "turned live")
        XCTAssertTrue(model.escape())
        XCTAssertEqual(session.document, before)
        XCTAssertFalse(session.canUndo)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertTrue(model.escape(), "then the tool closes")
        XCTAssertFalse(model.rulerMode, "and the ruler is put away with it")
    }

    func testTheLineDragGoesThroughTheSameRefusalGate() async throws {
        let engine = FakeCropEngine()
        engine.refusal = "refused for the test"
        let session = try await open(engine)
        let before = session.document

        do {
            _ = try await session.straighten(to: 3)
            XCTFail("a straighten must be refused")
        } catch let refused as EditSession.CropRefused {
            XCTAssertEqual(refused.reason, "refused for the test")
        }

        let driver = LevelLineDriver(session: session)
        let current = try frame()
        let (a, b) = drawn(session, driver, current)
        let changed = await driver.end(from: a, to: b, in: current)
        XCTAssertFalse(changed)
        XCTAssertEqual(engine.commands, [], "the engine was never called")
        XCTAssertEqual(session.document, before)
        XCTAssertFalse(session.canUndo)
        XCTAssertFalse(session.commandGestureIsOpen, "the gesture is ended even when refused")
        XCTAssertFalse(driver.isDragging)
    }
}
