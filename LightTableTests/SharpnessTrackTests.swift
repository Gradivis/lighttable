//
//  SharpnessTrackTests.swift
//  LightTableTests
//
//  The Sharpening Amount track: which control gets the blur-to-sharp hairlines, and how they change along it.
//

import XCTest

final class SharpnessTrackTests: XCTestCase {
    func testOnlySharpeningAmountGetsTheBlurToSharpTrack() {
        XCTAssertEqual(BasicSliderStyle.track(forControl: "detail.sharpenAmount"), .blurToSharp)
        for id in ["detail.sharpenRadius", "detail.sharpenDetail", "detail.sharpenMasking", "color.vibrance"] {
            XCTAssertNotEqual(BasicSliderStyle.track(forControl: id), .blurToSharp, id)
        }
    }

    func testHairlinesGoFromSoftAndFaintToCrispAndBright() {
        let left = BasicSliderStyle.sharpnessLine(at: 0)
        let right = BasicSliderStyle.sharpnessLine(at: 1)
        XCTAssertGreaterThan(left.blur, 1)
        XCTAssertEqual(right.blur, 0, accuracy: 0.0001)
        XCTAssertLessThan(left.opacity, right.opacity)
    }

    func testBlurFallsAndOpacityRisesMonotonically() {
        var previous = BasicSliderStyle.sharpnessLine(at: 0)
        for step in 1...10 {
            let line = BasicSliderStyle.sharpnessLine(at: Double(step) / 10)
            XCTAssertLessThan(line.blur, previous.blur)
            XCTAssertGreaterThan(line.opacity, previous.opacity)
            previous = line
        }
    }

    func testFractionIsClamped() {
        XCTAssertEqual(BasicSliderStyle.sharpnessLine(at: -3).blur, BasicSliderStyle.sharpnessLine(at: 0).blur)
        XCTAssertEqual(BasicSliderStyle.sharpnessLine(at: 9).opacity, BasicSliderStyle.sharpnessLine(at: 1).opacity)
    }
}
