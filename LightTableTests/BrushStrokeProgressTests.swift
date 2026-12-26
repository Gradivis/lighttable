//
//  BrushStrokeProgressTests.swift
//  LightTableTests
//
//  Neural brush, slice 2b: the stroke in progress that the brush UI forwards the pointer to. Esc and a lost window drop it,
//  the loupe holds still while it is down, and the engine toggle is remembered.
//

import CoreGraphics
import XCTest

@MainActor
final class BrushStrokeProgressTests: XCTestCase {
    private let picture = CGSize(width: 400, height: 300)

    func testAPressStartsAStrokeAndHoldsTheLoupeStill() {
        let model = HealToolModel(preferences: PreferencesStore(folder: nil))
        model.beginStroke(at: CGPoint(x: 0.5, y: 0.5), picture: picture)
        model.extendStroke(to: CGPoint(x: 0.6, y: 0.5))
        XCTAssertEqual(model.stroke?.points.count, 2)
        XCTAssertTrue(model.isDragging)
    }

    func testEscapeCancelsAStrokeInProgressBeforeAnythingElse() {
        let model = HealToolModel(preferences: PreferencesStore(folder: nil))
        model.open()
        model.beginStroke(at: CGPoint(x: 0.5, y: 0.5), picture: picture)
        XCTAssertTrue(model.escape())
        XCTAssertNil(model.stroke)
        XCTAssertFalse(model.isDragging)
        XCTAssertTrue(model.wanted, "the first Esc only cancels the stroke; the tool stays open")
    }

    func testALostWindowOrACloseDropsTheStroke() {
        let model = HealToolModel(preferences: PreferencesStore(folder: nil))
        model.beginStroke(at: CGPoint(x: 0.5, y: 0.5), picture: picture)
        model.focusLost()
        XCTAssertNil(model.stroke)
        model.beginStroke(at: CGPoint(x: 0.5, y: 0.5), picture: picture)
        model.close()
        XCTAssertNil(model.stroke)
        XCTAssertFalse(model.isDragging)
    }

    func testASecondPressDuringAStrokeDoesNotRestartIt() {
        let model = HealToolModel(preferences: PreferencesStore(folder: nil))
        model.beginStroke(at: CGPoint(x: 0.1, y: 0.1), picture: picture)
        model.beginStroke(at: CGPoint(x: 0.9, y: 0.9), picture: picture)
        XCTAssertEqual(model.stroke?.points, [CGPoint(x: 0.1, y: 0.1)])
    }

    func testTheEngineToggleIsRememberedForTheNextTool() {
        let store = PreferencesStore(folder: nil)
        let model = HealToolModel(preferences: store)
        XCTAssertEqual(model.brushEngine, .neural, "Neural is the default for the first stroke")
        model.setBrushEngine(.classic)
        XCTAssertEqual(model.brushEngine, .classic)
        XCTAssertEqual(HealToolModel(preferences: store).brushEngine, .classic)
    }
}
