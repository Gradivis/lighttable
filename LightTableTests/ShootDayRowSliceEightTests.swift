//
//  ShootDayRowSliceEightTests.swift
//  LightTableTests
//
//  Slice S8: the photoshoot date row in a photoshoot's settings page (its words, the picked day as text, clearing).
//

import XCTest

@MainActor
final class ShootDayRowSliceEightTests: XCTestCase {
    func testEightUnsetShowsNotSetAndOffersSetDate() {
        XCTAssertEqual(ShootDayRow.shown(nil), "Not set")
        XCTAssertEqual(ShootDayRow.setButton, "Set date")
        XCTAssertFalse(ShootDayRow.canClear(nil))
    }

    func testEightSetDayReadsBackAsADate() throws {
        let date = try XCTUnwrap(ShootDay.date("2026-03-07"))
        XCTAssertEqual(ShootDayRow.picked(date), "2026-03-07")
        XCTAssertEqual(ShootDayRow.date(for: "2026-03-07"), date)
        XCTAssertTrue(ShootDayRow.canClear("2026-03-07"))
    }

    func testEightUnreadableDayIsTreatedAsNotSet() {
        XCTAssertEqual(ShootDayRow.shown("nonsense"), "Not set")
        XCTAssertNil(ShootDayRow.date(for: "2026-13-40"))
        XCTAssertFalse(ShootDayRow.canClear("nonsense"))
    }

    func testEightClearWordsExplainTheRefill() {
        XCTAssertEqual(ShootDayRow.clearButton, "Clear")
        XCTAssertTrue(ShootDayRow.clearHelp.contains("capture dates"))
    }

    func testEightLibraryClearWritesNilAndKeepsOtherKeys() throws {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "eight-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: PhotoshootRecord.fileName)
        XCTAssertNil(PhotoshootRecord.setShootDay("2026-03-07", in: folder))
        XCTAssertEqual(PhotoshootRecord.read(file)?.shootDay, "2026-03-07")
        XCTAssertNil(PhotoshootRecord.setShootDay(nil, in: folder))
        XCTAssertNil(PhotoshootRecord.read(file)?.shootDay)
    }
}
