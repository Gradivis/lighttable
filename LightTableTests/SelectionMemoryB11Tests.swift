//
//  SelectionMemoryB11Tests.swift
//  LightTableTests
//
//  B11: each side of a photoshoot keeps its own selection, so switching Originals and Finals (or leaving the photoshoot
//  and coming back) restores what was selected there. In memory only, per photoshoot.
//

import Foundation
import XCTest

final class SelectionMemoryB11Tests: XCTestCase {
    private let shoot = URL(fileURLWithPath: "/shoots/A")
    private let other = URL(fileURLWithPath: "/shoots/B")
    private let one = URL(fileURLWithPath: "/shoots/A/Originals/IMG_0001.CR3")
    private let two = URL(fileURLWithPath: "/shoots/A/Originals/IMG_0002.CR3")
    private let final = URL(fileURLWithPath: "/shoots/A/Finals/IMG_0001.jpg")

    private func checked(_ urls: [URL]) -> GridSelection {
        var selection = GridSelection()
        for url in urls { selection.apply(.toggle, on: url, shown: [one, two, final]) }
        return selection
    }

    func testSwitchingSidesAndBackRestoresTheSelection() {
        var memory = SelectionMemory()
        let originals = checked([one, two])
        let finals = memory.switchSide(originals, shoot: shoot, from: .originals, to: .finals)
        XCTAssertEqual(finals, GridSelection(), "Finals starts empty")
        let picked = checked([final])
        let back = memory.switchSide(picked, shoot: shoot, from: .finals, to: .originals)
        XCTAssertEqual(back, originals)
        XCTAssertEqual(back.checked.files, [one, two])
        XCTAssertTrue(back.selecting, "Select mode comes back too")
        XCTAssertEqual(memory.switchSide(back, shoot: shoot, from: .originals, to: .finals), picked)
    }

    func testEachPhotoshootKeepsItsOwn() {
        var memory = SelectionMemory()
        memory.remember(checked([one]), shoot: shoot, side: .originals)
        XCTAssertEqual(memory.recall(shoot: other, side: .originals), GridSelection())
        XCTAssertEqual(memory.recall(shoot: shoot, side: .originals).checked.files, [one])
        XCTAssertEqual(memory.recall(shoot: shoot, side: .finals), GridSelection())
    }

    func testAHighlightAloneIsRememberedAndAnEmptyOneForgets() {
        var memory = SelectionMemory()
        var highlight = GridSelection()
        highlight.apply(.highlight, on: two, shown: [one, two])
        memory.remember(highlight, shoot: shoot, side: .originals)
        XCTAssertEqual(memory.recall(shoot: shoot, side: .originals).highlighted, two)
        memory.remember(GridSelection(), shoot: shoot, side: .originals)
        XCTAssertEqual(memory.recall(shoot: shoot, side: .originals), GridSelection())
        XCTAssertTrue(memory.isEmpty, "nothing kept for an empty selection")
    }
}
