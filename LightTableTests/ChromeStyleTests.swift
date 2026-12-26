import XCTest

final class ChromeStyleTests: XCTestCase {
    func testChromeStyleRadiiAreSmallAndOrdered() {
        XCTAssertEqual(ChromeStyle.corner, 5)
        XCTAssertEqual(ChromeStyle.tileCorner, 4)
        XCTAssertEqual(ChromeStyle.chipCorner, 3)
        XCTAssertLessThanOrEqual(ChromeStyle.chipCorner, ChromeStyle.tileCorner)
        XCTAssertLessThanOrEqual(ChromeStyle.tileCorner, ChromeStyle.corner)
    }

    func testChromeStyleShadowsAndSizesAreQuiet() {
        XCTAssertEqual(ChromeStyle.hoverShadowRadius, 5)
        XCTAssertEqual(ChromeStyle.restShadowRadius, 2)
        XCTAssertEqual(ChromeStyle.cardPadding, 14)
        XCTAssertEqual(ChromeStyle.controlHeight, 28)
        XCTAssertGreaterThan(ChromeStyle.hairlineOpacity, 0)
        XCTAssertLessThan(ChromeStyle.hairlineOpacity, 0.3)
    }

    func testGlassEdgeIsFinerThanTheToolEdge() {
        XCTAssertGreaterThan(ChromeStyle.glassEdgeLineWidth, 0)
        XCTAssertLessThan(ChromeStyle.glassEdgeLineWidth, 1.5)
        XCTAssertGreaterThan(ChromeStyle.glassEdgeNudge, 0)
        XCTAssertLessThan(ChromeStyle.glassEdgeNudge, 1.5)
    }

    func testChromeStyleOverlayPanelIsMostlyOpaqueButNotSolid() {
        XCTAssertEqual(ChromeStyle.panelOpacity, 0.72)
        XCTAssertGreaterThan(ChromeStyle.panelOpacity, 0.5)
        XCTAssertLessThan(ChromeStyle.panelOpacity, 1)
    }

    func testChromeStyleValuesStayUnderTheSanityCaps() {
        XCTAssertLessThanOrEqual(ChromeStyle.corner, 6)
        XCTAssertLessThanOrEqual(ChromeStyle.tileCorner, 6)
        XCTAssertLessThanOrEqual(ChromeStyle.avatarCornerFraction, 0.16)
        XCTAssertLessThanOrEqual(ChromeStyle.hoverShadowRadius, 6)
        XCTAssertLessThanOrEqual(ChromeStyle.restShadowRadius, 3)
    }
}
