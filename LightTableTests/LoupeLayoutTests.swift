//
//  LoupeLayoutTests.swift
//  LightTableTests
//
//  Layout slice: the bars' content and order, the photo line, the window zoom, the Crop
//  section opening with the editor, and reset to the control's default. Nothing is deleted.
//

import Foundation
import LightTableKit
import XCTest

@MainActor
final class LoupeLayoutTests: XCTestCase {
    func testThePhotoLineComesFirstAndTheCameraLeadsIt() {
        let info = PhotoInfo(camera: "Canon EOS 5D Mark III", lens: "EF100mm f/2.8L", shutter: 1.0 / 1600, aperture: 3.2, iso: 640, focalLength: 100)
        XCTAssertEqual(info.cameraLine, "Canon EOS 5D Mark III · EF100mm f/2.8L")
        XCTAssertEqual(info.exposureLine, "100mm · f/3.2 · 1/1600 · ISO 640")
        XCTAssertEqual(info.line, "Canon EOS 5D Mark III · EF100mm f/2.8L · 100mm · f/3.2 · 1/1600 · ISO 640")
    }

    func testMissingFactsAreLeftOutAndAWholeNumberLosesItsPoint() {
        XCTAssertEqual(PhotoInfo().line, "")
        XCTAssertEqual(PhotoInfo(aperture: 8, iso: 100).exposureLine, "f/8 · ISO 100")
        XCTAssertEqual(PhotoInfo.shutterText(2), "2s")
        XCTAssertEqual(PhotoInfo.shutterText(0.5), "1/2")
    }

    func testAFileThatCannotBeReadHasNoFacts() {
        XCTAssertEqual(PhotoInfo.read(URL(fileURLWithPath: "/nonexistent/IMG_0001.CR3")), PhotoInfo())
    }

    /// 208-E1: decision mode keeps Develop and History only; the editor keeps every icon.
    func testDecisionModeRailKeepsOnlyDevelopAndHistory() {
        XCTAssertEqual(LoupeBars.tools(deciding: true).map(\.name), ["Develop", "History"])
        XCTAssertEqual(LoupeBars.tools(deciding: false).map(\.name), LoupeBars.rail.map(\.name))
        XCTAssertEqual(LoupeBars.tools(deciding: false).map(\.name), ["Develop", "Crop", "Retouch", "Red Eye", "Duplicate Photo", "Masks", "Presets", "History"])
    }

    func testDecisionModeOpensWithoutTheEditorAndWithoutBeforeAfter() {
        XCTAssertFalse(LoupeBars.opensWithEditor(deciding: true))
        XCTAssertTrue(LoupeBars.opensWithEditor(deciding: false))
        XCTAssertFalse(LoupeBars.showsBeforeAfter(deciding: true))
        XCTAssertTrue(LoupeBars.showsBeforeAfter(deciding: false))
    }

    func testTheRailHasDevelopLiveAndTheRestInert() {
        XCTAssertEqual(LoupeBars.rail.first?.name, "Develop")
        XCTAssertEqual(Array(LoupeBars.rail.map(\.name).suffix(1)), ["History"], "208-E: Arrange panels left the list; it sits alone at the foot")
        XCTAssertEqual(LoupeBars.arrange.name, "Arrange panels")
        XCTAssertTrue(LoupeBars.arrange.reorderTool)
        XCTAssertEqual(LoupeBars.rail.filter(\.reorderTool).map(\.name), [])
        XCTAssertEqual(LoupeBars.rail.filter(\.live).map(\.name), ["Develop", "Crop", "Retouch", "Red Eye", "Duplicate Photo", "Masks", "History"], "the crop tool is live since slice (a) step 2b, the heal tool since slice 6, History since H1, Red Eye since RE1")
        XCTAssertEqual(LoupeBars.rail.filter(\.redEyeTool).map(\.name), ["Red Eye"])
        XCTAssertEqual(LoupeBars.rail.filter(\.maskTool).map(\.name), ["Masks"])
        XCTAssertEqual(LoupeBars.rail.filter(\.historyTool).map(\.name), ["History"])
        XCTAssertEqual(LoupeBars.rail.filter(\.healTool).map(\.name), ["Retouch"])
        XCTAssertEqual(Array(LoupeBars.rail.map(\.name)[3...4]), ["Red Eye", "Duplicate Photo"])
        XCTAssertEqual(LoupeBars.rail.filter(\.duplicateTool).map(\.name), ["Duplicate Photo"])
        XCTAssertGreaterThan(LoupeBars.rail.count, 1)
    }

    func testPositionIsOneBased() {
        XCTAssertEqual(LoupeBars.position(6, of: 232), "7 of 232")
    }

    private final class FakeWindow: WindowZooming {
        var zooms = 0
        func zoom(_ sender: Any?) { zooms += 1 }
    }

    func testADoubleClickZoomsTheWindowAndASingleClickDoesNot() {
        let window = FakeWindow()
        XCTAssertFalse(WindowZoom.doubleClick(clickCount: 1, window: window))
        XCTAssertEqual(window.zooms, 0)
        XCTAssertTrue(WindowZoom.doubleClick(clickCount: 2, window: window))
        XCTAssertEqual(window.zooms, 1)
        XCTAssertFalse(WindowZoom.doubleClick(clickCount: 2, window: nil))
    }
}
