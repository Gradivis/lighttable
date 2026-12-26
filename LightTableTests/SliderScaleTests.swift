import XCTest

/// Uses the example range 2000...50000 (not read from the real Temp control).
final class SliderScaleTests: XCTestCase {
    private let lo = 2000.0
    private let hi = 50000.0

    func testRoundTripAcrossRange() {
        for value in [2000.0, 2500, 3200, 5000, 6500, 10000, 25000, 50000] {
            let p = SliderScale.logarithmic.position(of: value, min: lo, max: hi)
            let back = SliderScale.logarithmic.value(at: p, min: lo, max: hi)
            XCTAssertEqual(back, value, accuracy: value * 1e-9)
        }
    }

    func testPositionIsMonotonic() {
        var last = -1.0
        for value in stride(from: lo, through: hi, by: 500) {
            let p = SliderScale.logarithmic.position(of: value, min: lo, max: hi)
            XCTAssertGreaterThan(p, last)
            last = p
        }
    }

    func testDefaultSitsWellInsideTrack() {
        // ln(3.25) / ln(25) = 0.366
        let p = SliderScale.logarithmic.position(of: 6500, min: lo, max: hi)
        XCTAssertEqual(p, 0.366, accuracy: 0.001)
        XCTAssertGreaterThan(p, 0.3)
    }

    func testEndpoints() {
        XCTAssertEqual(SliderScale.logarithmic.position(of: lo, min: lo, max: hi), 0, accuracy: 1e-12)
        XCTAssertEqual(SliderScale.logarithmic.position(of: hi, min: lo, max: hi), 1, accuracy: 1e-12)
        XCTAssertEqual(SliderScale.logarithmic.value(at: 0, min: lo, max: hi), lo, accuracy: 1e-9)
        XCTAssertEqual(SliderScale.logarithmic.value(at: 1, min: lo, max: hi), hi, accuracy: 1e-6)
    }

    func testClampsOutsideRange() {
        XCTAssertEqual(SliderScale.logarithmic.position(of: 100, min: lo, max: hi), 0)
        XCTAssertEqual(SliderScale.logarithmic.position(of: 90000, min: lo, max: hi), 1)
        XCTAssertEqual(SliderScale.logarithmic.value(at: -1, min: lo, max: hi), lo, accuracy: 1e-9)
        XCTAssertEqual(SliderScale.logarithmic.value(at: 2, min: lo, max: hi), hi, accuracy: 1e-6)
    }

    func testLinearIsIdentityMapping() {
        let p = SliderScale.linear.position(of: 6500, min: lo, max: hi)
        XCTAssertEqual(p, (6500 - lo) / (hi - lo), accuracy: 1e-12)
        XCTAssertEqual(SliderScale.linear.value(at: p, min: lo, max: hi), 6500, accuracy: 1e-9)
    }

    func testLogarithmicFallsBackToLinearWhenMinNotPositive() {
        let p = SliderScale.logarithmic.position(of: 0, min: -1, max: 1)
        XCTAssertEqual(p, 0.5, accuracy: 1e-12)
    }

    func testOnlyTempIsLogarithmic() {
        XCTAssertEqual(SliderScale.scale(forControl: "wb.temp"), .logarithmic)
        XCTAssertEqual(SliderScale.scale(forControl: "wb.tint"), .linear)
        XCTAssertEqual(SliderScale.scale(forControl: "exposure"), .linear)
    }
}
