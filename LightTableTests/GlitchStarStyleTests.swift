import XCTest

final class GlitchStarStyleTests: XCTestCase {
    func testOffsetsScaleWithSize() {
        let small = GlitchStarStyle.ghosts(filled: true, size: 10)
        let large = GlitchStarStyle.ghosts(filled: true, size: 20)
        XCTAssertEqual(small.count, 2)
        XCTAssertEqual(large[0].dx, small[0].dx * 2, accuracy: 0.0001)
        XCTAssertEqual(large[1].dx, small[1].dx * 2, accuracy: 0.0001)
        XCTAssertEqual(abs(small[0].dx), 10 * GlitchStarStyle.offsetFraction, accuracy: 0.0001)
    }

    func testEmptyStarHasNoGhosts() {
        XCTAssertTrue(GlitchStarStyle.ghosts(filled: false, size: 14).isEmpty)
    }

    func testOpacitiesAreWithinUnitRange() {
        for ghost in GlitchStarStyle.ghosts(filled: true, size: 12) {
            XCTAssertGreaterThanOrEqual(ghost.opacity, 0)
            XCTAssertLessThanOrEqual(ghost.opacity, 1)
        }
    }

    func testGhostsSplitInOppositeDirections() {
        let ghosts = GlitchStarStyle.ghosts(filled: true, size: 12)
        XCTAssertLessThan(ghosts[0].dx, 0)
        XCTAssertEqual(ghosts[0].dy, 0)
        XCTAssertGreaterThan(ghosts[1].dx, 0)
        XCTAssertEqual(ghosts[1].dy, 0)
        XCTAssertNotEqual(ghosts[0], ghosts[1])
    }
}
