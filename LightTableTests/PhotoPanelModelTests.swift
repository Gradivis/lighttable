import XCTest

final class PhotoPanelModelTests: XCTestCase {
    private typealias Section = PhotoPanelModel.Section

    func testDefaultOrderAndState() {
        let model = PhotoPanelModel()
        XCTAssertEqual(model.order, [.rating, .contentRating, .licensing, .info])
        XCTAssertTrue(model.collapsed.isEmpty)
        XCTAssertFalse(model.isOpen)
    }

    func testMovedBeforeATarget() {
        let model = PhotoPanelModel()
        XCTAssertEqual(model.moved(.licensing, before: .rating), [.licensing, .rating, .contentRating, .info])
        XCTAssertEqual(model.moved(.rating, before: .licensing), [.contentRating, .rating, .licensing, .info])
    }

    func testMovedToTheEnd() {
        XCTAssertEqual(PhotoPanelModel().moved(.rating, before: nil), [.contentRating, .licensing, .info, .rating])
    }

    func testMovedOntoItselfChangesNothing() {
        XCTAssertEqual(PhotoPanelModel().moved(.contentRating, before: .contentRating), PhotoPanelModel.defaultOrder)
    }

    func testStoredOrderToleratesUnknownMissingAndDuplicate() {
        let tidy = PhotoPanelModel.tidied(["licensing", "bogus", "licensing", "rating"])
        XCTAssertEqual(tidy, [.licensing, .contentRating, .rating, .info])
    }

    func testAnOrderSavedBeforeInfoGetsItAppendedAtTheEnd() {
        XCTAssertEqual(PhotoPanelModel.tidied(["licensing", "rating", "contentRating"]), [.licensing, .rating, .contentRating, .info])
        let old = PhotoPanelModel(decoding: "1|rating,contentRating,licensing|licensing")
        XCTAssertEqual(old.order, [.rating, .contentRating, .licensing, .info])
        XCTAssertEqual(old.collapsed, [.licensing])
    }

    func testCollapseToggle() {
        var model = PhotoPanelModel()
        model.toggleCollapsed(.licensing)
        XCTAssertTrue(model.collapsed.contains(.licensing))
        model.toggleCollapsed(.licensing)
        XCTAssertTrue(model.collapsed.isEmpty)
    }

    func testPersistenceRoundTrip() {
        var model = PhotoPanelModel()
        model.isOpen = true
        model.order = model.moved(.licensing, before: .rating)
        model.toggleCollapsed(.contentRating)
        XCTAssertEqual(PhotoPanelModel(decoding: model.encoded), model)
    }

    func testGarbageFallsBackToDefault() {
        XCTAssertEqual(PhotoPanelModel(decoding: "zzz"), PhotoPanelModel())
        XCTAssertEqual(PhotoPanelModel(decoding: ""), PhotoPanelModel())
        XCTAssertEqual(PhotoPanelModel(decoding: "1|nonsense|??"), PhotoPanelModel(isOpen: true))
    }

    private let s1xHeights: [CGFloat] = [30, 50, 20]

    func testTargetStaysPutForASmallDrag() {
        XCTAssertEqual(PhotoPanelModel.target(forOffset: 0, rowHeights: s1xHeights, from: 1), 1)
        XCTAssertEqual(PhotoPanelModel.target(forOffset: 10, rowHeights: s1xHeights, from: 1), 1)
    }

    func testTargetFollowsTheRowCentreDownAndUp() {
        // Row 0's centre is at 15; 40 down puts it at 55, inside row 1 (30..<80).
        XCTAssertEqual(PhotoPanelModel.target(forOffset: 40, rowHeights: s1xHeights, from: 0), 1)
        XCTAssertEqual(PhotoPanelModel.target(forOffset: 70, rowHeights: s1xHeights, from: 0), 2)
        // Row 2's centre is at 90; 70 up puts it at 20, inside row 0.
        XCTAssertEqual(PhotoPanelModel.target(forOffset: -70, rowHeights: s1xHeights, from: 2), 0)
    }

    func testTargetIsClampedToTheList() {
        XCTAssertEqual(PhotoPanelModel.target(forOffset: 5000, rowHeights: s1xHeights, from: 0), 2)
        XCTAssertEqual(PhotoPanelModel.target(forOffset: -5000, rowHeights: s1xHeights, from: 2), 0)
        XCTAssertEqual(PhotoPanelModel.target(forOffset: 10, rowHeights: [], from: 0), 0)
        XCTAssertEqual(PhotoPanelModel.target(forOffset: 10, rowHeights: s1xHeights, from: 9), 9)
    }

    func testMovedToAnIndex() {
        let model = PhotoPanelModel()
        XCTAssertEqual(model.moved(.rating, toIndex: 2), [.contentRating, .licensing, .rating, .info])
        XCTAssertEqual(model.moved(.licensing, toIndex: 0), [.licensing, .rating, .contentRating, .info])
        XCTAssertEqual(model.moved(.contentRating, toIndex: 1), model.order)
        XCTAssertEqual(model.moved(.rating, toIndex: 99), [.contentRating, .licensing, .info, .rating])
    }

    func testLeftPanelCollapsesFurtherThanTheRightOne() {
        let least = PhotoPanelModel.leastWidth
        XCTAssertEqual(PhotoPanelModel.clampedWidth(10, window: 2000), least)
        XCTAssertEqual(PhotoPanelModel.clampedWidth(5000, window: 2000), 1000)
        XCTAssertEqual(PhotoPanelModel.clampedWidth(300, window: 2000), 300)
        XCTAssertEqual(EditPanel.clamped(10, window: 2000), 240, "the right panel keeps its own minimum")
    }

    func testLeastWidthFitsTheWordLicensingWithAFewPointsToSpare() {
        XCTAssertEqual(PhotoPanelModel.longestTitleWord, "Licensing")
        let longest = PhotoPanelModel.Section.allCases.flatMap { $0.title.split(separator: " ") }.max { $0.count < $1.count }
        XCTAssertEqual(longest.map { String($0) }, "Licensing","the measured word is still the longest title word")
        XCTAssertGreaterThan(PhotoPanelModel.titleWordWidth, 30)
        XCTAssertLessThan(PhotoPanelModel.titleWordWidth, 80)
        XCTAssertEqual(PhotoPanelModel.leastWidth,
                       PhotoPanelModel.headerChrome + PhotoPanelModel.titleWordWidth + PhotoPanelModel.titleSlack)
        XCTAssertTrue((2...3).contains(PhotoPanelModel.titleSlack))
    }
}
