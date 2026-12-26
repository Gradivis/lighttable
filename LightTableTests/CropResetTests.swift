//
//  CropResetTests.swift
//  LightTableTests
//
//  Crop slice (a) step 2b: Reset clears the crop rectangle, the straighten angle, the aspect lock and (the decision,
//  2026-11-22) the flips, by sending `crop.reset`, and leaves the rotation. Fake engine whose document has all of them;
//  every file is in this run's own temporary folder.
//

import LightTableKit
import XCTest

/// A stand-in engine that knows the crop commands Reset uses, over a document with a rect, angle, lock, flips and rotation.
final class FakeCropEngine: @unchecked Sendable {
    // @unchecked: the log is behind the lock.
    private let lock = NSLock()
    private var _commands: [String] = []
    var commands: [String] { lock.withLock { _commands } }
    private var _params: [String] = []
    /// The parameters of each command, in the order sent.
    var params: [String] { lock.withLock { _params } }
    /// Slows every command, so a test can act while one is on its way.
    var delay: Duration?
    /// Why crop commands are refused (nil: they are not).
    var refusal: String?

    static let opened: [String: Any] = [
        "orientation": "Rotate90",
        "crop": ["flip_h": true, "flip_v": false, "aspect": [4, 5],
                 "geometry": ["angle": 7.5, "rect": ["x0": 0.1, "y0": 0.2, "x1": 0.7, "y1": 0.9]]] as [String: Any],
    ]

    private func apply(_ command: EditSession.EngineCommand, to document: inout [String: Any]) {
        var crop = document["crop"] as? [String: Any] ?? [:]
        var geometry = crop["geometry"] as? [String: Any] ?? [:]
        let params = (try? JSONSerialization.jsonObject(with: Data(command.params.utf8))) as? [String: Any] ?? [:]
        switch command.id {
        case "crop.set":
            if let rect = params["rect"] as? [Double], rect.count == 4 { geometry["rect"] = ["x0": rect[0], "y0": rect[1], "x1": rect[2], "y1": rect[3]] }
            if let angle = params["angle"] as? Double { geometry["angle"] = angle }
            crop["geometry"] = geometry
        case "crop.drag":
            if let to = params["to"] as? [Double], let x = to.first {
                var rect = geometry["rect"] as? [String: Double] ?? [:]
                rect["x1"] = x
                geometry["rect"] = rect
                crop["geometry"] = geometry
            }
        case "crop.aspect":
            switch params["aspect"] as? String {
            case "free": crop["aspect"] = nil
            case "toggle": crop["aspect"] = crop["aspect"] == nil ? ([600_000, 400_000] as Any) : nil
            case "current", "original": crop["aspect"] = [600_000, 400_000]
            case let named?:
                let parts = named.split(separator: "x").compactMap { Int($0) }
                if parts.count == 2 { crop["aspect"] = parts.map { $0 * 100 } }
            case nil: break
            }
        case "crop.rotateAspect":
            if let pair = crop["aspect"] as? [Int], pair.count == 2 {
                crop["aspect"] = [pair[1], pair[0]]
            } else if var rect = geometry["rect"] as? [String: Double] {
                // No lock: the engine still refits the rect to its swapped shape about its centre.
                let (w, h) = (rect["x1", default: 1] - rect["x0", default: 0], rect["y1", default: 1] - rect["y0", default: 0])
                let (cx, cy) = ((rect["x0", default: 0] + rect["x1", default: 1]) / 2, (rect["y0", default: 0] + rect["y1", default: 1]) / 2)
                rect = ["x0": cx - h / 2, "x1": cx + h / 2, "y0": cy - w / 2, "y1": cy + w / 2]
                geometry["rect"] = rect
                crop["geometry"] = geometry
            }
        case "crop.straighten":
            if let angle = params["angle"] as? Double { geometry["angle"] = angle }
            crop["geometry"] = geometry
        case "crop.reset":
            crop = [:]
        default: break
        }
        document["crop"] = crop
    }

    var environment: EditSession.Environment {
        let start = EditState.canonical(Self.opened)!
        let refusal = refusal
        var made = EditSession.Environment(settings: { _, edits in edits.document ?? start },
                                       base: { _ in [:] }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, idle: .seconds(600),
                                       document: { _ in start },
                                       develop: { [self] _, edits, command in
            var document = (try? JSONSerialization.jsonObject(with: Data((edits.document ?? start).utf8))) as? [String: Any] ?? [:]
            if let command {
                lock.withLock { _commands.append(command.id); _params.append(command.params) }
                apply(command, to: &document)
                if let delay { try await Task.sleep(for: delay) }
            }
            return .init(document: EditState.canonical(document)!, controls: [:])
        })
        made.cropRefusal = { _, _, _ in refusal }
        return made
    }
}

