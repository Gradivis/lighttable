import XCTest

@MainActor
final class LoupeKeepsPictureTests: XCTestCase {
    func testAFailedRenderKeepsTheLastPictureOfTheSamePhoto() {
        XCTAssertTrue(OriginalLoupeModel.keepsLastPicture(renderFailed: true, sameOriginal: true))
    }

    func testAnotherPhotosPictureIsNeverKept() {
        XCTAssertFalse(OriginalLoupeModel.keepsLastPicture(renderFailed: true, sameOriginal: false))
    }

    func testNothingIsKeptWhenNothingFailed() {
        XCTAssertFalse(OriginalLoupeModel.keepsLastPicture(renderFailed: false, sameOriginal: true))
    }

    /// HEAL-FIX: a heal press (on the loupe's own picture, not the crop-off one) never asks for the render again, so the
    /// picture and the heal overlay stay put between the press and the release.
    func testOnlyADragOverTheCropOffPictureCountsInTheRenderKey() {
        XCTAssertFalse(OriginalLoupeModel.cropDragging(cropTool: false, toolDragging: true), "a heal press")
        XCTAssertFalse(OriginalLoupeModel.cropDragging(cropTool: false, toolDragging: false))
        XCTAssertTrue(OriginalLoupeModel.cropDragging(cropTool: true, toolDragging: true), "a crop, Red Eye or Lens Blur brush drag")
        XCTAssertFalse(OriginalLoupeModel.cropDragging(cropTool: true, toolDragging: false))
    }
}
