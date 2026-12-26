import XCTest

final class BrushKeysTests: XCTestCase {
    func testBracketsSizeAndShiftBracketsFeatherAndNothingElseIsABrushKey() {
        XCTAssertEqual(BrushKey.of("["), .smaller)
        XCTAssertEqual(BrushKey.of("]"), .larger)
        XCTAssertEqual(BrushKey.of("{"), .harder, "Shift-[ arrives as {")
        XCTAssertEqual(BrushKey.of("}"), .softer)
        XCTAssertNil(BrushKey.of("b"))
        XCTAssertNil(BrushKey.of(""))
    }

    func testASizeKeyStepsByTheSameShareAndStopsAtTheRange() {
        let range = 0.001...0.25
        XCTAssertEqual(BrushKey.larger.size(0.02, in: range), 0.023, accuracy: 1e-12)
        XCTAssertEqual(BrushKey.smaller.size(0.023, in: range), 0.02, accuracy: 1e-12)
        XCTAssertEqual(BrushKey.larger.size(0.24, in: range), 0.25)
        XCTAssertEqual(BrushKey.smaller.size(0.001, in: range), 0.001)
        XCTAssertEqual(BrushKey.harder.size(0.02, in: range), 0.02, "a feather key leaves the size")
    }

    func testAFeatherKeyStepsByTenAndStopsAtItsEnds() {
        XCTAssertEqual(BrushKey.softer.feather(50), 60)
        XCTAssertEqual(BrushKey.harder.feather(50), 40)
        XCTAssertEqual(BrushKey.softer.feather(95), 100)
        XCTAssertEqual(BrushKey.harder.feather(5), 0)
        XCTAssertEqual(BrushKey.larger.feather(50), 50, "a size key leaves the feather")
    }
}
