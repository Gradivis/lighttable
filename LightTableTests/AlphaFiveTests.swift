//
//  AlphaFiveTests.swift
//  LightTableTests
//
//  When the picker shows its Unassigned card, when the Delete key goes Back, and what Back's label points at.
//

import XCTest

final class AlphaFiveTests: XCTestCase {
    // MARK: Unassigned card

    func testUnassignedShowsOnlyWhileAGalleryIsUnassigned() {
        XCTAssertFalse(Library.showsUnassigned([]), "no galleries, no card")
        XCTAssertFalse(Library.showsUnassigned([.persona("studio"), .persona("portfolio")]), "every gallery has a persona")
        XCTAssertTrue(Library.showsUnassigned([.persona("studio"), .unassigned]), "it comes back for one unassigned gallery")
    }

    // MARK: The Delete key

    private func rule(_ change: (inout BackKeyRule) -> Void = { _ in }) -> BackKeyRule {
        var rule = BackKeyRule(keyCode: BackKeyRule.deleteKeyCode, modifiers: [], inMainWindow: true, sheetOpen: false,
                               editingText: false, loupeOpen: false, canGoBack: true)
        change(&rule)
        return rule
    }

    func testDeleteGoesBackOnAPlainScreen() {
        XCTAssertTrue(rule().goesBack)
        XCTAssertTrue(rule { $0.modifiers = [.capsLock] }.goesBack, "Caps Lock is not a modifier held")
    }

    func testDeleteNeverGoesBackWhileEditingOrOverSomething() {
        XCTAssertFalse(rule { $0.editingText = true }.goesBack, "a text, tag or search field keeps its Backspace")
        XCTAssertFalse(rule { $0.sheetOpen = true }.goesBack, "nor under a sheet or alert")
        XCTAssertFalse(rule { $0.inMainWindow = false }.goesBack, "nor in Settings or a popover")
        XCTAssertFalse(rule { $0.loupeOpen = true }.goesBack, "in the loupe Delete does nothing; Esc closes it")
        XCTAssertFalse(rule { $0.canGoBack = false }.goesBack, "nor on the first screen")
    }

    func testOnlyAPlainDeleteGoesBack() {
        XCTAssertFalse(rule { $0.modifiers = [.command] }.goesBack, "⌘⌫ is left alone")
        XCTAssertFalse(rule { $0.modifiers = [.option] }.goesBack)
        XCTAssertFalse(rule { $0.modifiers = [.shift] }.goesBack)
        XCTAssertFalse(rule { $0.keyCode = 117 }.goesBack, "forward delete is not Back")
        XCTAssertFalse(rule { $0.keyCode = 0 }.goesBack)
    }

    func testTheLoupeTakesDeleteBeforeAnyView() {
        XCTAssertTrue(rule { $0.loupeOpen = true }.stopsInLoupe, "the monitor takes it, so it never reaches the grid")
        XCTAssertFalse(rule().stopsInLoupe, "on the grid it goes Back instead")
        XCTAssertFalse(rule { $0.loupeOpen = true; $0.editingText = true }.stopsInLoupe)
        XCTAssertFalse(rule { $0.loupeOpen = true; $0.sheetOpen = true }.stopsInLoupe)
        XCTAssertFalse(rule { $0.loupeOpen = true; $0.modifiers = [.command] }.stopsInLoupe)
        XCTAssertFalse(rule { $0.loupeOpen = true; $0.keyCode = 117 }.stopsInLoupe)
    }

    // MARK: Back's label

    func testPreviousIsWhereBackGoesAndHistoryIsUnchanged() {
        let a = URL(fileURLWithPath: "/tmp/a")
        let nav = Navigator(start: .personas)
        XCTAssertNil(nav.previous)
        nav.choose(.persona("studio"))
        nav.go(.gallery(a, .photos))
        nav.go(.gallery(a, .settings))
        XCTAssertEqual(nav.previous?.screen, .gallery(a, .photos))
        XCTAssertEqual(nav.previous?.scope, .persona("studio"))
        XCTAssertEqual(nav.history, [.personas, .home, .gallery(a, .photos), .gallery(a, .settings)], "reading it changes nothing")
        nav.back()
        nav.back()
        XCTAssertEqual(nav.previous?.screen, .personas)
        XCTAssertEqual(nav.previous?.scope, .unassigned)
    }

    func testSectionShortcutsAreOneToThree() {
        XCTAssertEqual(GalleryTab.allCases.map(\.shortcut), ["1", "2", "3"])
    }
}
