//
//  DodgeBurnPanelTests.swift
//  LightTableTests
//
//  DB-c (RET-b: the rows are now the Retouch palette's brush bar): what the Dodge and Burn bar and the loupe overlay read
//  from the model: the bar's words (the plain note that
//  strokes do not build up), the Strength as shown, whether Reset has anything to remove, the bracket keys, and that a
//  stroke going holds the loupe's render as every crop-off brush does.
//

import LightTableKit
import XCTest

@MainActor
final class DodgeBurnPanelTests: XCTestCase {
    private func document(_ masks: [[String: Any]]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: ["masks": masks]), as: UTF8.self)
    }

    func testThePanelSaysPlainlyThatStrokesDoNotBuildUp() {
        XCTAssertEqual(DodgeBurnWords.noBuildUp,
                       "Painting over an area again does not build it up (strokes combine by maximum). Raise Strength or Flow instead.")
        XCTAssertLessThanOrEqual(DodgeBurnWords.noBuildUp.count, DodgeBurnWords.noBuildUpLimit, "fits the bar's fixed note box whole")
        XCTAssertTrue(DodgeBurnWords.all.contains(DodgeBurnWords.noBuildUp))
    }

    func testEveryPanelWordIsListedPlainAndFreeOfEmDashes() {
        for words in [DodgeBurnWords.size, DodgeBurnWords.feather, DodgeBurnWords.flow, DodgeBurnWords.strengthHelp,
                      DodgeBurnWords.dodgeHelp, DodgeBurnWords.burnHelp, DodgeBurnWords.resetHelp] {
            XCTAssertTrue(DodgeBurnWords.all.contains(words), words)
        }
        XCTAssertEqual(Set(DodgeBurnWords.all).count, DodgeBurnWords.all.count, "no word listed twice")
        for words in DodgeBurnWords.all {
            XCTAssertFalse(words.isEmpty)
            XCTAssertFalse(words.contains("\u{2014}"), words)
        }
        XCTAssertEqual(DodgeBurnMode.dodge.help, DodgeBurnWords.dodgeHelp)
        XCTAssertEqual(DodgeBurnMode.burn.help, DodgeBurnWords.burnHelp)
    }

    func testStrengthIsShownInStops() {
        XCTAssertEqual(DodgeBurnWords.stops(DodgeBurnBrush.defaultStrength), "0.50 EV")
        XCTAssertEqual(DodgeBurnWords.stops(DodgeBurnBrush.strengthRange.lowerBound), "0.05 EV")
        XCTAssertEqual(DodgeBurnWords.stops(DodgeBurnBrush.strengthRange.upperBound), "2.00 EV")
    }

    func testResetIsOfferedOnlyWhenADodgeOrBurnMaskIsThere() throws {
        let painted = [["shape": ["kind": "brush"]]]
        XCTAssertFalse(DodgeBurnBrush.hasMasks(nil))
        XCTAssertFalse(DodgeBurnBrush.hasMasks(try document([])))
        XCTAssertFalse(DodgeBurnBrush.hasMasks(try document([["id": 1, "name": "Lens Blur Subject"]])), "another mask is not ours")
        XCTAssertTrue(DodgeBurnBrush.hasMasks(try document([["id": 1, "name": "Lens Blur Subject"], ["id": 2, "name": "Burn", "components": painted]])))
        XCTAssertTrue(DodgeBurnBrush.hasMasks(try document([["id": 3, "name": "Dodge", "components": painted]])))
        XCTAssertFalse(DodgeBurnBrush.hasMasks(try document([["id": 3, "name": "Dodge", "components": [["shape": ["kind": "linear"]]]]])), "a gradient called so")
    }

    func testTheBracketKeysSizeAndSoftenTheBrushWithinItsRange() {
        let tool = DodgeBurnBrushTool()
        let start = tool.size
        tool.press(.larger)
        XCTAssertEqual(tool.size, start * BrushKey.sizeFactor, accuracy: 1e-12)
        tool.press(.smaller)
        tool.press(.smaller)
        XCTAssertLessThan(tool.size, start)
        for _ in 0..<200 { tool.press(.smaller) }
        XCTAssertEqual(tool.size, DodgeBurnBrush.sizeRange.lowerBound, "held to the size range")
        let feather = tool.feather
        tool.press(.softer)
        XCTAssertEqual(tool.feather, min(feather + BrushKey.featherStep, 100))
        for _ in 0..<20 { tool.press(.harder) }
        XCTAssertEqual(tool.feather, 0)
        XCTAssertEqual(tool.size, DodgeBurnBrush.sizeRange.lowerBound, "a feather key leaves the size")
    }

    /// HEAL-FIX: a crop-off brush's stroke holds the loupe's render key, so painting never restarts the render mid-stroke.
    /// The loupe counts a Dodge or Burn stroke going as a tool drag, and the brush works on the crop-off picture.
    func testAStrokeGoingHoldsTheLoupeRenderAsEveryCropOffBrushDoes() {
        let tool = DodgeBurnBrushTool()
        tool.choose(.burn)
        XCTAssertNil(tool.stroke)
        XCTAssertFalse(OriginalLoupeModel.cropDragging(cropTool: tool.isPainting, toolDragging: tool.stroke != nil), "no press, no hold")
        tool.begin(at: CGPoint(x: 0.5, y: 0.5), picture: CGSize(width: 3, height: 2))
        tool.extend(to: CGPoint(x: 0.6, y: 0.5))
        XCTAssertTrue(OriginalLoupeModel.cropDragging(cropTool: tool.isPainting, toolDragging: tool.stroke != nil), "a stroke going holds")
        tool.focusLost()
        XCTAssertFalse(OriginalLoupeModel.cropDragging(cropTool: tool.isPainting, toolDragging: tool.stroke != nil))
        XCTAssertTrue(tool.isPainting, "losing focus drops the stroke, not the brush")
    }
}
