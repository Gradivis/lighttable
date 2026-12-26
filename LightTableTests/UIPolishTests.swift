//
//  UIPolishTests.swift
//  LightTable
//
//  The loupe polish pass: the bottom bar's hover message, the Pick Photo checkbox's calls,
//  the Saved line that moved to the top bar, the filmstrip's resting look and the Presets box's new height.
//

import Foundation
import LightTableKit
import XCTest

@MainActor
final class UIPolishTests: XCTestCase {
    // MARK: Hover message

    func testNothingIsShownUntilAControlIsHovered() {
        XCTAssertNil(HoverMessage().text)
    }

    func testHoveringShowsThatControlsOwnTextAndLeavingClearsIt() {
        let hover = HoverMessage()
        hover.enter("undo", "Undo the last change")
        XCTAssertEqual(hover.text, "Undo the last change")
        hover.leave("undo")
        XCTAssertNil(hover.text)
    }

    func testMovingFromOneControlToAnotherShowsTheSecondEvenIfTheLeaveArrivesLate() {
        let hover = HoverMessage()
        hover.enter("a", "First")
        hover.enter("b", "Second")
        hover.leave("a")
        XCTAssertEqual(hover.text, "Second", "the late leave of the control just left must not clear the new one")
        hover.leave("b")
        XCTAssertNil(hover.text)
    }

    func testMovingFromOneControlToAnotherWhenTheLeaveComesFirst() {
        let hover = HoverMessage()
        hover.enter("a", "First")
        hover.leave("a")
        XCTAssertNil(hover.text)
        hover.enter("b", "Second")
        XCTAssertEqual(hover.text, "Second")
    }

    func testALeaveFromAControlThatIsNotShowingChangesNothing() {
        let hover = HoverMessage()
        hover.enter("a", "First")
        hover.leave("never-entered")
        XCTAssertEqual(hover.text, "First")
    }

    func testTheTextOfTheControlUnderThePointerCanChange() {
        let hover = HoverMessage()
        hover.enter("edit", "Edit this photo (E)")
        hover.update("edit", "Close the editing panel (E)")
        XCTAssertEqual(hover.text, "Close the editing panel (E)")
        hover.update("other", "Ignored")
        XCTAssertEqual(hover.text, "Close the editing panel (E)", "only the control showing may change the line")
    }

    func testAnEmptyTextShowsNothing() {
        let hover = HoverMessage()
        hover.enter("a", "First")
        hover.enter("b", "")
        XCTAssertNil(hover.text, "a control with no help clears the line rather than keeping the previous control's")
        hover.leave("b")
        XCTAssertNil(hover.text)
    }

    func testEachControlsMessageIsItsOwn() {
        let hover = HoverMessage()
        let controls = [("one", "Text one"), ("two", "Text two"), ("three", "Text three")]
        for (id, text) in controls {
            hover.enter(id, text)
            XCTAssertEqual(hover.text, text)
            hover.leave(id)
        }
    }

    // MARK: Pick Photo

    func testTickingThePickBoxDoesWhatPDoesAndUntickingDoesWhatUDoes() {
        XCTAssertEqual(OriginalLoupeModel.pickCommand(true), OriginalLoupeModel.command("p"))
        XCTAssertEqual(OriginalLoupeModel.pickCommand(false), OriginalLoupeModel.command("u"))
        XCTAssertEqual(OriginalLoupeModel.pickCommand(true), .apply(.pick))
        XCTAssertEqual(OriginalLoupeModel.pickCommand(false), .apply(.unpick))
    }

    func testPickPhotoIsHisWording() {
        XCTAssertEqual(OriginalLoupeModel.pickPhoto, "Pick Photo")
    }

    // MARK: Saved line in the top bar

    func testTheTopBarsLineSaysWhyThereIsNothingToEditOrTheSavingState() {
        XCTAssertEqual(EditPanel.statusLine(phase: .opening, session: nil), EditPanel.Line(text: EditWords.opening, tone: .busy))
        XCTAssertEqual(EditPanel.statusLine(phase: .declined, session: nil), EditPanel.Line(text: EditWords.declined, tone: .warning))
        XCTAssertEqual(EditPanel.statusLine(phase: .failed("No"), session: nil), EditPanel.Line(text: "No", tone: .warning))
        XCTAssertEqual(EditPanel.statusLine(phase: .editing, session: nil), EditPanel.Line(text: EditWords.opening, tone: .busy),
                       "editing with no session yet reads as opening")
    }

    // MARK: Filmstrip

