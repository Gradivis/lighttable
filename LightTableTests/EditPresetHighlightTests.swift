import XCTest

@MainActor
final class EditPresetHighlightTests: XCTestCase {
    private let listed = ["a", "b", "c"]

    func testOnlyTheAppliedListedPresetIsHighlighted() {
        let mark = EditPresetPanel.AppliedMark(presetID: "b", amount: 100)
        XCTAssertTrue(EditPresetPanel.isHighlighted(presetID: "b", mark: mark, listedIDs: listed))
        XCTAssertFalse(EditPresetPanel.isHighlighted(presetID: "a", mark: mark, listedIDs: listed))
    }

    func testNothingAppliedHighlightsNothing() {
        for id in listed {
            XCTAssertFalse(EditPresetPanel.isHighlighted(presetID: id, mark: nil, listedIDs: listed))
        }
    }

    func testAppliedPresetMissingFromTheListHighlightsNothing() {
        let mark = EditPresetPanel.AppliedMark(presetID: "gone", amount: 60)
        for id in listed {
            XCTAssertFalse(EditPresetPanel.isHighlighted(presetID: id, mark: mark, listedIDs: listed))
        }
        XCTAssertFalse(EditPresetPanel.isHighlighted(presetID: "gone", mark: mark, listedIDs: listed))
    }

    func testAnEmptyListHighlightsNothing() {
        let mark = EditPresetPanel.AppliedMark(presetID: "a", amount: 100)
        XCTAssertFalse(EditPresetPanel.isHighlighted(presetID: "a", mark: mark, listedIDs: []))
    }
}
