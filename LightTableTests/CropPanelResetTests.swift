//
//  CropPanelResetTests.swift
//  LightTableTests
//
//  The Crop section's Reset: live while a crop rectangle exists, and it clears that rectangle. Other sections are unchanged.
//

import XCTest

final class CropPanelResetTests: XCTestCase {
    private func document(rect: [Double]) -> String {
        """
        {"orientation":"Normal","crop":{"flip_h":false,"flip_v":false,"geometry":{"angle":0,"rect":{"x0":\(rect[0]),"y0":\(rect[1]),"x1":\(rect[2]),"y1":\(rect[3])}}}}
        """
    }

    private var cropped: String { document(rect: [0.25, 0.25, 0.75, 0.75]) }
    private var uncropped: String { document(rect: [0, 0, 1, 1]) }

    func testCropPanelHasEditsWhenCroppedEvenIfControlsAreAtDefault() {
        XCTAssertTrue(LightroomLayout.hasEditsToReset(panelID: "crop", controlsChanged: false, document: cropped))
    }

    func testCropPanelHasNothingToResetWhenUncroppedAndControlsAtDefault() {
        XCTAssertFalse(LightroomLayout.hasEditsToReset(panelID: "crop", controlsChanged: false, document: uncropped))
    }

    func testChangedControlsAlwaysCount() {
        XCTAssertTrue(LightroomLayout.hasEditsToReset(panelID: "crop", controlsChanged: true, document: uncropped))
    }

    func testOtherPanelsIgnoreTheCrop() {
        XCTAssertFalse(LightroomLayout.hasEditsToReset(panelID: "basic", controlsChanged: false, document: cropped))
    }

    func testOnlyCropClearsTheCrop() {
        XCTAssertTrue(LightroomLayout.clearsCrop(panelID: "crop"))
        XCTAssertFalse(LightroomLayout.clearsCrop(panelID: "basic"))
    }
}
