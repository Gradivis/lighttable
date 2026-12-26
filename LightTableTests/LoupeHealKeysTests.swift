import XCTest

@MainActor
final class LoupeHealKeysTests: XCTestCase {
    func testReturnIsDoneForTheHealToolAndNeverLeavesThePhoto() {
        XCTAssertEqual(OriginalLoupeModel.returnAction(cropApplied: false, healToolOpen: true), .closeHealTool,
                       "S5: Return with the heal tool open closes the tool, not the loupe")
        XCTAssertEqual(OriginalLoupeModel.returnAction(cropApplied: true, healToolOpen: false), .cropApplied)
        XCTAssertEqual(OriginalLoupeModel.returnAction(cropApplied: false, healToolOpen: false), .closeLoupe)
    }

    func testDeleteReachesTheHealToolUnlessANumberIsBeingTyped() {
        XCTAssertEqual(OriginalLoupeModel.deleteKey(typing: false, healToolShown: true), .deleteHealSelection)
        XCTAssertEqual(OriginalLoupeModel.deleteKey(typing: true, healToolShown: true), .leaveToTyping)
        XCTAssertEqual(OriginalLoupeModel.deleteKey(typing: false, healToolShown: false), .swallow)
    }

    func testSelectingAStrokeOrASpotTakesTheKeysBack() {
        XCTAssertTrue(OriginalLoupeModel.healSelectionTakesKeys(selectedSpot: nil, selectedStroke: "s5-stroke"),
                      "the yellow neural stroke: Delete must reach the loupe, not a field typed into before")
        XCTAssertTrue(OriginalLoupeModel.healSelectionTakesKeys(selectedSpot: 0, selectedStroke: nil))
        XCTAssertFalse(OriginalLoupeModel.healSelectionTakesKeys(selectedSpot: nil, selectedStroke: nil))
    }
}
