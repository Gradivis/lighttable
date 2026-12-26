import XCTest

final class ReorderSlotTests: XCTestCase {
    private let s5SectionHeights: [CGFloat] = [24, 24, 24, 24, 24]

    func testUnmeasuredRowsNoLongerSnapToTheEnds() {
        // The S5 bug: no row measured, so every height was zero and only first or last could be reached.
        let unmeasured: [CGFloat] = [0, 0, 0, 0, 0]
        XCTAssertEqual(ReorderSlot.target(forOffset: 30, rowHeights: unmeasured, from: 0), 1)
        XCTAssertEqual(ReorderSlot.target(forOffset: 50, rowHeights: unmeasured, from: 0), 2)
        XCTAssertEqual(ReorderSlot.target(forOffset: -30, rowHeights: unmeasured, from: 4), 3)
    }

    func testAMissingHeightTakesTheMeanOfTheMeasuredOnes() {
        XCTAssertEqual(ReorderSlot.filled([20, 0, 40]), [20, 30, 40])
        XCTAssertEqual(ReorderSlot.filled([0, 0]), [ReorderSlot.unmeasuredHeight, ReorderSlot.unmeasuredHeight])
        XCTAssertEqual(ReorderSlot.filled([]), [])
    }

    func testEveryMiddleSlotCanBeReached() {
        for target in 0..<s5SectionHeights.count {
            let offset = CGFloat(target - 4) * 24
            XCTAssertEqual(ReorderSlot.target(forOffset: offset, rowHeights: s5SectionHeights, from: 4), target)
        }
        for target in 0..<s5SectionHeights.count {
            XCTAssertEqual(ReorderSlot.target(forOffset: CGFloat(target) * 24, rowHeights: s5SectionHeights, from: 0), target)
        }
    }

    func testATallExpandedSectionDecidesFromItsHeadingNotItsMiddle() {
        // Crop expanded (300 high) dragged down by its grip: 20 points down is still its own place, 30 lands in row 1.
        let heights: [CGFloat] = [300, 24, 24]
        XCTAssertEqual(ReorderSlot.target(forOffset: 20, rowHeights: heights, from: 0), 0)
        XCTAssertEqual(ReorderSlot.target(forOffset: 300, rowHeights: heights, from: 0), 1)
        XCTAssertEqual(ReorderSlot.target(forOffset: 330, rowHeights: heights, from: 0), 2)
    }

    func testTheInsertionLineSitsOnTheTargetRowsFarSide() {
        XCTAssertEqual(ReorderSlot.lineEdge(index: 2, from: 0, target: 2), .bottom, "moving down: below the row it passes")
        XCTAssertEqual(ReorderSlot.lineEdge(index: 1, from: 3, target: 1), .top, "moving up: above the row it passes")
        XCTAssertNil(ReorderSlot.lineEdge(index: 1, from: 0, target: 2), "only the target row carries it")
        XCTAssertNil(ReorderSlot.lineEdge(index: 2, from: 2, target: 2), "no line while the row is still in its place")
    }

    func testPhotoPanelUsesTheSameDecision() {
        XCTAssertEqual(PhotoPanelModel.target(forOffset: 30, rowHeights: [0, 0, 0], from: 0),
                       ReorderSlot.target(forOffset: 30, rowHeights: [0, 0, 0], from: 0))
    }
}
