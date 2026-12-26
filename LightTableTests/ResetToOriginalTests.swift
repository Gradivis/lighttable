//
//  ResetToOriginalTests.swift
//  LightTableTests
//
//  RST1 + HIST2c, from the caller: when the Develop menu's Reset to Original, the filmstrip item and the Reset button are
//  on (no photo, one, several selected, the loupe's photo in or out of the selection), Show Presets Folder from the
//  Presets box's header menu, and the new words. The resets themselves are in EditHistorySessionTests.
//

import LightTableKit
import XCTest

@MainActor
final class ResetToOriginalTests: XCTestCase {
    private let a = URL(fileURLWithPath: "/rst1/IMG_0001.CR3")
    private let b = URL(fileURLWithPath: "/rst1/IMG_0002.CR3")
    private let c = URL(fileURLWithPath: "/rst1/IMG_0003.CR3")

    private func command(_ targets: Set<URL>) -> ResetToOriginalCommand? {
        ResetToOriginalCommand.make(files: Array(targets), reset: ResetToOriginal()) {}
    }

    func testTheMenuIsOffWithNoPhoto() {
        let none = ResetToOriginal.targets(loupe: nil, editable: true, selected: [])
        XCTAssertTrue(none.isEmpty)
        XCTAssertNil(command(none))
        XCTAssertFalse(ResetToOriginal().canRun(Array(none)), "the filmstrip item and the button are off too")
    }

    func testOnePhotoIsTheOneSelectedOrTheLoupes() {
        XCTAssertEqual(ResetToOriginal.targets(loupe: nil, editable: true, selected: [a]), [a])
        XCTAssertEqual(ResetToOriginal.targets(loupe: a, editable: true, selected: []), [a])
        XCTAssertEqual(ResetToOriginal.targets(loupe: a, editable: true, selected: [a]), [a])
        XCTAssertNotNil(command([a]))
        XCTAssertTrue(ResetToOriginal().canRun([a]))
    }

    func testSeveralSelectedAreAllReset() {
        XCTAssertEqual(ResetToOriginal.targets(loupe: nil, editable: true, selected: [a, b, c]), [a, b, c])
        XCTAssertEqual(ResetToOriginal.targets(loupe: b, editable: true, selected: [a, b, c]), [a, b, c], "the loupe's photo among them")
        XCTAssertEqual(ResetToOriginal.targets(loupe: c, editable: true, selected: [a, b]), [c], "the loupe's photo not among them: that one")
        XCTAssertNotNil(command([a, b, c]))
    }

    func testNothingWherePhotosAreNotEdited() {
        XCTAssertTrue(ResetToOriginal.targets(loupe: a, editable: false, selected: [a, b]).isEmpty, "finals, the example, offline")
        XCTAssertNil(command(ResetToOriginal.targets(loupe: nil, editable: false, selected: [a, b])))
    }

    func testShowPresetsFolderIsInThePresetsBoxMenu() async {
        let panel = EditPresetPanel(list: { EditPresetListing() })
        var revealed: [URL] = []
        let items = panel.menu { revealed = $0 }
        XCTAssertEqual(items.map(\.title), [EditWords.showPresetsFolder, DeletePresetWords.menu])
        await items[0].run()
        XCTAssertEqual(revealed, [EditPresetFolder.app.folder])
        XCTAssertNotNil(panel.listing, "the listing is read again first, as the button did")
    }

    func testTheNewWordsKeepTheVocabulary() {
        for words in [EditWords.resetToOriginal, EditWords.reset, EditWords.resetToOriginalHelp, EditWords.developMenu, HistoryWords.outsideTitle,
                      HistoryWords.outsideMessage, HistoryWords.originalHelp, HistoryWords.changedInLightroom, HistoryWords.beforeHistory] {
            XCTAssertTrue(EditWords.all.contains(words), words)
        }
        XCTAssertEqual(EditWords.resetToOriginal, "Reset to Original")
        XCTAssertEqual(HistoryWords.changedOutside, "Changed outside LightTable")
    }
}
