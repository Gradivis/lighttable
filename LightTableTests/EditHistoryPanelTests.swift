//
//  EditHistoryPanelTests.swift
//  LightTableTests
//
//  H1: the History panel. UndoHistory's steps and jumps (made of its own undo and redo, so nothing is ever dropped),
//  and the panel's rows: a short label per step from the difference of two snapshots, newest first.
//

import LightTableKit
import XCTest

final class EditHistoryPanelTests: XCTestCase {
    private func hpHistory(_ values: [Int]) -> UndoHistory<Int> {
        var history = UndoHistory(values[0])
        for value in values.dropFirst() { history.apply { $0 = value } }
        return history
    }

    // MARK: UndoHistory steps and jumps

    func testStepsAreOldestFirstWithTheCurrentOneMarked() {
        var history = hpHistory([0, 1, 2, 3])
        XCTAssertEqual(history.steps, [0, 1, 2, 3])
        XCTAssertEqual(history.currentIndex, 3)
        history.undo()
        XCTAssertEqual(history.steps, [0, 1, 2, 3], "an undo moves the mark, it drops nothing")
        XCTAssertEqual(history.currentIndex, 2)
        XCTAssertEqual(history.steps[history.currentIndex], history.current)
    }

    func testJumpingBackTwoAndForwardTwoRestoresTheIdenticalHistory() {
        let before = hpHistory([0, 1, 2, 3])
        var history = before
        XCTAssertTrue(history.jump(to: 1))
        XCTAssertEqual(history.current, 1)
        XCTAssertEqual(history.steps, [0, 1, 2, 3], "the later steps are kept for redo")
        XCTAssertTrue(history.canRedo)
        XCTAssertTrue(history.jump(to: 3))
        XCTAssertEqual(history, before)
    }

    func testAJumpIsExactlyThatManyUndosOrRedos() {
        let start = hpHistory([0, 1, 2, 3])
        for target in 0..<3 {
            var jumped = start
            var undone = start
            XCTAssertTrue(jumped.jump(to: target))
            for _ in target..<3 { undone.undo() }
            XCTAssertEqual(jumped, undone, "jump(to: \(target))")
            var forward = jumped
            var redone = jumped
            XCTAssertTrue(forward.jump(to: 3))
            for _ in target..<3 { redone.redo() }
            XCTAssertEqual(forward, redone)
            XCTAssertEqual(forward, start)
        }
    }

