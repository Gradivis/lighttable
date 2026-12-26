//
//  CropApplyTests.swift
//  LightTableTests
//
//  Crop Apply (Enter): closes the tool, keeps every crop edit, and does nothing when the tool is not open.
//  Fake engine; every file is in this run's own temporary folder.
//

import LightTableKit
import XCTest

@MainActor
final class CropApplyTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableCropApplyTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func open() async throws -> EditSession {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: raw.deletingPathExtension().appendingPathExtension("xmp"))
        let opened = try await EditSession.open(raw, catalogue: ControlCatalogue([]), environment: FakeCropEngine().environment) { true }
        return try XCTUnwrap(opened)
    }

    func testApplyWithTheToolOpenClosesItAndReturnsTrue() {
        let model = CropToolModel()
        model.open()
        XCTAssertTrue(model.apply())
        XCTAssertFalse(model.wanted)
    }

    func testApplyWithTheToolClosedReturnsFalseAndChangesNothing() {
        let model = CropToolModel()
        model.levelMode = true
        XCTAssertFalse(model.apply())
        XCTAssertFalse(model.wanted)
        XCTAssertTrue(model.levelMode, "untouched")
    }

    func testApplyMidDragEndsTheDragAndKeepsTheCrop() async throws {
        let session = try await open()
        let model = CropToolModel()
        model.open()
        let driver = model.driver(for: session)
        driver.begin(handle: "right", at: CGPoint(x: 0.7, y: 0.5))
        driver.move(to: CGPoint(x: 0.9, y: 0.5))
        await driver.settled()
        XCTAssertTrue(model.isDragging)
        let dragged = session.document
        XCTAssertTrue(model.apply())
        await driver.settled()
        XCTAssertFalse(model.isDragging)
        XCTAssertFalse(model.wanted)
        XCTAssertFalse(session.commandGestureIsOpen)
        XCTAssertTrue(session.canUndo, "the drag is kept, as one step")
        XCTAssertEqual(session.document, dragged, "the crop set by the drag is still in the document")
    }

    func testApplyTwiceIsHarmless() async throws {
        let session = try await open()
        let model = CropToolModel()
        model.open()
        XCTAssertTrue(model.apply())
        let after = session.document
        XCTAssertFalse(model.apply())
        XCTAssertFalse(model.wanted)
        XCTAssertEqual(session.document, after)
    }
}
