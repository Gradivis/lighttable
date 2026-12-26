//
//  LoupeCursorTests.swift
//  LightTableTests
//
//  The magnifier pointer over the large picture says what a click does.
//

import XCTest
import LightTableKit

final class LoupeCursorTests: XCTestCase {
    func testAtFitAPictureThatCanZoomShowsZoomIn() {
        XCTAssertEqual(LoupeCursor.of(zoomed: false, canZoom: true, toolShown: false, dragging: false), .zoomIn)
    }

    func testZoomedShowsZoomOutUntilADragStarts() {
        XCTAssertEqual(LoupeCursor.of(zoomed: true, canZoom: true, toolShown: false, dragging: false), .zoomOut)
        XCTAssertEqual(LoupeCursor.of(zoomed: true, canZoom: true, toolShown: false, dragging: true), .normal)
    }

    func testNothingToZoomIntoShowsTheArrow() {
        XCTAssertEqual(LoupeCursor.of(zoomed: false, canZoom: false, toolShown: false, dragging: false), .normal)
    }

    func testTheCropOrHealToolKeepsItsOwnPointer() {
        XCTAssertEqual(LoupeCursor.of(zoomed: false, canZoom: true, toolShown: true, dragging: false), .normal)
        XCTAssertEqual(LoupeCursor.of(zoomed: true, canZoom: true, toolShown: true, dragging: false), .normal)
    }
}
