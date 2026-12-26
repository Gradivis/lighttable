//
//  RotateFlipWordsTests.swift
//  LightTableTests
//
//  Pins the eight provisional rotate and flip words (EditPanel.swift, EditWords.turn* and flip*, the ones the crop bar
//  shows through CropOverlay.turnBar): never empty, never an em dash or a spaced en dash. It pins the form only; whether
//  the wording is right stays the decision.
//

import XCTest

final class RotateFlipWordsTests: XCTestCase {
    func testTheEightRotateAndFlipWordsAreFilledAndFreeOfDashes() {
        let words = [
            EditWords.turnLeft, EditWords.turnLeftHelp, EditWords.turnRight, EditWords.turnRightHelp,
            EditWords.flipHorizontal, EditWords.flipHorizontalHelp, EditWords.flipVertical, EditWords.flipVerticalHelp,
        ]
        XCTAssertEqual(words.count, 8)
        XCTAssertEqual(Set(words).count, 8, "each label and help text is its own")
        for word in words {
            XCTAssertFalse(word.trimmingCharacters(in: .whitespaces).isEmpty, "empty word")
            XCTAssertFalse(word.contains("\u{2014}"), "em dash in: \(word)")
            XCTAssertFalse(word.contains(" \u{2013} "), "en dash used as a dash in: \(word)")
            XCTAssertFalse(word.contains("\u{2013}"), "en dash in: \(word)")
        }
    }
}
