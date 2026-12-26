//
//  GridSizeTests.swift
//  LightTableTests
//
//  The camera-roll grid's size slider: its range, how it maps to the grid, and that a settings file from before it
//  still opens (additive stored value). A unique temporary folder, never the real preferences.
//

import XCTest

final class GridSizeTests: XCTestCase {
    func testTheDefaultIsTodaysGrid() {
        XCTAssertEqual(GridSize.minimum(GridSize.standard), 170)
        XCTAssertEqual(GridSize.maximum(GridSize.standard), 280, "the grid's maximum before sizing existed")
    }

    func testValuesAreKeptInRangeAndNonNumbersAreTheStandardSize() {
        XCTAssertEqual(GridSize.clamped(10), 170)
        XCTAssertEqual(GridSize.clamped(1000), 440, "the widest zoom is two per row")
        XCTAssertEqual(GridSize.clamped(250), 250)
        XCTAssertEqual(GridSize.clamped(.nan), 170)
        XCTAssertEqual(GridSize.clamped(.infinity), 170)
    }

    func testTheWidestTileNeverExceedsWhatThePreviewsHoldSharp() {
        var size = GridSize.range.lowerBound
        while size <= GridSize.pointsLimit {
            XCTAssertGreaterThanOrEqual(GridSize.maximum(size), GridSize.minimum(size))
            XCTAssertLessThanOrEqual(Int(GridSize.maximum(size)) * 2, Thumbnails.pixelSize, "retina pixels at \(size)")
            size += 5
        }
        XCTAssertEqual(GridSize.maximum(360), 360)
    }

    func testBiggerValuesGiveBiggerOrEqualTiles() {
        var last: (CGFloat, CGFloat) = (0, 0)
        for size in stride(from: 170.0, through: 360.0, by: 10) {
            let now = (GridSize.minimum(size), GridSize.maximum(size))
            XCTAssertGreaterThanOrEqual(now.0, last.0)
            XCTAssertGreaterThanOrEqual(now.1, last.1)
            last = now
        }
    }

    func testTheValueIsRememberedInPreferencesAndBadValuesFallBack() {
        let defaults = PreferencesStore(folder: nil)
        XCTAssertEqual(GridSize.stored(in: defaults), GridSize.standard, "nothing stored yet: today's grid")
        defaults.setUI(300.0, forKey: GridSize.key)
        XCTAssertEqual(GridSize.stored(in: defaults), 300)
        defaults.setUI(9999.0, forKey: GridSize.key)
        XCTAssertEqual(GridSize.stored(in: defaults), 440, "brought back in range")
        defaults.setUI(400.0, forKey: GridSize.key)
        XCTAssertEqual(GridSize.stored(in: defaults), 400, "the three-per-row stop survives a round trip")
        defaults.setUI("big", forKey: GridSize.key)
        XCTAssertEqual(GridSize.stored(in: defaults), GridSize.standard)
    }

    /// Columns an adaptive grid makes for a tile range in a grid this wide (what SwiftUI's adaptive item does).
    private func columns(_ tile: (min: CGFloat, max: CGFloat), width: CGFloat) -> Int {
        max(1, Int(((width + GridSize.gap) / (tile.min + GridSize.gap)).rounded(.down)))
    }

    func testTheWidestStopsAreTwoAndThreePerRowAtAnyWindowWidth() {
        for width in [1200.0, 1300, 1500, 1800, 2400] {
            let w = CGFloat(width)
            XCTAssertEqual(columns(GridSize.tile(GridSize.threeAcross, gridWidth: w), width: w), 3, "three across at \(width)")
            XCTAssertEqual(columns(GridSize.tile(GridSize.largest, gridWidth: w), width: w), 2, "two across at \(width)")
        }
    }

    func testTheZoomOnlyGetsBiggerAndTheOldRangeIsUntouched() {
        XCTAssertEqual(GridSize.tile(GridSize.standard, gridWidth: 1500).min, 170)
        XCTAssertEqual(GridSize.tile(300, gridWidth: 1500).max, GridSize.maximum(300))
        var last: CGFloat = 0
        for size in stride(from: 170.0, through: 440.0, by: 5) {
            let now = GridSize.tile(size, gridWidth: 1500).min
            XCTAssertGreaterThanOrEqual(now, last, "at \(size)")
            last = now
        }
    }

    func testAnUnmeasuredGridStopsAtTheOldWidest() {
        XCTAssertEqual(GridSize.tile(440, gridWidth: 0).min, 360)
    }

    func testTilesPastThe360StepAreDecodedAtThePreviewSize() {
        XCTAssertEqual(GridSize.pixelSize(forTile: 360), Thumbnails.pixelSize)
        XCTAssertEqual(GridSize.pixelSize(forTile: 361), Thumbnails.largePixelSize)
        let two = GridSize.tile(GridSize.largest, gridWidth: 1600).max
        XCTAssertLessThanOrEqual(Int(two) * 2, Thumbnails.largePixelSize, "two across stays sharp on a 1600 pt grid")
    }
}
