import XCTest

@MainActor
final class GridSelectionModifierTests: XCTestCase {
    private let a = URL(fileURLWithPath: "/w/a.CR2"), b = URL(fileURLWithPath: "/w/b.CR2")
    private let c = URL(fileURLWithPath: "/w/c.CR2"), d = URL(fileURLWithPath: "/w/d.CR2")
    private var shown: [URL] { [a, b, c, d] }

    private func click(_ selection: inout GridSelection, _ url: URL, shift: Bool = false, command: Bool = false) {
        let rule = TileClick.resolve(clickCount: 1, selecting: selection.selecting, shift: shift, command: command)
        selection.apply(rule, on: url, shown: shown)
    }

    func testCommandTogglesOnAndOffOutsideSelectMode() {
        var selection = GridSelection()
        click(&selection, a, command: true)
        click(&selection, c, command: true)
        XCTAssertEqual(selection.checked.files, [a, c])
        click(&selection, a, command: true)
        XCTAssertEqual(selection.checked.files, [c])
    }

    func testShiftExtendsFromTheLastClickedInShownOrder() {
        var selection = GridSelection()
        click(&selection, d, command: true)
        click(&selection, b, shift: true)
        XCTAssertEqual(selection.checked.files, [b, c, d])
    }

    /// SM1: Space opens the selected photo, else the one under the pointer.
    func testSpaceOpensTheSelectedPhotoElseThePointersOne() {
        var selection = GridSelection()
        XCTAssertEqual(selection.spaceTarget(pointer: c, shown: shown), c, "nothing selected: the pointer's")
        XCTAssertNil(selection.spaceTarget(pointer: nil, shown: shown))
        XCTAssertNil(selection.spaceTarget(pointer: URL(fileURLWithPath: "/w/gone.CR2"), shown: shown), "only a photo shown")
        click(&selection, b)
        XCTAssertEqual(selection.spaceTarget(pointer: c, shown: shown), b, "the highlighted photo, wherever the pointer is")
        XCTAssertEqual(selection.spaceTarget(pointer: c, shown: [a, c, d]), c, "a highlight filtered out is not the selection")
        click(&selection, d, command: true)
        click(&selection, a, command: true)
        XCTAssertEqual(selection.spaceTarget(pointer: c, shown: shown), a, "the last one checked")
        click(&selection, a, command: true)
        XCTAssertEqual(selection.spaceTarget(pointer: c, shown: shown), d, "unchecked again: the first checked one shown")
    }

    /// SM1: Shift+Tab (the back-tab character, or Tab with Shift) is the side panels' switch; Tab alone is not.
    func testShiftTabIsTheSidePanelsSwitch() {
        XCTAssertTrue(SidePanels.isToggle(characters: "\u{19}", shift: true))
        XCTAssertTrue(SidePanels.isToggle(characters: "\t", shift: true))
        XCTAssertFalse(SidePanels.isToggle(characters: "\t", shift: false))
        XCTAssertFalse(SidePanels.isToggle(characters: " ", shift: true))
    }

    func testPlainClickIsUnchanged() {
        XCTAssertEqual(TileClick.resolve(clickCount: 1, selecting: false, shift: false), .highlight)
        XCTAssertEqual(TileClick.resolve(clickCount: 2, selecting: false, shift: false, command: true), .open)
        var selection = GridSelection()
        click(&selection, b)
        XCTAssertTrue(selection.checked.isEmpty)
        XCTAssertEqual(selection.highlighted, b)
        XCTAssertFalse(selection.selecting)
    }

    func testSelectionContainingTheOpenPhotoStaysValid() {
        var selection = GridSelection()
        click(&selection, a, command: true)
        click(&selection, b, command: true)
        XCTAssertEqual(OriginalLoupeModel.exportTargets(loupe: a, side: .originals, selected: selection.actionTargets), [a, b])
        XCTAssertEqual(OriginalLoupeModel.exportTargets(loupe: c, side: .originals, selected: selection.actionTargets), [c],
                       "the open photo outside the selection exports alone, as before")
    }

    func testEmptySelectionFallsBackToTheHighlightedPhoto() {
        var selection = GridSelection()
        click(&selection, c)
        XCTAssertEqual(selection.actionTargets, [c])
    }

    func testCheckedPhotoThatHasGoneIsDropped() {
        var selection = GridSelection()
        click(&selection, a, command: true)
        click(&selection, b, command: true)
        selection.keep([a, c, d])
        XCTAssertEqual(selection.checked.files, [a])
    }

    func testOneSettingSentenceExists() {
        XCTAssertFalse(ExportWords.oneSettingForAll.isEmpty)
    }

    // ARROWS1

    func testArrowTargetsStayAtTheEdgesAndMoveByRow() {
        XCTAssertEqual(GridArrow.target(from: 0, .left, columns: 3, count: 7), 0)
        XCTAssertEqual(GridArrow.target(from: 6, .right, columns: 3, count: 7), 6)
        XCTAssertEqual(GridArrow.target(from: 2, .right, columns: 3, count: 7), 3)
        XCTAssertEqual(GridArrow.target(from: 1, .up, columns: 3, count: 7), 1)
        XCTAssertEqual(GridArrow.target(from: 4, .up, columns: 3, count: 7), 1)
        XCTAssertEqual(GridArrow.target(from: 4, .down, columns: 3, count: 7), 4)
        XCTAssertEqual(GridArrow.target(from: 1, .down, columns: 3, count: 7), 4)
        XCTAssertEqual(GridArrow.target(from: 2, .down, columns: 3, count: 7), 5)
        XCTAssertNil(GridArrow.target(from: nil, .right, columns: 3, count: 0))
        XCTAssertEqual(GridArrow.target(from: nil, .down, columns: 3, count: 7), 0)
        XCTAssertEqual(GridArrow.target(from: 9, .left, columns: 0, count: 7), 0)
    }

    func testColumnsMatchTheAdaptiveGrid() {
        XCTAssertEqual(GridArrow.columns(width: 0, minimum: 170, gap: 16), 1)
        XCTAssertEqual(GridArrow.columns(width: 170, minimum: 170, gap: 16), 1)
        XCTAssertEqual(GridArrow.columns(width: 356, minimum: 170, gap: 16), 2)
        XCTAssertEqual(GridArrow.columns(width: 355, minimum: 170, gap: 16), 1)
    }

    func testArrowCollapsesAMultiSelectionAndMovesFromTheLastClicked() {
        var selection = GridSelection()
        click(&selection, a, command: true)
        click(&selection, c, command: true)
        XCTAssertEqual(selection.arrow(.right, shown: shown, columns: 2), d)
        XCTAssertEqual(selection.highlighted, d)
        XCTAssertTrue(selection.checked.isEmpty)
        XCTAssertEqual(selection.keyTargets(pointer: nil), [d])
        XCTAssertEqual(selection.arrow(.right, shown: shown, columns: 2), d)
        XCTAssertEqual(selection.arrow(.up, shown: shown, columns: 2), b)
    }

    func testArrowWithNothingSelectedPicksTheFirstAndEmptyGridDoesNothing() {
        var selection = GridSelection()
        XCTAssertEqual(selection.arrow(.left, shown: shown, columns: 2), a)
        var empty = GridSelection()
        XCTAssertNil(empty.arrow(.left, shown: [], columns: 2))
        XCTAssertNil(empty.highlighted)
    }
}
