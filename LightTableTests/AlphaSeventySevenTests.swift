//
//  AlphaSeventySevenTests.swift
//  LightTableTests
//
//  The click model: one click highlights, Select Photos starts a multi-selection, a double-click opens the loupe, and
//  which files each action reaches (a lone highlight never reaches Delete).
//

import XCTest

final class AlphaSeventySevenTests: XCTestCase {
    private let a = URL(fileURLWithPath: "/w/a.CR2"), b = URL(fileURLWithPath: "/w/b.CR2")
    private let c = URL(fileURLWithPath: "/w/c.CR2"), d = URL(fileURLWithPath: "/w/d.CR2")
    private var shown: [URL] { [a, b, c, d] }

    func testTheClickRule() {
        func rule(_ count: Int, selecting: Bool = false, shift: Bool = false) -> TileClick {
            TileClick.resolve(clickCount: count, selecting: selecting, shift: shift)
        }
        XCTAssertEqual(rule(1), .highlight)
        XCTAssertEqual(rule(1, shift: true), .extend, "⇧ extends a range outside Select mode too (multi-select slice)")
        XCTAssertEqual(rule(2), .open)
        XCTAssertEqual(rule(2, selecting: true), .open, "the second click of a double-click never toggles back")
        XCTAssertEqual(rule(1, selecting: true), .toggle)
        XCTAssertEqual(rule(1, selecting: true, shift: true), .extend)
        // S2: the rule no longer knows the side, so a final's double-click opens too, and in Select mode never toggles.
        var selection = GridSelection()
        selection.startSelecting()
        selection.apply(rule(2, selecting: true), on: a, shown: shown)
        XCTAssertTrue(selection.checked.isEmpty)
        XCTAssertEqual(selection.highlighted, a)
    }

    func testTheInfoColumnWidthIsClampedAndDraggingLeftWidensIt() {
        XCTAssertEqual(InfoColumnWidth.clamped(100), InfoColumnWidth.least, "never narrower than the fixed slots need")
        XCTAssertEqual(InfoColumnWidth.clamped(250), 250)
        XCTAssertEqual(InfoColumnWidth.clamped(900), InfoColumnWidth.most)
        XCTAssertEqual(InfoColumnWidth.standard, InfoColumnWidth.clamped(InfoColumnWidth.standard), "the default sits inside the range")
        XCTAssertEqual(InfoColumnWidth.dragged(from: 190, translation: -60), 250, "left widens")
        XCTAssertEqual(InfoColumnWidth.dragged(from: 300, translation: 40), 260, "right narrows")
        XCTAssertEqual(InfoColumnWidth.dragged(from: 190, translation: 500), InfoColumnWidth.least)
        XCTAssertEqual(InfoColumnWidth.dragged(from: 190, translation: -500), InfoColumnWidth.most)
        XCTAssertEqual(InfoColumnWidth.clamped(InfoColumnWidth.most + InfoColumnWidth.keyStep), InfoColumnWidth.most, "VoiceOver steps stop at the ends")
        XCTAssertEqual(InfoColumnWidth.clamped(InfoColumnWidth.least - InfoColumnWidth.keyStep), InfoColumnWidth.least)
    }

    func testOneClickHighlightsAndChecksNothing() {
        var selection = GridSelection()
        selection.apply(.highlight, on: a, shown: shown)
        selection.apply(.highlight, on: c, shown: shown)
        XCTAssertEqual(selection.highlighted, c, "the previous highlight is replaced")
        XCTAssertEqual(selection.inspected, c)
        XCTAssertTrue(selection.checked.isEmpty)
        XCTAssertFalse(selection.selecting)
    }

    func testSelectModeTogglesAndExtendsAndDoneUnchecks() {
        var selection = GridSelection()
        selection.startSelecting()
        selection.apply(.toggle, on: a, shown: shown)
        selection.apply(.toggle, on: c, shown: shown)
        XCTAssertEqual(selection.checked.files, [a, c])
        selection.apply(.toggle, on: a, shown: shown)
        XCTAssertEqual(selection.checked.files, [c])
        selection.apply(.toggle, on: c, shown: shown)
        selection.apply(.extend, on: a, shown: shown)
        XCTAssertEqual(selection.checked.files, [a, b, c], "⇧ checks the range from the last one clicked (c) to this one")
        XCTAssertEqual(selection.inspected, a, "the info follows the last click in Select mode too")
        selection.finishSelecting()
        XCTAssertFalse(selection.selecting)
        XCTAssertTrue(selection.checked.isEmpty)
        XCTAssertEqual(selection.highlighted, a, "the highlight stays")
    }

    func testActionsReachTheCheckedFilesElseTheHighlightedPhoto() {
        var selection = GridSelection()
        XCTAssertTrue(selection.actionTargets.isEmpty, "nothing highlighted, nothing to act on")
        selection.apply(.highlight, on: b, shown: shown)
        XCTAssertEqual(selection.actionTargets, [b])
        selection.startSelecting()
        selection.apply(.toggle, on: c, shown: shown)
        selection.apply(.toggle, on: d, shown: shown)
        XCTAssertEqual(selection.actionTargets, [c, d], "checks win over the highlight")
    }

    func testDeleteNeverReachesALoneHighlight() {
        var selection = GridSelection()
        selection.apply(.highlight, on: b, shown: shown)
        XCTAssertTrue(selection.deleteTargets.isEmpty)
        selection.startSelecting()
        selection.apply(.toggle, on: b, shown: shown)
        XCTAssertEqual(selection.deleteTargets, [b])
    }

    func testKeysReachCheckedThenThePointerThenTheHighlight() {
        var selection = GridSelection()
        XCTAssertTrue(selection.keyTargets(pointer: nil).isEmpty)
        selection.apply(.highlight, on: a, shown: shown)
        XCTAssertEqual(selection.keyTargets(pointer: nil), [a])
        XCTAssertEqual(selection.keyTargets(pointer: d), [d], "the photo under the pointer, as before")
        selection.startSelecting()
        selection.apply(.toggle, on: b, shown: shown)
        XCTAssertEqual(selection.keyTargets(pointer: d), [b])
    }

    func testUpdateFinalsScopeIsTheChecksOnlyAndAHighlightDoesNotNarrowIt() {
        var selection = GridSelection()
        selection.apply(.highlight, on: a, shown: shown)
        XCTAssertNil(selection.updateScope)
        selection.startSelecting()
        selection.apply(.toggle, on: b, shown: shown)
        XCTAssertEqual(selection.updateScope, [b])
    }

    func testSelectAllStartsSelectModeAndAFileThatGoesIsNeitherCheckedNorHighlighted() {
        var selection = GridSelection()
        selection.checkAll(shown)
        XCTAssertTrue(selection.selecting)
        XCTAssertEqual(selection.checked.count, 4)
        selection.apply(.highlight, on: d, shown: shown)
        selection.keep([a, b])
        XCTAssertEqual(selection.checked.files, [a, b])
        XCTAssertNil(selection.highlighted)
        selection.clearChecks()
        XCTAssertTrue(selection.checked.isEmpty)
        XCTAssertTrue(selection.selecting, "Clear unchecks and leaves the mode on")
    }

    func testResetForASideSwitchDropsTheHighlightTheChecksAndTheMode() {
        var selection = GridSelection()
        selection.startSelecting()
        selection.apply(.toggle, on: a, shown: shown)
        selection.reset()
        XCTAssertNil(selection.highlighted)
        XCTAssertTrue(selection.checked.isEmpty)
        XCTAssertFalse(selection.selecting)
        XCTAssertTrue(selection.actionTargets.isEmpty)
    }
}
