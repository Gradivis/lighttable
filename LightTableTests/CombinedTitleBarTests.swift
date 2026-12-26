//
//  CombinedTitleBarTests.swift
//  LightTableTests
//
//  Combined pass, phase E: a double-click on the top bar's empty strip zooms the
//  window as a title bar double-click does, never into full screen, and follows System Settings' choice.
//

import AppKit
import XCTest

@MainActor
final class CombinedTitleBarTests: XCTestCase {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    func testTheSystemSettingIsFollowedAndZoomIsTheDefault() {
        XCTAssertEqual(TitleBarDoubleClick.action(for: nil), .zoom)
        XCTAssertEqual(TitleBarDoubleClick.action(for: "Maximize"), .zoom)
        XCTAssertEqual(TitleBarDoubleClick.action(for: "Fill"), .zoom)
        XCTAssertEqual(TitleBarDoubleClick.action(for: "Minimize"), .minimize)
        XCTAssertEqual(TitleBarDoubleClick.action(for: "None"), .none)
        XCTAssertEqual(TitleBarDoubleClick.action(for: "Do Nothing"), .none)
    }

    func testZoomChangesTheFrameAndNeverEntersFullScreen() throws {
        let screen = try XCTUnwrap(NSScreen.main, "needs a display")
        let window = NSWindow(contentRect: NSRect(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.minY + 40, width: 420, height: 300),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let before = window.frame
        TitleBarDoubleClick.zoom.perform(on: window)
        XCTAssertFalse(window.styleMask.contains(.fullScreen), "Zoom, never full screen")
        XCTAssertNotEqual(window.frame, before, "the window was zoomed")
        TitleBarDoubleClick.zoom.perform(on: window)
        XCTAssertEqual(window.frame, before, "a second double-click puts it back")
        TitleBarDoubleClick.none.perform(on: window)
        XCTAssertEqual(window.frame, before)
    }

    /// The double-click is on the bar's background, behind its buttons, search field and switcher, so theirs stay theirs;
    /// and the window keeps its hidden title bar.
    func testOnlyTheBarsBackgroundTakesTheDoubleClick() throws {
        let theme = try String(contentsOf: repo.appending(path: "LightTable/Views/Theme.swift"), encoding: .utf8)
        XCTAssertTrue(theme.contains(".background { TitleBarStrip() }"))
        let strip = try XCTUnwrap(theme.range(of: "private struct TitleBarStrip").map { String(theme[$0.lowerBound...].prefix(900)) })
        XCTAssertTrue(strip.contains("onTapGesture(count: 2)"))
        XCTAssertTrue(strip.contains("TitleBarDoubleClick.current.perform"))
        XCTAssertFalse(strip.contains("toggleFullScreen"))
        let model = try String(contentsOf: repo.appending(path: "LightTable/Model/TitleBarDoubleClick.swift"), encoding: .utf8)
        XCTAssertFalse(model.contains("toggleFullScreen"))
        let app = try String(contentsOf: repo.appending(path: "LightTable/App/LightTableApp.swift"), encoding: .utf8)
        XCTAssertTrue(app.contains(".windowStyle(.hiddenTitleBar)"))
    }
}
