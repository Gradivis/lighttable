//
//  RetouchPaletteTests.swift
//  LightTableTests
//
//  RET-a: the Retouch palette's model: which tool is chosen, the last tool used (Heal the first time), one tool on the
//  photo at a time (with Crop, Red Eye and a Lens Blur brush too), closing puts everything down, the keys inside Retouch,
//  and the placeholder slots, shown disabled and never chosen.
//

import LightTableKit
import XCTest

@MainActor
final class RetouchPaletteTests: XCTestCase {
    private func tools() -> RetouchTools {
        RetouchTools(heal: HealToolModel(preferences: PreferencesStore(folder: nil)), dodgeBurn: DodgeBurnBrushTool(),
                     crop: CropToolModel(), redEye: RedEyeToolModel(), lensBlurBrush: LensBlurBrushTool())
    }

    func testTheFirstOpenIsHeal() {
        let palette = RetouchPalette()
        let tools = tools()
        XCTAssertEqual(palette.lastUsed, .heal)
        XCTAssertNil(RetouchPalette.active(in: tools))
        palette.open(in: tools)
        XCTAssertEqual(RetouchPalette.active(in: tools), .heal)
        XCTAssertTrue(tools.heal.wanted)
        XCTAssertFalse(tools.dodgeBurn!.isPainting)
    }

    func testSelectingPicksTheToolAndPutsTheOtherDown() {
        let palette = RetouchPalette()
        let tools = tools()
        palette.open(in: tools)
        palette.select(.dodge, in: tools)
        XCTAssertEqual(RetouchPalette.active(in: tools), .dodge)
        XCTAssertFalse(tools.heal.wanted, "Dodge puts Heal away")
        XCTAssertEqual(tools.dodgeBurn?.mode, .dodge)
        palette.select(.burn, in: tools)
        XCTAssertEqual(tools.dodgeBurn?.mode, .burn)
        palette.select(.burn, in: tools)
        XCTAssertEqual(tools.dodgeBurn?.mode, .burn, "choosing the chosen tool again keeps it (the brush's own button toggles)")
        palette.select(.heal, in: tools)
        XCTAssertEqual(RetouchPalette.active(in: tools), .heal)
        XCTAssertFalse(tools.dodgeBurn!.isPainting, "Heal puts Dodge and Burn away")
    }

    func testRetouchOpensOnTheLastToolUsed() {
        let palette = RetouchPalette()
        let tools = tools()
        palette.open(in: tools)
        palette.select(.burn, in: tools)
        palette.close(in: tools)
        XCTAssertFalse(RetouchPalette.isOpen(tools))
        XCTAssertEqual(palette.lastUsed, .burn)
        palette.toggle(in: tools)
        XCTAssertEqual(RetouchPalette.active(in: tools), .burn)
        XCTAssertFalse(tools.heal.wanted)
        // Esc puts the brush down: the palette is closed with it, and still opens on Burn.
        XCTAssertTrue(tools.dodgeBurn!.escape())
        XCTAssertFalse(RetouchPalette.isOpen(tools))
        palette.open(in: tools)
        XCTAssertEqual(RetouchPalette.active(in: tools), .burn)
    }

    /// One palette, two loupes' worth of tools (each loupe window has its own): the last tool used carries across.
    func testTheLastToolUsedSurvivesClosingAndAnotherLoupesTools() {
        let palette = RetouchPalette()
        let first = tools()
        palette.open(in: first)
        palette.select(.dodge, in: first)
        palette.close(in: first)
        let second = tools()
        palette.open(in: second)
        XCTAssertEqual(RetouchPalette.active(in: second), .dodge)
        XCTAssertFalse(second.heal.wanted)
    }

    func testDodgeOrBurnWithNoBrushChangesNothing() {
        let palette = RetouchPalette()
        let heal = HealToolModel(preferences: PreferencesStore(folder: nil))
        let tools = RetouchTools(heal: heal, dodgeBurn: nil, crop: CropToolModel(), redEye: RedEyeToolModel(), lensBlurBrush: nil)
        palette.open(in: tools)
        XCTAssertFalse(palette.select(.dodge, in: tools))
        XCTAssertEqual(palette.lastUsed, .heal, "not remembered: nothing was opened")
        XCTAssertTrue(heal.wanted, "Heal stays as it was")
        XCTAssertEqual(RetouchPalette.active(in: tools), .heal)
    }

    func testTheKeyGate() {
        XCTAssertEqual(RetouchPalette.key("h", open: true), .heal)
        XCTAssertEqual(RetouchPalette.key("o", open: true), .dodge)
        XCTAssertEqual(RetouchPalette.key("B", open: true), .burn, "Shift is fine")
        for key in ["h", "o", "b"] {
            XCTAssertNil(RetouchPalette.key(key, open: false), "nothing while Retouch is closed")
            XCTAssertNil(RetouchPalette.key(key, open: true, typing: true), "a number being typed keeps its keys")
            XCTAssertNil(RetouchPalette.key(key, open: true, otherModifiers: true), "Command, Option or Control: not ours")
        }
        XCTAssertNil(RetouchPalette.key("1", open: true))
        XCTAssertNil(RetouchPalette.key("j", open: true))
    }

