//
//  FilmstripHeightTests.swift
//  LightTableTests
//
//  FILMH1: the edit screen's filmstrip height, dragged from its top edge: clamped to 56...200, 76 until changed, kept in
//  preferences.json, and the tiles and marks scaled with it. Temporary folders only.
//

import LightTableKit
import XCTest

@MainActor
final class FilmstripHeightTests: XCTestCase {
    private let fm = FileManager.default

    func testClampKeepsTheHeightBetweenTheLimits() {
        XCTAssertEqual(LoupeBars.filmstripHeight, 76)
        XCTAssertEqual(LoupeBars.clampedFilmstripHeight(10), 56)
        XCTAssertEqual(LoupeBars.clampedFilmstripHeight(500), 200)
        XCTAssertEqual(LoupeBars.clampedFilmstripHeight(120), 120)
        XCTAssertEqual(LoupeBars.clampedFilmstripHeight(.nan), 76)
    }

    func testTilesAndMarksScaleWithTheStrip() {
        let normal = LoupeBars.filmstripTileSize(forHeight: 76)
        XCTAssertEqual(normal.width, 80)
        XCTAssertEqual(normal.height, 64)
        XCTAssertEqual(LoupeBars.filmstripMarkScale(forHeight: 76), 1)
        let tall = LoupeBars.filmstripTileSize(forHeight: 200)
        XCTAssertEqual(tall.height, 188)
        XCTAssertEqual(tall.width, 188 * 1.25, accuracy: 0.001)
        XCTAssertEqual(LoupeBars.filmstripMarkScale(forHeight: 200), 188.0 / 64.0, accuracy: 0.001)
        XCTAssertLessThan(LoupeBars.filmstripMarkScale(forHeight: 56), 1)
    }

    func testTheHeightIs76UntilDraggedThenKeptAndClamped() throws {
        let folder = fm.testTemporaryDirectory.appending(path: "LightTableFilmstripHeight/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let ui = UISettings(store: PreferencesStore(folder: folder))
        XCTAssertEqual(ui.filmstripHeight, 76)
        ui.filmstripHeight = 130
        XCTAssertEqual(UISettings(store: PreferencesStore(folder: folder)).filmstripHeight, 130)
        ui.filmstripHeight = 76
        XCTAssertEqual(UISettings(store: PreferencesStore(folder: folder)).filmstripHeight, 76)
        XCTAssertEqual(UISettings.kinds[UISettings.filmstripHeightKey].map { "\($0)" }, "number")
    }

    func testAStoredOutOfRangeHeightReadsClamped() throws {
        let folder = fm.testTemporaryDirectory.appending(path: "LightTableFilmstripHeight/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = PreferencesStore(folder: folder)
        store.setUI(900.0, forKey: UISettings.filmstripHeightKey)
        XCTAssertEqual(UISettings(store: PreferencesStore(folder: folder)).filmstripHeight, 200)
    }
}
