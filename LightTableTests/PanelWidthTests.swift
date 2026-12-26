import XCTest

/// The two side panels (photoshoot info column, loupe Edit panel) drag between 240 pt and half the window.
final class PanelWidthTests: XCTestCase {
    func testClampBelowLeastGivesLeast() {
        XCTAssertEqual(InfoColumnWidth.clamped(100, window: 1000), 240)
        XCTAssertEqual(EditPanel.clamped(100, window: 1000), 240)
    }

    func testClampAboveHalfTheWindowGivesHalf() {
        XCTAssertEqual(InfoColumnWidth.clamped(900, window: 1000), 500)
        XCTAssertEqual(EditPanel.clamped(900, window: 1000), 500)
    }

    func testMaximumIsHalfTheWindowButNeverUnderLeast() {
        XCTAssertEqual(InfoColumnWidth.most(inWindow: 1000), 500)
        XCTAssertEqual(InfoColumnWidth.most(inWindow: 300), 240)
    }

    func testDraggingLeftWidensAndRightNarrows() {
        XCTAssertEqual(InfoColumnWidth.dragged(from: 300, translation: -50, window: 1000), 350)
        XCTAssertEqual(InfoColumnWidth.dragged(from: 300, translation: 50, window: 1000), 250)
        XCTAssertEqual(EditPanel.dragged(from: 300, translation: -50, window: 1000), 350)
        XCTAssertEqual(EditPanel.dragged(from: 300, translation: 50, window: 1000), 250)
    }

    func testEditPanelDefaultFitsA1200Window() {
        XCTAssertEqual(EditPanel.clamped(EditPanel.width, window: 1200), EditPanel.width)
    }
}
