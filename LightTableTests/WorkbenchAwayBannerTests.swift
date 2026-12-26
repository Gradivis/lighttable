import XCTest

final class WorkbenchAwayBannerTests: XCTestCase {
    private let folder = URL(filePath: "/Volumes/Spare/Working", directoryHint: .isDirectory)

    func testHiddenForTheExamplePhotoshoot() {
        XCTAssertEqual(WorkbenchAwayState.of(away: true, demo: true, chosen: nil), .hidden)
        XCTAssertEqual(WorkbenchAwayState.of(away: true, demo: true, chosen: folder), .hidden)
    }

    func testHiddenWhileTheWorkbenchIsConnected() {
        XCTAssertEqual(WorkbenchAwayState.of(away: false, demo: false, chosen: nil), .hidden)
        XCTAssertEqual(WorkbenchAwayState.of(away: false, demo: false, chosen: folder), .hidden)
    }

    func testNoneChosenWhenAwayWithoutAFolder() {
        XCTAssertEqual(WorkbenchAwayState.of(away: true, demo: false, chosen: nil), .noneChosen)
    }

    func testChosenWhenAwayWithAFolder() {
        XCTAssertEqual(WorkbenchAwayState.of(away: true, demo: false, chosen: folder), .chosen(folder))
    }
}