    func testTheFilmstripIsDimmedAtRestAndNormalWhenHovered() {
        XCTAssertEqual(LoupeBars.filmstripOpacity(hovered: true), 1)
        XCTAssertLessThan(LoupeBars.filmstripOpacity(hovered: false), 1)
        XCTAssertGreaterThan(LoupeBars.filmstripOpacity(hovered: false), 0.3, "dimmed, not gone")
        XCTAssertEqual(LoupeBars.filmstripFadeSeconds, 0.15, accuracy: 0.0001)
    }

    // MARK: Presets box

    func testThePresetsBoxIsItsRowsPlusTitlePaddingAndGaps() {
        // The views read these same constants (PresetsView, EditInspector), so a layout change breaks this.
        let rows = EditPanel.presetsRows
        XCTAssertEqual(rows, [EditPanel.presetListHeight, EditPanel.presetAmountRowHeight, EditPanel.presetRuleHeight,
                              EditPanel.presetAmountRowHeight, EditPanel.standardBaseRowHeight, EditPanel.highlightsRowHeight,
                              EditPanel.presetFolderRowHeight,
                              EditPanel.presetNoteHeight],
                       "list, Amount, rule, Profile, base switch, Highlights, folder link, note")
        XCTAssertEqual(EditPanel.presetsBoxHeight,
                       EditPanel.presetsBoxPadding * 2 + EditPanel.presetsTitleHeight + EditPanel.presetsTitleSpacing
                           + rows.reduce(0, +) + EditPanel.presetStackSpacing * CGFloat(rows.count - 1))
    }

    func testTheFreedSpaceWentToThePresetsBoxSoTheFirstPanelStaysWhereItWas() {
        // Before: the box had list 132, no rule and no Profile row; above the panels the Edit box had its title row,
        // a 16 pt Saved line and the 78 pt banner row, each one gap apart. After: title row only (banner when a conflict shows).
        let savedLine: CGFloat = 16
        let oldList: CGFloat = 132
        let gap = EditPanel.presetStackSpacing
        let newRows = EditPanel.presetRuleHeight + EditPanel.presetAmountRowHeight + EditPanel.standardBaseRowHeight
            + EditPanel.highlightsRowHeight + 4 * gap
        let oldBox = EditPanel.presetsBoxHeight - (EditPanel.presetListHeight - oldList) - newRows
        let before = oldBox + EditPanel.boxesSpacing + EditPanel.editTitleRowHeight + EditPanel.editBoxSpacing
            + savedLine + EditPanel.editBoxSpacing + EditPanel.bannerHeight + EditPanel.editBoxSpacing
        let after = EditPanel.presetsBoxHeight + EditPanel.boxesSpacing + EditPanel.editTitleRowHeight + EditPanel.editBoxSpacing
        XCTAssertEqual(oldBox, 260, "the box as it was")
        // The base switch's row and the Highlights row came later and make the box taller by themselves.
        XCTAssertEqual(before + EditPanel.standardBaseRowHeight + EditPanel.highlightsRowHeight + 2 * gap, after)
    }

    func testThePresetsProfileRowIsTypedUnderItsOwnKeySoBasicsRowStaysALabel() {
        XCTAssertNotEqual(EditPanel.presetsProfileTypingID, "profile.amount")
        let typing: String? = EditPanel.presetsProfileTypingID
        XCTAssertNotEqual(typing, "profile.amount", "Basic's row compares typing with the control id and is not typed into")
    }

    func testTheNewWordsKeepTheVocabulary() {
        for text in [OriginalLoupeModel.pickPhoto, OriginalLoupeModel.pickPhotoHelp, EditWords.profile, EditWords.profileHelp] {
            for banned in ["project", "shoot", "session", "import", "catalog", "draft", "—"] { XCTAssertFalse(text.lowercased().contains(banned), "\(text): \(banned)") }
        }
    }

    /// TIP1: icon-only controls that had no hover text now carry a tooltip; each one says something and keeps the vocabulary.
    func testTheNewTooltipsSaySomethingAndKeepTheVocabulary() {
        for text in [EditWords.curveResetHelp("RGB"), VersionStripWords.chipMenuHelp, LicenceWords.typePickerHelp] {
            XCTAssertFalse(text.trimmingCharacters(in: .whitespaces).isEmpty)
            for banned in ["project", "shoot", "session", "import", "catalog", "draft", "\u{2014}"] { XCTAssertFalse(text.lowercased().contains(banned), "\(text): \(banned)") }
        }
        XCTAssertTrue(EditWords.all.contains(EditWords.curveResetHelp("RGB")), "the vocabulary check sees the curve reset's help")
    }
}
