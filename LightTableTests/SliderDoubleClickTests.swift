//
//  SliderDoubleClickTests.swift
//  LightTableTests
//
//  A double-click on a native slider's track resets the control as one undo step, the first click's jump taken back.
//

import LightTableKit
import XCTest

final class SliderDoubleClickTests: XCTestCase {
    /// Drives the presses the way ControlSliderRow does, against a real undo history keyed by the control.
    private struct Row {
        var clicks = SliderDoubleClick()
        var history = UndoHistory(10.0)
        let resetTarget = 0.0

        mutating func press(clickCount: Int, sends: [Double]) {
            if case .reset(let restore) = clicks.begin(clickCount: clickCount, value: history.current) {
                if let restore { history.apply(gesture: "c") { $0 = restore } }
                history.endGesture()
                history.apply { $0 = resetTarget }
            }
            for value in sends where clicks.passes() { history.apply(gesture: "c") { $0 = value } }
            switch clicks.end() {
            case .now: history.endGesture()
            case .later: break
            }
        }
    }

    func testDoubleClickOnTheTrackResetsAsOneUndoStep() {
        var row = Row()
        row.press(clickCount: 1, sends: [42])
        XCTAssertEqual(row.history.current, 42, "the native slider jumps to the first click")
        row.press(clickCount: 2, sends: [42])
        XCTAssertEqual(row.history.current, 0, "the second press sends nothing past the reset")
        XCTAssertTrue(row.history.undo())
        XCTAssertEqual(row.history.current, 10, "one undo goes back to before the double-click")
        XCTAssertFalse(row.history.canUndo)
    }

    func testDoubleClickOnTheThumbThatDoesNotMoveIsStillOneStep() {
        var row = Row()
        row.press(clickCount: 1, sends: [10])
        row.press(clickCount: 2, sends: [10])
        XCTAssertEqual(row.history.current, 0)
        XCTAssertTrue(row.history.undo())
        XCTAssertEqual(row.history.current, 10)
        XCTAssertFalse(row.history.canUndo)
    }

    func testASingleClickEndsAfterTheIntervalAndADragEndsAtOnce() {
        var clicks = SliderDoubleClick()
        XCTAssertEqual(clicks.begin(clickCount: 1, value: 0), .normal)
        XCTAssertTrue(clicks.passes())
        guard case .later(let generation) = clicks.end() else { return XCTFail("a click's end waits") }
        XCTAssertTrue(clicks.expire(generation: generation))
        XCTAssertFalse(clicks.expire(generation: generation), "ended once")

        XCTAssertEqual(clicks.begin(clickCount: 1, value: 0), .normal)
        XCTAssertTrue(clicks.passes())
        XCTAssertTrue(clicks.passes())
        XCTAssertEqual(clicks.end(), .now)
    }

    func testAStaleTimerDoesNotEndALaterClick() {
        var clicks = SliderDoubleClick()
        _ = clicks.begin(clickCount: 1, value: 0)
        guard case .later(let first) = clicks.end() else { return XCTFail() }
        _ = clicks.begin(clickCount: 2, value: 0)
        XCTAssertEqual(clicks.end(), .now)
        XCTAssertFalse(clicks.expire(generation: first), "the double-click already ended it")
    }
}
