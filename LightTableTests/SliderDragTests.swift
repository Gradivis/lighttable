//
//  SliderDragTests.swift
//  LightTableTests
//
//  PERF-F: a slider drag shows its own value, commits at most once per frame with the last value always landing, and
//  ends once whether released or cancelled, so a cancelled drag no longer leaves the session interacting (PERF-C).
//

import Foundation
import LightTableKit
import XCTest

final class SliderDragTests: XCTestCase {
    private let frame = SliderDrag.commitInterval

    func testTheFirstMoveCommitsAndTheHandleShowsItsOwnValue() {
        var drag = SliderDrag()
        XCTAssertFalse(drag.active)
        XCTAssertNil(drag.shown)
        XCTAssertEqual(drag.move(to: 0.3, at: 10), .commit(0.3))
        XCTAssertTrue(drag.active)
        XCTAssertEqual(drag.shown, 0.3)
    }

    func testMovesWithinAFrameAreHeldForOneTrailingCommitOfTheLatest() {
        var drag = SliderDrag()
        _ = drag.move(to: 0.1, at: 10)
        guard case .flushAfter(let delay) = drag.move(to: 0.2, at: 10 + frame / 4) else { return XCTFail("held") }
        XCTAssertEqual(delay, frame * 3 / 4, accuracy: 1e-9)
        XCTAssertEqual(drag.move(to: 0.25, at: 10 + frame / 2), .wait, "one trailing commit at a time")
        XCTAssertEqual(drag.shown, 0.25, "the handle follows every move")
        XCTAssertEqual(drag.flush(at: 10 + frame), 0.25)
        XCTAssertNil(drag.flush(at: 10 + frame), "nothing held twice")
    }

    func testAMoveAFrameLaterCommitsAtOnce() {
        var drag = SliderDrag()
        _ = drag.move(to: 0.1, at: 10)
        XCTAssertEqual(drag.move(to: 0.4, at: 10 + frame), .commit(0.4))
    }

    func testTheEndHandsOverAHeldValueAndEndsOnlyOnce() {
        var drag = SliderDrag()
        _ = drag.move(to: 0.1, at: 10)
        _ = drag.move(to: 0.2, at: 10.001)
        XCTAssertEqual(drag.end(), SliderDrag.Ending(last: 0.2))
        XCTAssertFalse(drag.active)
        XCTAssertNil(drag.end(), "released and cancelled both arrive: the second is nothing")
        XCTAssertNil(drag.flush(at: 11), "a trailing commit after the end commits nothing")
    }

    func testAnEndWithNothingHeldCommitsNothingMore() {
        var drag = SliderDrag()
        _ = drag.move(to: 0.1, at: 10)
        XCTAssertEqual(drag.end(), SliderDrag.Ending(last: nil))
    }

    func testAnEndWithoutADragIsNothing() {
        var drag = SliderDrag()
        XCTAssertNil(drag.end())
    }

    /// BATCH3B: a single click on the track is a move then an end: the value at the click lands once, one undo step.
    func testASingleClickCommitsItsValueOnce() {
        var drag = SliderDrag()
        let clicked = SliderScale.linear.value(atX: 75, width: 110, inset: 5, min: -100, max: 100, step: 1)
        XCTAssertEqual(drag.move(to: clicked, at: 10), .commit(clicked))
        XCTAssertEqual(drag.end(), SliderDrag.Ending(last: nil))
    }

    // BATCH3B: a click anywhere on the track sets the value under the pointer.
    func testTheValueUnderAClickFollowsTheTrack() {
        let scale = SliderScale.linear
        XCTAssertEqual(scale.value(atX: 5, width: 110, inset: 5, min: -100, max: 100, step: 1), -100, accuracy: 1e-9)
        XCTAssertEqual(scale.value(atX: 55, width: 110, inset: 5, min: -100, max: 100, step: 1), 0, accuracy: 1e-9)
        XCTAssertEqual(scale.value(atX: 80, width: 110, inset: 5, min: -100, max: 100, step: 1), 50, accuracy: 1e-9)
        XCTAssertEqual(scale.value(atX: 105, width: 110, inset: 5, min: -100, max: 100, step: 1), 100, accuracy: 1e-9)
    }

    func testAClickPastEitherEndClampsToTheRange() {
        let scale = SliderScale.linear
        XCTAssertEqual(scale.value(atX: 0, width: 110, inset: 5, min: 0, max: 100, step: 1), 0)
        XCTAssertEqual(scale.value(atX: 200, width: 110, inset: 5, min: 0, max: 100, step: 1), 100)
    }

    func testAClickOnALogTrackLandsOnAStep() {
        let value = SliderScale.logarithmic.value(atX: 55, width: 110, inset: 5, min: 2000, max: 50000, step: 50)
        XCTAssertEqual(value, 10000, accuracy: 1e-9, "the geometric middle of 2000...50000, on a 50 step")
        XCTAssertEqual(value.truncatingRemainder(dividingBy: 50), 0)
    }
}

/// The slider's calls against a real session, the way BasicTrackSlider and EditInspector's row make them.
@MainActor
final class SliderDragSessionTests: XCTestCase {
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
    ])
    private var exposure: Control { catalogue["light.exposure"]! }

    private func session() async throws -> EditSession {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableSliderDragTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        let opened = try await EditSessions().open(raw, catalogue: catalogue, environment: FakeEditBridge().environment) { true }
        return try XCTUnwrap(opened)
    }

    private func send(_ move: SliderDrag.Move, to session: EditSession) {
        if case .commit(let value) = move { session.edit(gesture: exposure.id) { $0.set(exposure, to: value) } }
    }

    /// A cancelled drag (no onEnded) ends through the same `end()`: the held value lands and the session stops interacting.
    func testACancelledDragLandsItsLastValueAndEndsInteracting() async throws {
        let session = try await session()
        var drag = SliderDrag()
        send(drag.move(to: 1, at: 10), to: session)
        send(drag.move(to: 1.5, at: 10.001), to: session)
        XCTAssertTrue(session.interacting)
        XCTAssertEqual(session.edits.value(exposure), 1, "held within the frame")

        let ending = try XCTUnwrap(drag.end())
        if let last = ending.last { session.edit(gesture: exposure.id) { $0.set(exposure, to: last) } }
        session.endGesture()
        XCTAssertFalse(session.interacting)
        XCTAssertEqual(session.edits.value(exposure), 1.5)
        XCTAssertNil(drag.end(), "the onEnded that may still come ends nothing")

        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.canUndo, "the whole drag is one step")
    }
}