@MainActor
final class CropResetTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableCropResetTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func open(_ engine: FakeCropEngine) async throws -> EditSession {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: raw.deletingPathExtension().appendingPathExtension("xmp"))
        let opened = try await EditSession.open(raw, catalogue: ControlCatalogue([]), environment: engine.environment) { true }
        return try XCTUnwrap(opened)
    }

    private func object(_ session: EditSession) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(session.document).utf8)) as? [String: Any])
    }

    func testResetClearsTheRectAngleLockAndFlipsButNotTheRotationAsOneUndoStep() async throws {
        let engine = FakeCropEngine()
        let session = try await open(engine)
        let before = try XCTUnwrap(session.document)
        XCTAssertTrue(EditSession.resetAlsoClearsFlips, "The user's ruling, 2026-11-22: Reset clears the flips")
        let changed = try await session.resetCrop()
        XCTAssertTrue(changed)
        XCTAssertEqual(engine.commands, ["crop.reset"], "the engine's own reset, which clears the flips")
        let document = try object(session)
        let crop = document["crop"] as? [String: Any] ?? [:]
        XCTAssertNil(crop["aspect"], "the lock is free")
        XCTAssertNotEqual(crop["flip_h"] as? Bool, true, "the flips are cleared")
        XCTAssertNotEqual(crop["flip_v"] as? Bool, true)
        XCTAssertTrue(CropFrame.isUncropped(session.document), "nothing left for Reset to do")
        XCTAssertEqual(document["orientation"] as? String, "Rotate90", "the rotation stays")
        XCTAssertFalse(session.commandGestureIsOpen)

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.document, before, "one undo restores everything")
        XCTAssertFalse(session.canUndo, "Reset was one step")
        XCTAssertTrue(session.redo())
        XCTAssertEqual(try object(session)["orientation"] as? String, "Rotate90")
    }

    func testResetOfAPhotoWithNothingToResetChangesNothing() async throws {
        let engine = FakeCropEngine()
        let session = try await open(engine)
        _ = try await session.resetCrop()
        let again = try await session.resetCrop()
        XCTAssertFalse(again, "already reset")
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.canUndo)
    }
}

@MainActor
final class CropToolModelTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableCropToolTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func open(_ name: String = "IMG_0001") async throws -> EditSession {
        let raw = folder.appending(path: "\(name).CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: raw.deletingPathExtension().appendingPathExtension("xmp"))
        let opened = try await EditSession.open(raw, catalogue: ControlCatalogue([]), environment: FakeCropEngine().environment) { true }
        return try XCTUnwrap(opened)
    }

    private func dragging(_ model: CropToolModel, _ session: EditSession) async -> CropDragDriver {
        let driver = model.driver(for: session)
        driver.begin(handle: "right", at: CGPoint(x: 0.7, y: 0.5))
        driver.move(to: CGPoint(x: 0.9, y: 0.5))
        await driver.settled()
        return driver
    }

    func testClosingTheToolEndsTheDragWhereItIs() async throws {
        let session = try await open()
        let model = CropToolModel()
        model.open()
        let driver = await dragging(model, session)
        XCTAssertTrue(session.commandGestureIsOpen)
        model.close()
        await driver.settled()
        XCTAssertFalse(model.wanted)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertTrue(session.canUndo, "kept, as one step")
    }

    func testLosingFocusEndsTheDragButLeavesTheToolOpen() async throws {
        let session = try await open()
        let model = CropToolModel()
        model.open()
        let driver = await dragging(model, session)
        model.focusLost()
        await driver.settled()
        XCTAssertTrue(model.wanted)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertFalse(model.isDragging)
    }

    func testEscCancelsADragFirstThenClosesTheToolThenIsLeftAlone() async throws {
        let session = try await open()
        let before = session.document
        let model = CropToolModel()
        model.open()
        _ = await dragging(model, session)
        XCTAssertTrue(model.escape(), "the drag is cancelled")
        XCTAssertTrue(model.wanted, "the tool stays")
        XCTAssertEqual(session.document, before)
        XCTAssertFalse(session.canUndo)
        XCTAssertTrue(model.escape(), "no drag: the tool closes")
        XCTAssertFalse(model.wanted)
        XCTAssertFalse(model.escape(), "nothing for Esc to do: the loupe's own Esc follows")
    }

    func testAnotherPhotoGetsItsOwnDriverAndEndsTheOldDrag() async throws {
        let first = try await open("IMG_0001")
        let second = try await open("IMG_0002")
        let model = CropToolModel()
        let driver = await dragging(model, first)
        XCTAssertTrue(model.driver(for: first) === driver, "the same photo keeps its driver")
        let other = model.driver(for: second)
        XCTAssertFalse(other === driver)
        XCTAssertFalse(first.commandGestureIsOpen, "the old photo's drag ended")
    }

    func testTheToolStatesAndTheirWords() async throws {
        let session = try await open()
        XCTAssertEqual(CropToolState.of(session), .checking, "until the read lands")
        _ = await session.settledCropRefusal()
        XCTAssertEqual(CropToolState.of(session), .ready)
        XCTAssertNil(CropToolState.ready.message)
        XCTAssertEqual(CropToolState.refused("x").message, "x")
        XCTAssertEqual(CropToolState.checking.message, EditWords.cropChecking)
        XCTAssertEqual(CropToolState.unavailable.message, EditWords.cropUnavailable)
    }
}
