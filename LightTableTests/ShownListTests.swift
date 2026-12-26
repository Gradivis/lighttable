//
//  ShownListTests.swift
//  LightTableTests
//
//  PERF-184: a selection change on a large photoshoot works the grid's list out once, not on every read, and an
//  original's key is remembered rather than standardised against the file system again. Synthetic names only.
//

import LightTableKit
import XCTest

final class ShownListTests: XCTestCase {
    private func shoot(_ count: Int, rejected: Int) -> ShownInputs {
        let folder = URL(fileURLWithPath: "/Users/Shared/perf184-\(UUID().uuidString)/Originals", isDirectory: true)
        let keys = (0..<count).map { String(format: "2026-12-15/IMG_%04d.CR3", $0) }
        let files = keys.map { folder.appending(path: $0) }
        return ShownInputs(files: files, folder: folder, filter: .all, picks: Set(keys.prefix(100)), flags: Set(keys.suffix(rejected)),
                           notExported: [], ratings: Dictionary(uniqueKeysWithValues: keys.prefix(300).map { ($0, 3) }), content: [:],
                           licensed: [], pending: [], marksFilter: PhotoMarksFilter(), cullFilter: CullFilter(), cullMarks: CullMarks(),
                           cullHints: true, photoSort: .initial, scores: [:])
    }

    func testReadingTheListAgainWithNothingChangedWorksItOutOnce() {
        let memo = ShownMemo()
        let inputs = shoot(800, rejected: 40)
        let first = memo.shown(inputs)
        for _ in 0..<50 { XCTAssertEqual(memo.shown(inputs), first) }
        XCTAssertEqual(memo.computed, 1)
        XCTAssertEqual(first.count, 760)
    }

    func testAnyChangeToWhatTheListReadsWorksItOutAgain() {
        let memo = ShownMemo()
        var inputs = shoot(800, rejected: 40)
        _ = memo.shown(inputs)
        inputs.flags.insert("2026-12-15/IMG_0000.CR3")
        XCTAssertEqual(memo.shown(inputs).count, 759)
        inputs.filter = .flagged
        XCTAssertEqual(memo.shown(inputs).count, 41)
        inputs.marksFilter.minRating = 3
        XCTAssertEqual(memo.shown(inputs), ShownList.compute(inputs))
        XCTAssertEqual(memo.computed, 4)
    }

    func testTheRememberedKeyIsTheStandardisedOne() {
        let folder = URL(fileURLWithPath: "/Users/Shared/perf184-keys/Originals", isDirectory: true)
        let cases = ["IMG_1.CR3", "2026-12-15/IMG_2.CR3", "./a/../IMG_3.CR3", "sub//IMG_4.CR3", "with space/IMG_%5.CR3"]
        for name in cases {
            let url = folder.appending(path: name)
            let expected: String = {
                let base = folder.standardizedFileURL.path + "/"
                let path = url.standardizedFileURL.path
                return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : url.lastPathComponent
            }()
            XCTAssertEqual(Ingest.relative(url, in: folder), expected, name)
            XCTAssertEqual(Ingest.relative(url, in: folder), expected, name)
        }
        let elsewhere = URL(fileURLWithPath: "/Users/Shared/other/IMG_9.CR3")
        XCTAssertEqual(Ingest.relative(elsewhere, in: folder), "IMG_9.CR3")
    }

    /// Prints the numbers for the README note: one read before the fix (every key standardised), one read after
    /// (keys remembered), and a read with nothing changed (the list remembered).
    func testTimingOfASelectionChangeOn800Photos() {
        let inputs = shoot(800, rejected: 40)
        let clock = ContinuousClock()
        let cold = clock.measure { _ = ShownList.compute(inputs) }
        let warm = clock.measure { for _ in 0..<10 { _ = ShownList.compute(inputs) } } / 10
        let memo = ShownMemo()
        _ = memo.shown(inputs)
        let hit = clock.measure { for _ in 0..<1000 { _ = memo.shown(inputs) } } / 1000
        print("PERF-184 800 photos: cold read \(cold), warm read \(warm), unchanged read \(hit)")
        XCTAssertLessThan(hit, cold)
    }
}
