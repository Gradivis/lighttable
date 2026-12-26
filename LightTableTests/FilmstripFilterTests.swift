//
//  FilmstripFilterTests.swift
//  LightTableTests
//
//  FILTER1: the filmstrip filter's predicate combinations, the photo on screen kept in the strip, the "N of M" text, the
//  arrows through the filtered list (edges, none matching), and the edited filter reading DevelopedOriginals' set.
//

import XCTest

final class FilmstripFilterTests: XCTestCase {
    private typealias Facts = FilmstripFilter.Facts
    private let keys = ["a", "b", "c", "d", "e", "f"]

    private func facts(_ table: [String: Facts]) -> (String) -> Facts { { table[$0] ?? Facts() } }

    func testOffPassesEverythingAndReturnsNilSet() {
        XCTAssertFalse(FilmstripFilter().isActive)
        XCTAssertTrue(FilmstripFilter().passes(Facts()))
        XCTAssertNil(FilmstripFilter().matching(keys: keys, facts: facts([:])))
    }

    func testPicksOnly() {
        let filter = FilmstripFilter(picksOnly: true)
        XCTAssertTrue(filter.isActive)
        XCTAssertEqual(filter.matching(keys: keys, facts: facts(["b": Facts(picked: true), "e": Facts(picked: true)])), ["b", "e"])
    }

    func testQualityIsAtLeast() {
        let table = ["a": Facts(quality: 2), "b": Facts(quality: 3), "c": Facts(quality: 4), "d": Facts(quality: 5)]
        XCTAssertEqual(FilmstripFilter(minQuality: 3).matching(keys: keys, facts: facts(table)), ["b", "c", "d"])
        XCTAssertEqual(FilmstripFilter(minQuality: 5).matching(keys: keys, facts: facts(table)), ["d"])
    }

    func testEditedAndNotEdited() {
        let table = ["a": Facts(edited: true), "c": Facts(edited: true)]
        XCTAssertEqual(FilmstripFilter(edited: .edited).matching(keys: keys, facts: facts(table)), ["a", "c"])
        XCTAssertEqual(FilmstripFilter(edited: .notEdited).matching(keys: keys, facts: facts(table)), ["b", "d", "e", "f"])
    }

    func testNotExportedOnly() {
        let table = ["d": Facts(notExported: true)]
        XCTAssertEqual(FilmstripFilter(notExportedOnly: true).matching(keys: keys, facts: facts(table)), ["d"])
    }

    func testCombinationsAreAnd() {
        let table = ["a": Facts(picked: true, quality: 4, edited: true), "b": Facts(picked: true, quality: 2, edited: true),
                     "c": Facts(picked: true, quality: 5, edited: false, notExported: true), "d": Facts(picked: false, quality: 5, edited: true)]
        let filter = FilmstripFilter(picksOnly: true, minQuality: 4, edited: .edited)
        XCTAssertEqual(filter.matching(keys: keys, facts: facts(table)), ["a"])
        XCTAssertEqual(FilmstripFilter(picksOnly: true, minQuality: 4, edited: .notEdited, notExportedOnly: true)
            .matching(keys: keys, facts: facts(table)), ["c"])
    }

    func testCurrentPhotoStaysInItsNaturalPlace() {
        XCTAssertEqual(FilmstripFilter.visible(matching: ["b", "e"], keys: keys, current: 3), [1, 3, 4])
        XCTAssertEqual(FilmstripFilter.visible(matching: ["b", "e"], keys: keys, current: 1), [1, 4])
        XCTAssertEqual(FilmstripFilter.visible(matching: [], keys: keys, current: 2), [2])
        XCTAssertEqual(FilmstripFilter.visible(matching: nil, keys: keys, current: 2), Array(0..<6))
    }

    func testCountText() {
        XCTAssertEqual(FilmstripFilter.countText(shown: 12, total: 40), "12 of 40")
    }

    func testArrowsSkipToTheNextMatch() {
        let matching: Set<String> = ["b", "e"]
        XCTAssertEqual(FilmstripFilter.offset(from: 0, direction: 1, matching: matching, keys: keys), 1)
        XCTAssertEqual(FilmstripFilter.offset(from: 1, direction: 1, matching: matching, keys: keys), 3)
        XCTAssertEqual(FilmstripFilter.offset(from: 4, direction: -1, matching: matching, keys: keys), -3)
        // From a photo that does not match (pinned), both ways reach the neighbours that do.
        XCTAssertEqual(FilmstripFilter.offset(from: 2, direction: -1, matching: matching, keys: keys), -1)
        XCTAssertEqual(FilmstripFilter.offset(from: 2, direction: 1, matching: matching, keys: keys), 2)
    }

    func testArrowsStopAtEdgesAndWithNoMatch() {
        let matching: Set<String> = ["b", "e"]
        XCTAssertNil(FilmstripFilter.offset(from: 4, direction: 1, matching: matching, keys: keys))
        XCTAssertNil(FilmstripFilter.offset(from: 1, direction: -1, matching: matching, keys: keys))
        XCTAssertNil(FilmstripFilter.offset(from: 2, direction: 1, matching: [], keys: keys))
        XCTAssertNil(FilmstripFilter.offset(from: 2, direction: -1, matching: [], keys: keys))
        XCTAssertNil(FilmstripFilter.offset(from: 5, direction: 1, matching: nil, keys: keys))
        XCTAssertNil(FilmstripFilter.offset(from: 0, direction: -1, matching: nil, keys: keys))
        XCTAssertEqual(FilmstripFilter.offset(from: 2, direction: 1, matching: nil, keys: keys), 1)
    }

    func testRatingAfterTheSnapshotDoesNotMoveTheStrip() {
        var table = ["b": Facts(quality: 4), "d": Facts(quality: 5)]
        let filter = FilmstripFilter(minQuality: 4)
        let snapshot = filter.matching(keys: keys, facts: facts(table))
        table["b"] = Facts(quality: 2)
        XCTAssertEqual(FilmstripFilter.visible(matching: snapshot, keys: keys, current: 1), [1, 3])
        XCTAssertEqual(filter.matching(keys: keys, facts: facts(table)), ["d"])
    }

    func testPredicateReadsOnlyTheFactsGiven() {
        var asked: [String] = []
        _ = FilmstripFilter(picksOnly: true).matching(keys: keys) { key in asked.append(key); return Facts() }
        XCTAssertEqual(asked, keys)
    }

    func testEditedFilterReadsAnEditedSetNotAFile() {
        let edited: Set<String> = ["a", "c"]
        XCTAssertEqual(FilmstripFilter(edited: .edited).matching(keys: keys, facts: { Facts(edited: edited.contains($0)) }), ["a", "c"])
    }
}
