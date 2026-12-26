import XCTest

final class GradingWheelMathsTests: XCTestCase {
    func testControlIDsAndZoneOrder() {
        XCTAssertEqual(GradingWheel.zones, ["global", "highlights", "midtones", "shadows"])
        XCTAssertEqual(GradingWheel.controlIDs(for: "midtones"), ["grading.midtones.hue", "grading.midtones.sat", "grading.midtones.lum"])
    }

    func testEveryWheelIDIsPlacedInTheGradingPanel() {
        let placed = Set(LightroomLayout.table.first { $0.id == "colorGrading" }?.ids ?? [])
        XCTAssertTrue(GradingWheel.wheelIDs.isSubset(of: placed))
        XCTAssertTrue(placed.contains("grading.blending") && placed.contains("grading.balance"))
    }

    func testPointAtCentreRimAndQuarterTurn() {
        let centre = GradingWheel.point(hue: 120, sat: 0, radius: 50)
        XCTAssertEqual(centre.x, 0, accuracy: 1e-9)
        XCTAssertEqual(centre.y, 0, accuracy: 1e-9)
        let right = GradingWheel.point(hue: 0, sat: 100, radius: 50)
        XCTAssertEqual(right.x, 50, accuracy: 1e-9)
        let down = GradingWheel.point(hue: 90, sat: 50, radius: 50)
        XCTAssertEqual(down.x, 0, accuracy: 1e-9)
        XCTAssertEqual(down.y, 25, accuracy: 1e-9)
    }

    func testHueSatRoundTrip() {
        let p = GradingWheel.point(hue: 210, sat: 64, radius: 40)
        let back = GradingWheel.hueSat(dx: p.x, dy: p.y, radius: 40, currentHue: 0)
        XCTAssertEqual(back.hue, 210, accuracy: 1e-6)
        XCTAssertEqual(back.sat, 64, accuracy: 1e-6)
    }

    func testCentreKeepsTheHueAndOutsideClampsToTheRim() {
        XCTAssertEqual(GradingWheel.hueSat(dx: 0, dy: 0, radius: 40, currentHue: 77).hue, 77)
        XCTAssertEqual(GradingWheel.hueSat(dx: 0, dy: 0, radius: 40, currentHue: 77).sat, 0)
        let out = GradingWheel.hueSat(dx: 400, dy: 0, radius: 40, currentHue: 5)
        XCTAssertEqual(out.sat, 100, accuracy: 1e-9)
        XCTAssertEqual(out.hue, 0, accuracy: 1e-9)
    }

    func testNegativeAnglesWrapIntoZeroTo360() {
        XCTAssertEqual(GradingWheel.hueSat(dx: 0, dy: -10, radius: 40, currentHue: 0).hue, 270, accuracy: 1e-9)
    }

    func testLuminanceArcMapping() {
        XCTAssertEqual(GradingWheel.arcAngle(forLum: 100), -50, accuracy: 1e-9)
        XCTAssertEqual(GradingWheel.arcAngle(forLum: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(GradingWheel.arcAngle(forLum: -100), 50, accuracy: 1e-9)
        XCTAssertEqual(GradingWheel.lum(forArcAngle: -25), 50, accuracy: 1e-9)
        XCTAssertEqual(GradingWheel.lum(forArcAngle: 90), -100, accuracy: 1e-9)
    }

    func testHasEditsWhenAnyOfTheThreeIsOffDefault() {
        XCTAssertFalse(GradingWheel.hasEdits("global") { _ in true })
        XCTAssertTrue(GradingWheel.hasEdits("global") { $0 != "grading.global.lum" })
    }
}
