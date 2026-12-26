import XCTest

final class PanelHeaderStyleTests: XCTestCase {
    func testPanelHeaderSizesStaySmall() {
        XCTAssertEqual(ChromeStyle.panelTitleSize, 12)
        XCTAssertEqual(ChromeStyle.sectionTitleSize, 12)
        XCTAssertEqual(ChromeStyle.subheadingSize, 11)
        XCTAssertEqual(ChromeStyle.resetSize, 11)
        XCTAssertLessThanOrEqual(ChromeStyle.subheadingSize, ChromeStyle.sectionTitleSize)
    }

    func testPanelHeaderTextIsMuted() {
        XCTAssertEqual(ChromeStyle.subheadingOpacity, 0.5)
        XCTAssertEqual(ChromeStyle.resetOpacity, 0.55)
        XCTAssertGreaterThanOrEqual(ChromeStyle.hairlineOpacity, 0.10)
        XCTAssertLessThanOrEqual(ChromeStyle.hairlineOpacity, 0.18)
    }

    /// TITLE1: an open section's title is a little larger and fits the header's one height; the divider is a single
    /// line about 1 pt, stronger than the old 0.07, still a rule, with more room above it than below.
    func testOpenTitlesAndDividers() {
        XCTAssertGreaterThan(ChromeStyle.expandedSectionTitleSize, ChromeStyle.sectionTitleSize)
        XCTAssertLessThanOrEqual(ChromeStyle.expandedSectionTitleSize, 16)
        XCTAssertGreaterThanOrEqual(ChromeStyle.sectionHeaderHeight, ChromeStyle.expandedSectionTitleSize + 4)
        XCTAssertEqual(ChromeStyle.dividerWidth, 1)
        XCTAssertGreaterThan(ChromeStyle.dividerOpacity, 0.07)
        XCTAssertLessThanOrEqual(ChromeStyle.dividerOpacity, 0.6)
        XCTAssertGreaterThan(ChromeStyle.groupHeadingSize, ChromeStyle.subheadingSize)
        XCTAssertLessThan(ChromeStyle.groupHeadingSize, ChromeStyle.expandedSectionTitleSize)
        XCTAssertGreaterThan(ChromeStyle.dividerSpaceAbove, ChromeStyle.dividerSpaceBelow)
        XCTAssertGreaterThan(ChromeStyle.sectionSpacing, 4)
    }

    /// SCROLL1: the side panels' scrollers are dimmer than AppKit's but never so faint they can't be found.
    func testScrollersAreDimButVisible() {
        XCTAssertLessThan(ChromeStyle.scrollerOpacity, 1)
        XCTAssertGreaterThanOrEqual(ChromeStyle.scrollerOpacity, 0.3)
        XCTAssertGreaterThan(ChromeStyle.scrollerGutter, 0)
    }
}
