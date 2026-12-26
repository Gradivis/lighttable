//
//  BeepGuardTests.swift
//  LightTableTests
//
//  The check-mode beep guard: an unhandled key that reaches the end of the responder chain (a window's, or the
//  application's) is swallowed and counted instead of reaching NSBeep, and nothing else changes. The unswallowed keyDown
//  path is not exercised here, because it would really beep.
//

import AppKit
import XCTest

@MainActor
final class BeepGuardTests: XCTestCase {
    override func setUp() {
        BeepGuard.install()
        BeepGuard.reset()
    }

    override func tearDown() {
        BeepGuard.swallowing = false
        BeepGuard.reset()
    }

    private let keyDown = #selector(NSResponder.keyDown(with:))

    func testAnUnhandledKeyAtAWindowOrTheApplicationIsSwallowedAndCountedNotBeeped() {
        BeepGuard.swallowing = true
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: [.titled], backing: .buffered, defer: true)
        window.noResponder(for: keyDown)
        NSApplication.shared.noResponder(for: keyDown)
        NSResponder().noResponder(for: keyDown)
        XCTAssertEqual(BeepGuard.swallowed, 3)
        XCTAssertEqual(BeepGuard.beeps, 0, "nothing reached NSBeep")
    }

    func testOtherSelectorsAndNormalUseGoToAppKitUntouched() {
        BeepGuard.swallowing = true
        NSResponder().noResponder(for: #selector(NSResponder.mouseDown(with:)))
        XCTAssertEqual(BeepGuard.swallowed, 0, "only keys are swallowed")
        BeepGuard.swallowing = false
        NSResponder().noResponder(for: #selector(NSResponder.mouseDown(with:)))
        XCTAssertEqual(BeepGuard.beeps, 0, "a mouse event never beeps")
    }

    /// NSBeep itself, AppKit's own callers included: counted and kept silent while swallowing. NSBeep is called only
    /// once the hook is confirmed in place, so a failed hook can never make a sound here.
    func testNSBeepItselfIsCountedAndSilencedWhileSwallowing() throws {
        XCTAssertTrue(BeepGuard.nsBeepHooked, "the NSBeep hook is in place on this macOS")
        try XCTSkipUnless(BeepGuard.nsBeepHooked)
        BeepGuard.swallowing = true
        NSSound.beep()
        NSSound.beep()
        XCTAssertEqual(BeepGuard.beeps, 2)
        XCTAssertEqual(BeepGuard.swallowed, 0, "NSBeep is not an unhandled key")
    }

    /// A command nothing in the app handles reaches NSBeep through AppKit itself, and is counted (and silenced).
    func testACommandNothingHandlesIsCountedAsABeep() throws {
        try XCTSkipUnless(BeepGuard.nsBeepHooked)
        BeepGuard.swallowing = true
        NSApplication.shared.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        XCTAssertEqual(BeepGuard.beeps, 1)
    }

    func testInstallingTwiceHooksOnce() {
        BeepGuard.install()
        BeepGuard.swallowing = true
        NSResponder().noResponder(for: keyDown)
        XCTAssertEqual(BeepGuard.swallowed, 1)
    }
}
