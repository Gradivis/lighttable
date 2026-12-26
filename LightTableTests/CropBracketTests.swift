//
//  CropBracketTests.swift
//  LightTableTests
//
//  The crop frame's corner brackets (CropOverlay.brackets): one L per corner, along the two adjacent edges.
//

import XCTest

final class CropBracketTests: XCTestCase {
    private let quad = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 60), CGPoint(x: 0, y: 60)]

    func testEachCornerGetsAnLAlongItsTwoEdges() {
        let brackets = CropBrackets.of(quad, arm: 16)
        XCTAssertEqual(brackets.count, 4)
        XCTAssertEqual(brackets[0], [CGPoint(x: 0, y: 16), CGPoint(x: 0, y: 0), CGPoint(x: 16, y: 0)])
        XCTAssertEqual(brackets[2], [CGPoint(x: 100, y: 44), CGPoint(x: 100, y: 60), CGPoint(x: 84, y: 60)])
    }

    func testTheArmNeverPassesAThirdOfAShortEdge() {
        let small = [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 30, y: 30), CGPoint(x: 0, y: 30)]
        let first = CropBrackets.of(small, arm: 16)[0]
        XCTAssertEqual(first, [CGPoint(x: 0, y: 10), CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)])
    }
}