    func testAfterAJumpUndoAndRedoCarryOnFromThere() {
        var history = hpHistory([0, 1, 2, 3])
        history.jump(to: 1)
        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.current, 2)
        XCTAssertTrue(history.undo())
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current, 0)
        XCTAssertEqual(history.steps, [0, 1, 2, 3])
    }

    func testANewEditAfterAJumpBackClearsRedoAsAnOrdinaryEditDoes() {
        var history = hpHistory([0, 1, 2, 3])
        var reference = history
        history.jump(to: 1)
        history.apply { $0 = 9 }
        reference.undo()
        reference.undo()
        reference.apply { $0 = 9 }
        XCTAssertEqual(history, reference)
        XCTAssertEqual(history.steps, [0, 1, 9])
        XCTAssertFalse(history.canRedo)
    }

    func testJumpingToTheCurrentStepOrOutOfRangeChangesNothing() {
        let before = hpHistory([0, 1, 2])
        var history = before
        XCTAssertFalse(history.jump(to: 2))
        XCTAssertFalse(history.jump(to: -1))
        XCTAssertFalse(history.jump(to: 3))
        XCTAssertEqual(history, before)
        var opened = UndoHistory(5)
        XCTAssertFalse(opened.jump(to: 0))
        XCTAssertEqual(opened.steps, [5])
        XCTAssertEqual(opened.currentIndex, 0)
    }

    func testStepsFollowGesturesAndTheirEnd() {
        var history = UndoHistory(0)
        history.apply(gesture: "a") { $0 = 1 }
        history.apply(gesture: "a") { $0 = 2 }
        XCTAssertEqual(history.steps, [0, 2], "one drag is one step")
        XCTAssertEqual(history.currentIndex, 1)
        history.endGesture()
        history.apply(gesture: "a") { $0 = 3 }
        XCTAssertEqual(history.steps, [0, 2, 3])
        history.apply(gesture: "b") { $0 = 4 }
        history.apply(gesture: "b") { $0 = 3 }
        XCTAssertEqual(history.steps, [0, 2, 3], "a drag that ends where it began leaves no step")
        XCTAssertEqual(history.currentIndex, 2)
        history.apply(gesture: "c") { $0 = 7 }
        XCTAssertTrue(history.jump(to: 0))
        history.apply(gesture: "c") { $0 = 8 }
        XCTAssertEqual(history.steps, [0, 8], "a jump ends the gesture: the next change is a new step")
    }

    // MARK: The panel's rows

    private let hpCatalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "light.contrast", label: "Contrast", section: "light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
        Control(id: "crop.angle", label: "Angle", section: "crop", min: -45, max: 45, defaultValue: 0, step: 0.1, decimals: 1, track: "centered"),
    ])

    private func hpLabel(_ before: EditState, _ after: EditState, catalogue: ControlCatalogue? = nil) -> String {
        HistorySteps.label(from: before, to: after, in: catalogue ?? hpCatalogue)
    }

    func testAControlChangeIsNamedByItsCatalogueLabel() {
        let opened = EditState(controls: EditSettings(base: ["light.exposure": -0.3]))
        let moved = EditState(controls: EditSettings(base: ["light.exposure": -0.3], overrides: ["light.exposure": 1]))
        XCTAssertEqual(hpLabel(opened, moved), "Exposure")
        let back = EditState(controls: EditSettings(base: ["light.exposure": -0.3], overrides: ["light.contrast": 0]))
        XCTAssertEqual(hpLabel(moved, back), "Exposure", "a control put back to its default is still that control")
    }

    func testTwoControlsAtOnceAreSeveralAdjustments() {
        let opened = EditState()
        let both = EditState(controls: EditSettings(overrides: ["light.exposure": 1, "light.contrast": 20]))
        XCTAssertEqual(hpLabel(opened, both), HistoryWords.several)
    }

    func testAControlTheCatalogueDoesNotListNeverShowsItsID() {
        let moved = EditState(controls: EditSettings(overrides: ["mystery.knob": 3]))
        XCTAssertEqual(hpLabel(EditState(), moved), HistoryWords.adjustment)
    }

    func testAProfileChangeIsProfile() {
        let picked = EditState(controls: EditSettings(profileEdit: "lc.mono"))
        XCTAssertEqual(hpLabel(EditState(), picked), HistoryWords.profile)
    }

    func testDocumentCommandsAreNamedByWhatTheyTouch() {
        let opened = EditState(document: #"{"crop":{"angle":0},"light":{"exposure":-0.3}}"#,
                               controls: EditSettings(base: ["light.exposure": -0.3]))
        let cropped = EditState(document: #"{"crop":{"angle":4},"light":{"exposure":-0.3}}"#,
                                controls: EditSettings(base: ["light.exposure": -0.3, "crop.angle": 4]))
        XCTAssertEqual(hpLabel(opened, cropped), HistoryWords.crop, "the angle control moved with the crop: still one Crop step")
        let turned = EditState(document: #"{"orientation":"rotate90","crop":{"angle":0},"light":{"exposure":-0.3}}"#,
                               controls: opened.controls)
        XCTAssertEqual(hpLabel(opened, turned), HistoryWords.crop)
        let healed = EditState(document: #"{"spots":[{"mode":"heal"}],"crop":{"angle":0},"light":{"exposure":-0.3}}"#,
                               controls: opened.controls)
        XCTAssertEqual(hpLabel(opened, healed), HistoryWords.healing)
        let masked = EditState(document: #"{"masks":[{}],"crop":{"angle":0},"light":{"exposure":-0.3}}"#,
                               controls: opened.controls)
        XCTAssertEqual(hpLabel(opened, masked), HistoryWords.masks)
        let redEye = EditState(document: #"{"red_eye":[{"rx":0.02}],"crop":{"angle":0},"light":{"exposure":-0.3}}"#,
                               controls: opened.controls)
        XCTAssertEqual(hpLabel(opened, redEye), HistoryWords.redEye)
    }

    func testADocumentChangeOfNothingNamedIsEdit() {
        let opened = EditState(document: #"{"light":{"exposure":-0.3}}"#, controls: EditSettings(base: ["light.exposure": -0.3]))
        let other = EditState(document: #"{"light":{"exposure":-0.3},"grain":{"amount":2}}"#, controls: opened.controls)
        XCTAssertEqual(hpLabel(opened, other), HistoryWords.edit)
        // A preset folds the overrides into the base: the same values, so no control is named.
        let slid = EditState(document: opened.document, controls: EditSettings(base: ["light.exposure": -0.3], overrides: ["light.exposure": 1]))
        let folded = EditState(document: #"{"light":{"exposure":1}}"#, controls: EditSettings(base: ["light.exposure": 1]))
        XCTAssertEqual(hpLabel(slid, folded), HistoryWords.edit)
    }

    func testRowsAreNewestFirstWithTheCurrentAndLaterStepsMarked() {
        let states = [
            EditState(),
            EditState(controls: EditSettings(overrides: ["light.exposure": 1])),
            EditState(controls: EditSettings(overrides: ["light.exposure": 1, "light.contrast": 10])),
            EditState(controls: EditSettings(overrides: ["light.exposure": 2, "light.contrast": 10])),
        ]
        let rows = HistorySteps.rows(states, current: 2, catalogue: hpCatalogue)
        XCTAssertEqual(rows.map(\.index), [3, 2, 1, 0])
        XCTAssertEqual(rows.map(\.label), ["Exposure", "Contrast", "Exposure", HistoryWords.opened])
        XCTAssertEqual(rows.map(\.place), [.future, .current, .past, .past])
        XCTAssertEqual(HistorySteps.rows([EditState()], current: 0, catalogue: hpCatalogue).map(\.label), [HistoryWords.opened])
        XCTAssertTrue(HistorySteps.isEmpty([EditState()]))
        XCTAssertFalse(HistorySteps.isEmpty(states))
    }

    func testEveryRowHasASpokenLabel() {
        let rows = HistorySteps.rows([EditState(), EditState(controls: EditSettings(overrides: ["light.exposure": 1]))],
                                     current: 0, catalogue: hpCatalogue)
        XCTAssertEqual(rows.map(HistoryWords.accessibility), ["Step 1, Exposure, undone", "Step 0, Start, current"])
    }

    func testTheStartRowHasNoOrdinalAndOthersCarryTheirNumber() {
        let rows = HistorySteps.rows([EditState(), EditState(controls: EditSettings(overrides: ["light.exposure": 1]))],
                                     current: 1, catalogue: hpCatalogue)
        XCTAssertEqual(rows.map(\.ordinal), ["1", ""])
        XCTAssertEqual(HistoryWords.opened, "Start")
    }

    func testTheKeyboardCursorMovesNewerUpAndOlderDownAndStopsAtTheEnds() {
        XCTAssertEqual(HistoryCursor.moved(nil, current: 2, up: true, count: 4), 3)
        XCTAssertEqual(HistoryCursor.moved(nil, current: 2, up: false, count: 4), 1)
        XCTAssertEqual(HistoryCursor.moved(3, current: 2, up: true, count: 4), 3)
        XCTAssertEqual(HistoryCursor.moved(0, current: 2, up: false, count: 4), 0)
        XCTAssertEqual(HistoryCursor.moved(9, current: 2, up: false, count: 4), 2, "a stale cursor is pulled into range")
        XCTAssertEqual(HistoryCursor.moved(nil, current: 0, up: true, count: 0), 0)
    }
}