    /// Return is Done on the retouch tool (Heal or a Dodge or Burn brush): the photo stays open. Delete with Dodge or Burn
    /// has nothing to delete and is swallowed, as before.
    func testReturnAndDeleteWithARetouchToolChosen() {
        XCTAssertEqual(OriginalLoupeModel.returnAction(cropApplied: false, healToolOpen: false, brushOpen: true), .closeHealTool)
        XCTAssertEqual(OriginalLoupeModel.returnAction(cropApplied: false, healToolOpen: true, brushOpen: false), .closeHealTool)
        XCTAssertEqual(OriginalLoupeModel.returnAction(cropApplied: false, healToolOpen: false, brushOpen: false), .closeLoupe)
        XCTAssertEqual(OriginalLoupeModel.returnAction(cropApplied: true, healToolOpen: false, brushOpen: true), .cropApplied)
        XCTAssertEqual(OriginalLoupeModel.deleteKey(typing: false, healToolShown: false), .swallow)
        XCTAssertEqual(OriginalLoupeModel.deleteKey(typing: true, healToolShown: false), .leaveToTyping)
    }

    func testOpeningPutsCropRedEyeAndALensBlurBrushAway() {
        let palette = RetouchPalette()
        for open in [0, 1, 2] {
            let tools = tools()
            switch open {
            case 0: tools.crop.open()
            case 1: tools.redEye.open()
            default: tools.lensBlurBrush?.choose(.focus)
            }
            palette.open(in: tools)
            XCTAssertFalse(tools.crop.wanted)
            XCTAssertFalse(tools.redEye.wanted)
            XCTAssertFalse(tools.lensBlurBrush!.isPainting)
            XCTAssertTrue(RetouchPalette.isOpen(tools))
        }
    }

    func testCloseAndTheRailTogglePutEveryRetouchToolDown() {
        let palette = RetouchPalette()
        let tools = tools()
        palette.toggle(in: tools)
        XCTAssertTrue(RetouchPalette.isOpen(tools))
        palette.toggle(in: tools)
        XCTAssertFalse(tools.heal.wanted)
        XCTAssertFalse(tools.dodgeBurn!.isPainting)
        palette.open(in: tools)
        palette.select(.dodge, in: tools)
        palette.close(in: tools)
        XCTAssertFalse(tools.heal.wanted)
        XCTAssertFalse(tools.dodgeBurn!.isPainting)
        XCTAssertNil(RetouchPalette.active(in: tools))
    }

    func testAnotherToolOpeningClosesThePalette() {
        let palette = RetouchPalette()
        let tools = tools()
        palette.open(in: tools)
        tools.heal.close()
        XCTAssertFalse(RetouchPalette.isOpen(tools), "the palette is read from the tools, so it closes with them")
    }

    func testKeysInsideRetouch() {
        XCTAssertEqual(RetouchTool.forKey("h"), .heal)
        XCTAssertEqual(RetouchTool.forKey("O"), .dodge)
        XCTAssertEqual(RetouchTool.forKey("b"), .burn)
        XCTAssertNil(RetouchTool.forKey("1"), "digits are star ratings in the loupe")
        XCTAssertNil(RetouchTool.forKey("j"))
        for tool in RetouchTool.allCases {
            XCTAssertNil(LoupeShortcut.inLoupe(tool.key, cropToolOpen: false), "\(tool.key) is no loupe letter")
            XCTAssertNil(DecisionAction.forKey(tool.key), "\(tool.key) is no decision key")
            XCTAssertNil(OriginalLoupeModel.command(tool.key), "\(tool.key) is no loupe command")
            XCTAssertNil(BrushKey.of(tool.key), "\(tool.key) is no brush key")
            XCTAssertTrue(tool.help.hasSuffix("(\(tool.key.uppercased()))"), tool.help)
        }
        XCTAssertEqual(LoupeShortcut.healTool.key, "j", "J still opens Retouch")
    }

    func testThePlaceholdersAreDisabledAndNeverChosen() {
        XCTAssertEqual(RetouchPalette.slots.map(\.tool), [.heal, .dodge, .burn, nil, nil, nil])
        XCTAssertEqual(RetouchPalette.slots.filter(\.isEnabled).count, 3)
        let palette = RetouchPalette()
        let tools = tools()
        palette.open(in: tools)
        palette.select(.dodge, in: tools)
        for slot in RetouchPalette.slots where !slot.isEnabled {
            XCTAssertFalse(palette.select(slot, in: tools))
        }
        XCTAssertEqual(RetouchPalette.active(in: tools), .dodge)
        XCTAssertEqual(palette.lastUsed, .dodge)
        XCTAssertTrue(palette.select(RetouchPalette.slots[0], in: tools))
        XCTAssertEqual(RetouchPalette.active(in: tools), .heal)
    }

    func testEveryWordIsPlainAndFreeOfEmDashes() {
        XCTAssertEqual(Set(RetouchWords.all).count, RetouchWords.all.count)
        for words in RetouchWords.all {
            XCTAssertFalse(words.isEmpty)
            XCTAssertFalse(words.contains("\u{2014}"), words)
        }
        XCTAssertEqual(RetouchTool.allCases.map(\.word), ["Heal", "Dodge", "Burn"])
    }
}
