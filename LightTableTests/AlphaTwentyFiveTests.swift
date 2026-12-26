//
//  AlphaTwentyFiveTests.swift
//  LightTableTests
//
//  When the window's key monitor takes a quiet Escape (nothing to cancel), so AppKit never beeps for it, and when it
//  leaves Escape for whatever is there to cancel.
//

import XCTest

final class AlphaTwentyFiveTests: XCTestCase {
    private func escape(_ change: (inout BackKeyRule) -> Void = { _ in }) -> BackKeyRule {
        var rule = BackKeyRule(keyCode: BackKeyRule.escapeKeyCode, modifiers: [], inMainWindow: true, sheetOpen: false,
                               editingText: false, loupeOpen: false, canGoBack: true)
        change(&rule)
        return rule
    }

    func testAQuietEscapeIsTakenOnScreensWithNothingToCancel() {
        XCTAssertTrue(escape().takesQuietEscape, "Personas, Home, Clients, a client, Profiles, Settings")
        XCTAssertTrue(escape { $0.canGoBack = false }.takesQuietEscape, "the first picker too")
        XCTAssertTrue(escape { $0.modifiers = [.capsLock] }.takesQuietEscape, "Caps Lock is not a modifier held")
    }

    func testEscapeIsLeftForWhateverItCancels() {
        XCTAssertFalse(escape { $0.sheetOpen = true }.takesQuietEscape, "a sheet or alert closes")
        XCTAssertFalse(escape { $0.editingText = true }.takesQuietEscape, "a search or tag field ends editing")
        XCTAssertFalse(escape { $0.inMainWindow = false }.takesQuietEscape, "a popover, menu or the Settings window")
        XCTAssertFalse(escape { $0.loupeOpen = true }.takesQuietEscape, "the loupe closes")
        XCTAssertFalse(escape { $0.photosOnScreen = true }.takesQuietEscape, "the grid clears its selection")
    }

    func testOnlyAPlainEscapeIsTaken() {
        XCTAssertFalse(escape { $0.modifiers = [.command] }.takesQuietEscape)
        XCTAssertFalse(escape { $0.modifiers = [.option] }.takesQuietEscape)
        XCTAssertFalse(escape { $0.keyCode = BackKeyRule.deleteKeyCode }.takesQuietEscape)
        XCTAssertFalse(escape { $0.keyCode = 0 }.takesQuietEscape, "other unsupported keys keep AppKit's beep")
    }

    func testEscapeNeverGoesBack() {
        XCTAssertFalse(escape().goesBack)
        XCTAssertFalse(escape { $0.loupeOpen = true }.stopsInLoupe)
    }
}
